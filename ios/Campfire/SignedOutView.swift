import SwiftUI

/// A server is chosen and this device has no session for it. Also where a
/// cancelled sign-in, an ended session or a sign-out lands.
struct SignedOutView: View {
    let origin: ServerOrigin
    let notice: AppModel.Notice?
    let isSigningIn: Bool
    let isForgetting: Bool
    let onSignIn: () -> Void
    let onChangeServer: () -> Void
    let onForget: () -> Void

    @State private var confirmingForget = false

    /// Scrolls, so every action stays reachable in landscape or with large
    /// text.
    var body: some View {
        ScrollView {
            content
        }
        .scrollBounceBehavior(.basedOnSize)
        .disabled(isForgetting || isSigningIn)
        .confirmationDialog(
            "Forget \(origin.host)?",
            isPresented: $confirmingForget,
            titleVisibility: .visible
        ) {
            Button("Forget server", role: .destructive, action: onForget)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the saved address from this app.")
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(origin.host)
                .font(.title.bold())
                .lineLimit(2)
                .accessibilityIdentifier("signedOut.host")

            if let notice {
                Text(notice.message)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("signedOut.notice")
            }

            Button(action: onSignIn) {
                Text("Sign in").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier("signedOut.signIn")

            Button(action: onChangeServer) {
                Text("Change server").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .accessibilityIdentifier("signedOut.change")

            Button(role: .destructive) {
                confirmingForget = true
            } label: {
                Text("Forget server").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .accessibilityIdentifier("signedOut.forget")

            Text("You sign in on the server's own page, in the browser. Then chat opens here.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            if isSigningIn {
                ProgressView("Signing in…")
                    .accessibilityIdentifier("signedOut.progress")
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
