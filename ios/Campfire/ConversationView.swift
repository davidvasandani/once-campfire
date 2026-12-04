import SwiftUI

/// One room: history, live messages and the composer.
struct ConversationView: View {
    @State var model: ConversationModel
    let onRead: () -> Void

    @State private var draft = ""
    @FocusState private var composing: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    private static let bottom = "conversation.bottom"

    var body: some View {
        VStack(spacing: 0) {
            messages
            if model.connection == .reconnecting {
                Text("Reconnecting…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
                    .accessibilityIdentifier("conversation.reconnecting")
            }
            if model.isTooLong(draft) {
                Text("That's too long to send. Shorten it to \(ConversationModel.maxBodyLength) characters.")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 16)
                    .accessibilityIdentifier("composer.tooLong")
            }
            composer
        }
        .navigationTitle(model.room.name)
        .navigationBarTitleDisplayMode(.inline)
        // Following a room tells the server it is being read, which holds
        // back its unread mark. In the background nobody is reading, so the
        // connection is dropped and made again on return.
        .task(id: scenePhase == .background) {
            guard scenePhase != .background else { return }
            onRead()
            await model.run()
        }
        .onChange(of: model.accessLost) { _, lost in
            if lost { dismiss() }
        }
    }

    @ViewBuilder
    private var messages: some View {
        switch model.phase {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            ContentUnavailableView {
                Label("Couldn't load messages", systemImage: "wifi.slash")
            } actions: {
                Button("Try again") { Task { await model.loadLatest() } }
            }
            .frame(maxHeight: .infinity)
        case .loaded:
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if model.hasOlder {
                            Button(model.isLoadingOlder ? "Loading…" : "Load earlier messages") {
                                Task { await model.loadOlder() }
                            }
                            .font(.footnote)
                            .frame(maxWidth: .infinity)
                            .disabled(model.isLoadingOlder)
                            .accessibilityIdentifier("conversation.older")
                        }
                        ForEach(model.messages) { message in
                            MessageRow(message: message)
                                .id(message.id)
                        }
                        ForEach(model.pending) { item in
                            PendingRow(
                                item: item,
                                onRetry: { Task { await model.retry(item.id) } },
                                onDiscard: { model.discard(item.id) }
                            )
                        }
                        Color.clear.frame(height: 1).id(Self.bottom)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .defaultScrollAnchor(.bottom)
                .scrollDismissesKeyboard(.interactively)
                .accessibilityIdentifier("conversation.messages")
                .onChange(of: model.messages.last?.id) { _, _ in
                    withAnimation { proxy.scrollTo(Self.bottom, anchor: .bottom) }
                }
                .onChange(of: model.pending.count) { _, _ in
                    withAnimation { proxy.scrollTo(Self.bottom, anchor: .bottom) }
                }
            }
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message \(model.room.name)", text: $draft, axis: .vertical)
                .lineLimit(1...6)
                .focused($composing)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 18))
                .accessibilityIdentifier("composer.field")

            Button {
                // The draft is cleared only for text the model takes.
                let text = draft
                guard model.canSend(text) else { return }
                draft = ""
                Task { await model.send(text) }
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 30))
            }
            .disabled(!model.canSend(draft))
            .accessibilityLabel("Send")
            .accessibilityIdentifier("composer.send")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

private struct MessageRow: View {
    let message: Message

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(message.creator.name)
                    .font(.subheadline.weight(.semibold))
                Text(message.createdAt, format: .dateTime.month(.abbreviated).day().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let attachment = message.attachment {
                Label(attachment.filename, systemImage: "paperclip")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            if message.attachment == nil || message.body.plainText != message.attachment?.filename {
                Text(message.body.plainText)
                    .font(.body)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("message.body.\(message.id)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PendingRow: View {
    let item: ConversationModel.Pending
    let onRetry: () -> Void
    let onDiscard: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.body)
                .font(.body)
                .foregroundStyle(.secondary)
            if item.failed {
                HStack(spacing: 16) {
                    Text("Not sent")
                        .foregroundStyle(.red)
                    Button("Try again", action: onRetry)
                        .accessibilityIdentifier("pending.retry")
                    Button("Delete", role: .destructive, action: onDiscard)
                }
                .font(.footnote)
            } else {
                Text("Sending…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("pending.\(item.id)")
    }
}
