import SwiftUI

/// Switches on `AppModel.state`. Sign-in is the only time a browser shows,
/// and the system presents that itself.
struct RootView: View {
    let model: AppModel

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .addressPrompt(let error):
            AddressPromptView(
                error: error,
                isForgetting: model.isForgetting,
                onConnect: { text in Task { await model.connect(text) } },
                onForget: model.canForgetFromPrompt ? { Task { await model.forget() } } : nil,
                onCancel: model.canCancelChange ? { model.cancelChange() } : nil
            )
            .id(model.promptReset)
        case .signedOut(let origin, let notice):
            SignedOutView(
                origin: origin,
                notice: notice,
                isSigningIn: false,
                isForgetting: model.isForgetting,
                onSignIn: { Task { await model.signIn() } },
                onChangeServer: { model.changeServer() },
                onForget: { Task { await model.forget() } }
            )
        case .signingIn(let origin):
            SignedOutView(
                origin: origin,
                notice: nil,
                isSigningIn: true,
                isForgetting: false,
                onSignIn: {},
                onChangeServer: {},
                onForget: {}
            )
        case .signedIn(let origin):
            if let session = model.session {
                RoomListView(model: model, session: session)
                    .id(session.api.credential?.sessionToken)
            } else {
                Color(.systemBackground).accessibilityLabel(origin.host)
            }
        }
    }
}
