import AppKit
import MailCore
import SwiftUI

/// In-memory cache and deduplicated async fetcher for sender avatars extracted from
/// email headers (`Face:`, `BIMI-Indicator:`, `BIMI-Location:`, `X-Image-Url:`, etc.).
@MainActor @Observable
final class SenderAvatarCache {
    static let shared = SenderAvatarCache()

    private var images: [String: NSImage] = [:]
    private var failedKeys: Set<String> = []
    private var noStoredAvatarKeys: Set<String> = []
    private var inFlight: [String: Task<NSImage?, Never>] = [:]

    func cachedImage(for source: EmailAvatarSource?) -> NSImage? {
        guard let source else { return nil }
        return images[cacheKey(for: source)]
    }

    /// Fast synchronous check to avoid spawning async tasks on every recycled table cell
    /// when we already know a sender has no header/stored avatar.
    func shouldAttemptLoad(
        for source: EmailAvatarSource?,
        allowRemoteFetch: Bool,
        senderAddress: String?,
        accountID: String?
    ) -> Bool {
        if let source {
            let key = cacheKey(for: source)
            if images[key] != nil { return false }
            if failedKeys.contains(key) { return false }
            switch source {
            case .embedded:
                return true
            case .url(let url):
                if allowRemoteFetch && url.scheme?.lowercased() == "https" { return true }
            }
        }
        guard let senderAddress, !senderAddress.isEmpty else { return false }
        let senderKey = storedKey(senderAddress: senderAddress, accountID: accountID)
        if noStoredAvatarKeys.contains(senderKey) { return false }
        if let record = LocalMailStore.shared.senderRecord(for: senderAddress, accountID: accountID) {
            // In-memory SenderRecord already tells us whether SQLite has an avatar blob or URL.
            let hasStored = record.avatarImageData != nil || record.avatarBlobRef != nil
            if !hasStored {
                noStoredAvatarKeys.insert(senderKey)
                return false
            }
        }
        return true
    }

