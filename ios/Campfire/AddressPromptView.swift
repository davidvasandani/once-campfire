import SwiftUI

/// Address entry. Starts empty, never collects credentials, and shows only
/// fixed error messages.
struct AddressPromptView: View {
    let error: AddressError?
    let onConnect: (String) -> Void

    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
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

            Spacer()
        }
        .padding(24)
    }

    private func connect() {
        focused = false
        onConnect(text)
    }
}
