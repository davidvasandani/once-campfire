import SwiftUI

/// Switches on `AppModel.state`. While browsing, `SafariPresenter` presents
/// the Safari view full screen over this view; it is never embedded, because
/// SFSafariViewController must be shown unobscured and presented directly.
struct RootView: View {
    let model: AppModel

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                SafariPresenter(
                    url: browsingOrigin?.url,
                    session: model.browsingSession,
                    onInitialLoad: { model.initialLoad(success: $0) },
                    onDone: { model.safariDone() }
                )
                .accessibilityHidden(true)
            }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .addressPrompt(let error):
            AddressPromptView(
                error: error,
                isForgetting: model.isForgetting,
                onConnect: { model.connect($0) },
                onForget: model.canForgetFromPrompt ? { Task { await model.forget() } } : nil,
                onCancel: model.canCancelChange ? { model.cancelChange() } : nil
            )
            .id(model.promptReset)
        case .browsing:
            // Covered by the Safari view. Done replaces it with the server screen.
            Color(.systemBackground)
        case .serverHome(let origin, let loadFailed):
            ServerHomeView(
                origin: origin,
                loadFailed: loadFailed,
                isForgetting: model.isForgetting,
                onOpen: { model.open() },
                onChangeServer: { model.changeServer() },
                onForget: { Task { await model.forget() } }
            )
        }
    }

    private var browsingOrigin: ServerOrigin? {
        if case .browsing(let origin) = model.state { origin } else { nil }
    }
}
