import SwiftUI

/// Shown after the Safari view's Done. Network and TLS errors were already
/// shown by Safari inside its view; this screen only says the first load
/// failed, using the saved host and a fixed string.
struct ServerHomeView: View {
    let origin: ServerOrigin
    let loadFailed: Bool
    let isForgetting: Bool
    let onOpen: () -> Void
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
        .disabled(isForgetting)
        .confirmationDialog(
            "Forget \(origin.host)?",
            isPresented: $confirmingForget,
            titleVisibility: .visible
        ) {
            Button("Forget server", role: .destructive, action: onForget)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the saved address and signs this app out of every site it has opened.")
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(origin.host)
                .font(.title.bold())
                .lineLimit(2)
                .accessibilityIdentifier("home.host")

            if loadFailed {
                Text("Couldn't load \(origin.host)")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("home.loadFailed")
            }

            Button(action: onOpen) {
                Text(loadFailed ? "Retry" : "Open").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier(loadFailed ? "home.retry" : "home.open")

            Button(action: onChangeServer) {
                Text("Change server").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .accessibilityIdentifier("home.change")

            Button(role: .destructive) {
                confirmingForget = true
            } label: {
                Text("Forget server").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .accessibilityIdentifier("home.forget")

            Text("Change server keeps this device's web sign-ins. Forget server removes the saved address and clears all website data stored by this app's browser view, then you sign in again.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            if isForgetting {
                ProgressView("Clearing website data…")
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
