import SwiftUI

/// Address entry. Starts empty, never collects credentials, and shows only
/// fixed error messages.
struct AddressPromptView: View {
    let error: AddressError?
    var isForgetting = false
    let onConnect: (String) -> Void
    /// Set only when a saved value no longer validates.
    var onForget: (() -> Void)? = nil
    /// Set only when Change server opened the prompt; returns to the server
    /// screen unchanged.
    var onCancel: (() -> Void)? = nil

    @State private var text = ""
    @State private var confirmingForget = false
    @FocusState private var focused: Bool

    /// Scrolls, so the field and Connect stay reachable above the keyboard in
    /// landscape or with large text.
    var body: some View {
        ScrollView {
            form
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .disabled(isForgetting)
        .confirmationDialog(
            "Forget the saved server?",
            isPresented: $confirmingForget,
            titleVisibility: .visible
        ) {
            Button("Forget server", role: .destructive) { onForget?() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the saved address and signs this app out of every site it has opened.")
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Campfire")
                .font(.largeTitle.bold())
                .accessibilityIdentifier("prompt.title")
            Text("Enter your Campfire server address. You sign in on the server's own page.")
                .font(.body)
                .foregroundStyle(.secondary)

            TextField("https://chat.example.com", text: $text)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($focused)
                .onSubmit(connect)
                .padding(12)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityIdentifier("prompt.address")
                .accessibilityLabel("Server address")

            if let error {
                Text(error.message)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("prompt.error")
            }

            Button(action: connect) {
                Text("Connect").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier("prompt.connect")

            if let onCancel {
                Button(action: onCancel) {
                    Text("Cancel").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("prompt.cancel")
            }

            if onForget != nil {
                Button(role: .destructive) {
                    confirmingForget = true
                } label: {
                    Text("Forget saved server").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("prompt.forget")
            }

            if isForgetting {
                ProgressView("Clearing website data…")
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func connect() {
        focused = false
        onConnect(text)
    }
}