    func loadIfNeeded(
        for source: EmailAvatarSource?,
        allowRemoteFetch: Bool,
        senderAddress: String? = nil,
        accountID: String? = nil
    ) async -> NSImage? {
        if let source, let existing = images[cacheKey(for: source)] {
            return existing
        }

        // 1. Check encrypted local `senders` table cache only if not negatively cached or ruled out by in-memory record
        if let senderAddress, !senderAddress.isEmpty {
            let sKey = storedKey(senderAddress: senderAddress, accountID: accountID)
            let record = LocalMailStore.shared.senderRecord(for: senderAddress, accountID: accountID)
            let mightHaveStored = record == nil || record?.avatarImageData != nil || record?.avatarBlobRef != nil
            if !noStoredAvatarKeys.contains(sKey), mightHaveStored {
                if let stored = await LocalMailStore.shared.loadSenderAvatarData(email: senderAddress, accountID: accountID) {
                    let storedImage = await Task.detached(priority: .utility) {
                        Self.decodeImageStatic(data: stored.data)
                    }.value
                    if let storedImage {
                        if let source {
                            images[cacheKey(for: source)] = storedImage
                        }
                        return storedImage
                    }
                }
                noStoredAvatarKeys.insert(sKey)
            } else if !mightHaveStored {
                noStoredAvatarKeys.insert(sKey)
            }
        }

        guard let source else { return nil }
        let key = cacheKey(for: source)
        if let existing = images[key] { return existing }
        if failedKeys.contains(key) { return nil }

        switch source {
        case .embedded(let data, let mimeType):
            let img = await Task.detached(priority: .utility) {
                Self.decodeImageStatic(data: data)
            }.value
            if let img {
                images[key] = img
                if let senderAddress, !senderAddress.isEmpty {
                    noStoredAvatarKeys.remove(storedKey(senderAddress: senderAddress, accountID: accountID))
                    await LocalMailStore.shared.cacheSenderAvatar(
                        email: senderAddress,
                        accountID: accountID,
                        url: nil,
                        mimeType: mimeType,
                        imageData: data,
                        sourceKind: mimeType.lowercased().contains("svg") ? "bimi_indicator" : "face"
                    )
                }
                return img
            }
            failedKeys.insert(key)
            return nil

        case .url(let url):
            guard allowRemoteFetch, url.scheme?.lowercased() == "https" else { return nil }
            if let existingTask = inFlight[key] {
                return await existingTask.value
            }
            let task = Task<(NSImage, Data, String)?, Never> {
                var request = URLRequest(url: url)
                request.timeoutInterval = 8
                request.cachePolicy = .returnCacheDataElseLoad
                guard let (data, response) = try? await URLSession.shared.data(for: request),
                      let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode),
                      data.count <= 2_000_000,
                      let image = Self.decodeImageStatic(data: data) else {
                    return nil
                }
                let mime = http.value(forHTTPHeaderField: "Content-Type")
                    ?? (url.pathExtension.lowercased() == "svg" ? "image/svg+xml" : "image/png")
                return (image, data, mime)
            }
            let wrappedTask = Task<NSImage?, Never> {
                await task.value?.0
            }
            inFlight[key] = wrappedTask
            let fetched = await task.value
            inFlight.removeValue(forKey: key)
            if let (resolved, rawBytes, mime) = fetched {
                images[key] = resolved
                if let senderAddress, !senderAddress.isEmpty {
                    noStoredAvatarKeys.remove(storedKey(senderAddress: senderAddress, accountID: accountID))
                    await LocalMailStore.shared.cacheSenderAvatar(
                        email: senderAddress,
                        accountID: accountID,
                        url: url,
                        mimeType: mime,
                        imageData: rawBytes,
                        sourceKind: url.pathExtension.lowercased() == "svg" ? "bimi_location" : "header_url"
                    )
                }
                return resolved
            } else {
                failedKeys.insert(key)
                return nil
            }
        }
    }

    private func storedKey(senderAddress: String, accountID: String?) -> String {
        "\(accountID ?? "")|\(senderAddress.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
    }

    private func cacheKey(for source: EmailAvatarSource) -> String {
        switch source {
        case .embedded(let data, let mimeType):
            "embedded:\(mimeType):\(data.hashValue)"
        case .url(let url):
            "url:\(url.absoluteString)"
        }
    }

    private func decodeImage(data: Data) -> NSImage? {
        Self.decodeImageStatic(data: data)
    }

    private nonisolated static func decodeImageStatic(data: Data) -> NSImage? {
        guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else {
            return nil
        }
        return image
    }
}

/// Polished Liquid Glass / macOS sender avatar supporting:
/// 1) Email-header images (`BIMI-Location`, `BIMI-Indicator`, `Face`, `X-Image-Url`) with clean SVG/logo framing
/// 2) Rich deterministic gradient monogram fallback with glass specular rim
/// 3) Optional unread indicator dot and verified/account ring accents
struct ParticipantAvatar: View {
    let name: String
    let tint: Color
    var senderAddress: String? = nil
    var avatarSource: EmailAvatarSource? = nil
    var size: CGFloat = 36
    var isUnread: Bool = false
    var showAccountRing: Bool = false

    @Environment(EmailViewerPreferencesStore.self) private var prefs
    @State private var loadedImage: NSImage?

    private var initials: String {
        let words = name
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .split(whereSeparator: { $0.isWhitespace || $0 == "." || $0 == "_" || $0 == "-" })
        let letters = words.compactMap(\.first).prefix(2)
        if letters.isEmpty {
            return String(name.prefix(1)).uppercased().isEmpty ? "?" : String(name.prefix(1)).uppercased()
        }
        return String(letters).uppercased()
    }

