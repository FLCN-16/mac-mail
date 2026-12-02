import AppKit
import MailCore
import SwiftUI
@preconcurrency import WebKit

/// Renders sanitized HTML email content in an isolated `WKWebView` with JS disabled,
/// local `cid:` inline-image resolution via `WKURLSchemeHandler`, and remote-image gating.
struct HTMLMessageView: View {
    let rawHTML: String
    var preSanitized: SanitizedHTMLResult? = nil
    let inlineImages: [String: InlineImageResource]
    let allowRemoteImages: Bool

    @State private var measuredHeight: CGFloat = 120
    @State private var suspiciousURL: URL?

    private var sanitized: SanitizedHTMLResult {
        preSanitized ?? HTMLSanitizer.sanitize(rawHTML)
    }

    var body: some View {
        let result = sanitized
        WebViewHost(
            htmlDocument: result.htmlDocument,
            inlineImages: inlineImages,
            allowRemoteImages: allowRemoteImages,
            measuredHeight: $measuredHeight,
            onOpenExternalURL: handleLinkTap
        )
        .frame(height: max(48, measuredHeight))
        .alert("Open external link?", isPresented: Binding(
            get: { suspiciousURL != nil },
            set: { if !$0 { suspiciousURL = nil } }
        )) {
            Button("Open Anyway") {
                if let url = suspiciousURL { NSWorkspace.shared.open(url) }
                suspiciousURL = nil
            }
            Button("Cancel", role: .cancel) { suspiciousURL = nil }
        } message: {
            if let url = suspiciousURL {
                Text("This link uses an internationalized (Punycode) domain: \(url.host ?? url.absoluteString). Verify you trust the destination before opening.")
            }
        }
    }

    private func handleLinkTap(_ url: URL) {
        let (cleanURL, isSuspicious) = HTMLSanitizer.cleanOutboundURL(url)
        if isSuspicious {
            suspiciousURL = cleanURL
        } else {
            NSWorkspace.shared.open(cleanURL)
        }
    }
}

@MainActor
private final class ContentRuleListCache {
    static let shared = ContentRuleListCache()

    private let identifier = "macmail.blockRemoteSubresources"
    private var cachedRuleList: WKContentRuleList?
    private var waiters: [(WKContentRuleList?) -> Void] = []
    private var isLoading = false

    func currentRuleList() -> WKContentRuleList? {
        cachedRuleList
    }

    func loadRuleList(completion: @escaping (WKContentRuleList?) -> Void) {
        if let cachedRuleList {
            completion(cachedRuleList)
            return
        }
        waiters.append(completion)
        guard !isLoading else { return }
        isLoading = true

        WKContentRuleListStore.default().lookUpContentRuleList(forIdentifier: identifier) { [weak self] existing, _ in
            Task { @MainActor in
                guard let self else { return }
                if let existing {
                    self.finish(with: existing)
                    return
                }
                let rulesJSON = """
                [
                  {
                    "trigger": { "url-filter": "^https?://" },
                    "action": { "type": "block" }
                  }
                ]
                """
                WKContentRuleListStore.default().compileContentRuleList(
                    forIdentifier: self.identifier,
                    encodedContentRuleList: rulesJSON
                ) { compiled, _ in
                    Task { @MainActor in
                        self.finish(with: compiled)
                    }
                }
            }
        }
    }

    private func finish(with ruleList: WKContentRuleList?) {
        self.cachedRuleList = ruleList
        self.isLoading = false
        let pending = self.waiters
        self.waiters.removeAll()
        for waiter in pending {
            waiter(ruleList)
        }
    }
}

@MainActor
private final class PooledWebViewManager {
    static let shared = PooledWebViewManager()

    /// Single shared non-persistent data store so WebKit reuses a warm WebContent process across messages
    /// while preserving zero disk persistence.
    private let ephemeralDataStore = WKWebsiteDataStore.nonPersistent()
    private var idleEntries: [PooledEntry] = []
    private let maxPoolSize = 4

