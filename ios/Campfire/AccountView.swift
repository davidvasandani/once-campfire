import SwiftUI

/// Who is signed in, and the ways out.
struct AccountView: View {
    let model: AppModel
    let origin: ServerOrigin

    @Environment(\.dismiss) private var dismiss
    @State private var confirmingForget = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Server", value: origin.host)
                    if let identity = model.identity {
                        LabeledContent("Account", value: identity.account.name)
                        LabeledContent("Signed in as", value: identity.user.name)
                            .accessibilityIdentifier("account.user")
                    }
                }

                Section {
                    Button("Sign out") {
                        Task { await model.signOut() }
                    }
                    .accessibilityIdentifier("account.signOut")

                    Button("Forget server", role: .destructive) {
                        confirmingForget = true
                    }
                    .accessibilityIdentifier("account.forget")
                } footer: {
                    Text("Sign out ends this app's session on the server. Your browser stays signed in. Forget server also removes the saved address.")
                }
            }
            .disabled(model.isForgetting)
            .navigationTitle("Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Forget \(origin.host)?", isPresented: $confirmingForget, titleVisibility: .visible) {
                Button("Forget server", role: .destructive) {
                    Task { await model.forget() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This signs the app out and removes the saved address.")
            }
            .task { await model.loadIdentity() }
        }
    }
}