    private var gradientColors: [Color] {
        let seedString = (senderAddress ?? name).lowercased()
        var hash: UInt64 = 5381
        for byte in seedString.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        let palettes: [[Color]] = [
            [Color(red: 0.23, green: 0.51, blue: 0.96), Color(red: 0.14, green: 0.34, blue: 0.80)],
            [Color(red: 0.16, green: 0.72, blue: 0.56), Color(red: 0.08, green: 0.52, blue: 0.44)],
            [Color(red: 0.55, green: 0.36, blue: 0.96), Color(red: 0.38, green: 0.22, blue: 0.78)],
            [Color(red: 0.94, green: 0.44, blue: 0.30), Color(red: 0.78, green: 0.25, blue: 0.22)],
            [Color(red: 0.93, green: 0.62, blue: 0.18), Color(red: 0.80, green: 0.42, blue: 0.10)],
            [Color(red: 0.18, green: 0.68, blue: 0.84), Color(red: 0.11, green: 0.46, blue: 0.68)],
            [Color(red: 0.86, green: 0.32, blue: 0.62), Color(red: 0.64, green: 0.18, blue: 0.48)]
        ]
        return palettes[Int(hash % UInt64(palettes.count))]
    }

    private var activeImage: NSImage? {
        loadedImage ?? SenderAvatarCache.shared.cachedImage(for: avatarSource)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Group {
                if let activeImage {
                    ZStack {
                        // Crisp white backing makes transparent BIMI brand logos (like Mint) legible in Dark & Light modes
                        Circle().fill(.white)
                        Image(nsImage: activeImage)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: avatarSource?.isSVG == true ? .fit : .fill)
                            .padding(avatarSource?.isSVG == true ? size * 0.14 : 0)
                    }
                    .frame(width: size, height: size)
                    .clipShape(Circle())
                    .overlay {
                        Circle().strokeBorder(
                            showAccountRing ? tint.opacity(0.75) : Color.primary.opacity(0.14),
                            lineWidth: showAccountRing ? 1.8 : 1
                        )
                    }
                    .shadow(color: .black.opacity(0.14), radius: 2.5, y: 1)
                } else {
                    ZStack {
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: gradientColors,
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [.white.opacity(0.28), .clear],
                                    startPoint: .top,
                                    endPoint: .center
                                )
                            )
                        Text(initials)
                            .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
                    }
                    .frame(width: size, height: size)
                    .overlay {
                        Circle().strokeBorder(
                            LinearGradient(
                                colors: [showAccountRing ? tint : .white.opacity(0.45), showAccountRing ? tint.opacity(0.55) : .white.opacity(0.08)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: showAccountRing ? 1.8 : 1
                        )
                    }
                    .shadow(color: gradientColors[1].opacity(0.26), radius: 3, y: 1.5)
                }
            }

            if isUnread {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: max(8, size * 0.25), height: max(8, size * 0.25))
                    .overlay { Circle().strokeBorder(.background, lineWidth: 1.5) }
                    .shadow(color: Color.accentColor.opacity(0.45), radius: 2)
                    .offset(x: -2, y: -2)
            }
        }
        .accessibilityHidden(true)
        .task(id: avatarTaskID) {
            let resolvedSource = avatarSource ?? senderAddress.flatMap { LocalMailStore.shared.senderRecord(for: $0)?.resolvedAvatarSource }
            loadedImage = await SenderAvatarCache.shared.loadIfNeeded(
                for: resolvedSource,
                allowRemoteFetch: prefs.configuration.loadHeaderAvatars,
                senderAddress: senderAddress
            )
        }
    }

    private var avatarTaskID: String {
        let allowed = prefs.configuration.loadHeaderAvatars
        let addr = senderAddress ?? ""
        switch avatarSource {
        case .embedded(let data, _):
            return "emb:\(addr):\(data.hashValue):\(allowed)"
        case .url(let url):
            return "url:\(addr):\(url.absoluteString):\(allowed)"
        case nil:
            return "none:\(addr):\(allowed)"
        }
    }
}
