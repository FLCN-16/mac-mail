import SwiftUI

/// The state of a feature surface, unified across inbox, viewer, compose,
/// search, and outbox (UX-06). Every surface renders the same loading,
/// empty, and error treatment instead of bespoke views.
enum FeatureState {
    case loading
    case empty(icon: String, title: String, message: String?)
    case error(message: String)
    case loaded

    /// True when content can render.
    var isLoaded: Bool {
        if case .loaded = self { return true }
        return false
    }
}

/// Renders a `FeatureState` around `content`. Loading, empty, and error all
/// get a consistent centered treatment with a primary retry/next action.
/// Interactive controls carry accessibility labels so the VoiceOver audit
/// (Docs/AccessibilityAudit.md) covers this component by construction.
struct FeatureStateView<Content: View>: View {
    let state: FeatureState
    let retryTitle: String?
    let onRetry: (() -> Void)?
    @ViewBuilder let content: () -> Content

    init(
        _ state: FeatureState,
        retryTitle: String? = "Try Again",
        onRetry: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.state = state
        self.retryTitle = retryTitle
        self.onRetry = onRetry
        self.content = content
    }

    /// Convenience for states that render no content (loading/empty/error).
    init(
        _ state: FeatureState,
        retryTitle: String? = "Try Again",
        onRetry: (() -> Void)? = nil
    ) where Content == EmptyView {
        self.state = state
        self.retryTitle = retryTitle
        self.onRetry = onRetry
        self.content = { EmptyView() }
    }

    var body: some View {
        switch state {
        case .loading:
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                    .accessibilityLabel(Text("Loading"))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case let .empty(icon, title, message):
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                ContentUnavailableView {
                    Label(title, systemImage: icon)
                } description: {
                    if let message { Text(message) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case let .error(message):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.title2)
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                ContentUnavailableView {
                    Label("Something went wrong", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                }
                if let onRetry, let retryTitle {
                    Button(retryTitle, action: onRetry)
                        .buttonStyle(.glassProminent)
                        .accessibilityLabel(Text(retryTitle))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .loaded:
            content()
        }
    }
}