    final class PooledEntry {
        let webView: AutoSizingWKWebView
        let proxy: WebViewProxy

        init(webView: AutoSizingWKWebView, proxy: WebViewProxy) {
            self.webView = webView
            self.proxy = proxy
        }
    }

    init() {
        // Warm the static content rule list ahead of the first email click.
        ContentRuleListCache.shared.loadRuleList { _ in }
    }

    func acquire(coordinator: WebViewHost.Coordinator) -> PooledEntry {
        let entry: PooledEntry
        if let recycled = idleEntries.popLast() {
            entry = recycled
        } else {
            let proxy = WebViewProxy()
            let config = WKWebViewConfiguration()
            config.defaultWebpagePreferences.allowsContentJavaScript = false
            config.websiteDataStore = ephemeralDataStore
            config.setURLSchemeHandler(proxy, forURLScheme: HTMLSanitizer.inlineScheme)

            let webView = AutoSizingWKWebView(frame: .zero, configuration: config)
            webView.navigationDelegate = proxy
            webView.setValue(false, forKey: "drawsBackground")
            entry = PooledEntry(webView: webView, proxy: proxy)
        }
        entry.proxy.coordinator = coordinator
        return entry
    }

    func release(_ entry: PooledEntry) {
        entry.proxy.coordinator = nil
        entry.webView.stopLoading()
        if idleEntries.count < maxPoolSize {
            entry.webView.loadHTMLString("", baseURL: nil)
            idleEntries.append(entry)
        }
    }
}

@MainActor
private final class WebViewProxy: NSObject, WKNavigationDelegate, WKURLSchemeHandler {
    weak var coordinator: WebViewHost.Coordinator?

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        coordinator?.webView(webView, didFinish: navigation)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if let coordinator {
            coordinator.webView(webView, decidePolicyFor: navigationAction, decisionHandler: decisionHandler)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        if let coordinator {
            coordinator.webView(webView, start: urlSchemeTask)
        } else {
            urlSchemeTask.didFailWithError(URLError(.cancelled))
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        coordinator?.webView(webView, stop: urlSchemeTask)
    }
}

/// Pass scroll-wheel events up to the enclosing SwiftUI `ScrollView` so the reader scrolls smoothly.
private final class AutoSizingWKWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) {
        nextResponder?.scrollWheel(with: event)
    }
}

private struct WebViewHost: NSViewRepresentable {
    let htmlDocument: String
    let inlineImages: [String: InlineImageResource]
    let allowRemoteImages: Bool
    @Binding var measuredHeight: CGFloat
    let onOpenExternalURL: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            inlineImages: inlineImages,
            onHeightChange: { height in
                if abs(measuredHeight - height) > 1 {
                    measuredHeight = height
                }
            },
            onOpenExternalURL: onOpenExternalURL
        )
    }

    func makeNSView(context: Context) -> AutoSizingWKWebView {
        let entry = PooledWebViewManager.shared.acquire(coordinator: context.coordinator)
        context.coordinator.pooledEntry = entry
        context.coordinator.inlineImages = inlineImages
        context.coordinator.onOpenExternalURL = onOpenExternalURL

        loadIfNeeded(on: entry.webView, coordinator: context.coordinator)
        return entry.webView
    }

    func updateNSView(_ webView: AutoSizingWKWebView, context: Context) {
        context.coordinator.inlineImages = inlineImages
        context.coordinator.onOpenExternalURL = onOpenExternalURL
        loadIfNeeded(on: webView, coordinator: context.coordinator)
    }

    static func dismantleNSView(_ nsView: AutoSizingWKWebView, coordinator: Coordinator) {
        if let entry = coordinator.pooledEntry, entry.webView === nsView {
            PooledWebViewManager.shared.release(entry)
            coordinator.pooledEntry = nil
        }
    }

    private func loadIfNeeded(on webView: AutoSizingWKWebView, coordinator: Coordinator) {
        let inlineKeys = Set(inlineImages.keys)
        let needsRuleUpdate = coordinator.lastRemotePolicy != allowRemoteImages
        let needsReload = coordinator.lastLoadedHTML != htmlDocument
            || needsRuleUpdate
            || coordinator.lastInlineImageKeys != inlineKeys

        guard needsReload || needsRuleUpdate else { return }

        if needsRuleUpdate {
            coordinator.lastRemotePolicy = allowRemoteImages
            coordinator.configureContentRules(on: webView, allowRemoteImages: allowRemoteImages) {
                if needsReload {
                    coordinator.lastLoadedHTML = htmlDocument
                    coordinator.lastInlineImageKeys = inlineKeys
                    webView.loadHTMLString(htmlDocument, baseURL: nil)
                }
            }
        } else if needsReload {
            coordinator.lastLoadedHTML = htmlDocument
            coordinator.lastInlineImageKeys = inlineKeys
            webView.loadHTMLString(htmlDocument, baseURL: nil)
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKURLSchemeHandler {
        var pooledEntry: PooledWebViewManager.PooledEntry?
        var inlineImages: [String: InlineImageResource]
        let onHeightChange: (CGFloat) -> Void
        var onOpenExternalURL: (URL) -> Void
        var lastLoadedHTML: String = ""
        var lastRemotePolicy: Bool? = nil
        var lastInlineImageKeys: Set<String> = []
        private var ruleGeneration: Int = 0

        init(
            inlineImages: [String: InlineImageResource],
            onHeightChange: @escaping (CGFloat) -> Void,
            onOpenExternalURL: @escaping (URL) -> Void
        ) {
            self.inlineImages = inlineImages
            self.onHeightChange = onHeightChange
            self.onOpenExternalURL = onOpenExternalURL
        }

        func configureContentRules(on webView: WKWebView, allowRemoteImages: Bool, completion: (() -> Void)? = nil) {
            let controller = webView.configuration.userContentController
            ruleGeneration &+= 1
            let gen = ruleGeneration
            controller.removeAllContentRuleLists()
            guard !allowRemoteImages else {
                completion?()
                return
            }
            if let cached = ContentRuleListCache.shared.currentRuleList() {
                controller.add(cached)
                completion?()
                return
            }
            ContentRuleListCache.shared.loadRuleList { [weak self, weak webView] ruleList in
                guard let self, let webView, self.ruleGeneration == gen else { return }
                if let ruleList {
                    webView.configuration.userContentController.add(ruleList)
                }
                completion?()
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !lastLoadedHTML.isEmpty else { return }
            // Execute inside `.defaultClient` world so measurement succeeds even with page JS disabled.
            let script = "Math.max(document.body.scrollHeight, document.documentElement.scrollHeight)"
            webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self] result in
                guard let self else { return }
                if case .success(let value) = result, let number = value as? NSNumber {
                    let height = CGFloat(number.doubleValue)
                    if height > 0 {
                        self.onHeightChange(ceil(height))
                    }
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
                let scheme = url.scheme?.lowercased() ?? ""
                if ["https", "http", "mailto"].contains(scheme) {
                    onOpenExternalURL(url)
                }
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        // MARK: - Custom cid: Scheme Handler (`macmail-cid://inline/<cid>`)

        func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
            guard let url = urlSchemeTask.request.url else {
                urlSchemeTask.didFailWithError(URLError(.badURL))
                return
            }
            let rawID = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let decodedID = rawID.removingPercentEncoding ?? rawID
            guard let resource = inlineImages[decodedID] ?? inlineImages[rawID] else {
                urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            let response = URLResponse(
                url: url,
                mimeType: resource.mimeType,
                expectedContentLength: resource.data.count,
                textEncodingName: nil
            )
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(resource.data)
            urlSchemeTask.didFinish()
        }

        func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
    }
}
