import SwiftUI

/// The rooms the person belongs to. Opening one pushes its conversation.
struct RoomListView: View {
    let model: AppModel
    let session: ChatSession

    @State private var path: [Room] = []
    @State private var showingAccount = false
    @Environment(\.scenePhase) private var scenePhase

    private var rooms: RoomListModel { session.rooms }

    var body: some View {
        NavigationStack(path: $path) {
            list
                .navigationTitle(session.origin.host)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showingAccount = true
                        } label: {
                            Label("Account", systemImage: "person.crop.circle")
                        }
                        .accessibilityIdentifier("rooms.account")
                    }
                }
                .navigationDestination(for: Room.self) { room in
                    ConversationView(
                        model: session.conversation(for: room) { model.sessionExpired() },
                        onRead: { rooms.markRead(room.id) }
                    )
                    .id(room.id)
                }
                .refreshable { await rooms.load() }
        }
        .task { await rooms.load() }
        // Back from a room or from the background: unread marks have moved.
        .onChange(of: path.isEmpty) { _, atList in
            if atList { Task { await rooms.load() } }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await rooms.load() } }
        }
        // A room the person was removed from can't stay open.
        .onChange(of: rooms.rooms.map(\.id)) { _, ids in
            path.removeAll { !ids.contains($0.id) }
        }
        .sheet(isPresented: $showingAccount) {
            AccountView(model: model, origin: session.origin)
        }
    }

    @ViewBuilder
    private var list: some View {
        switch rooms.phase {
        case .loading:
            ProgressView().accessibilityIdentifier("rooms.loading")
        case .failed:
            ContentUnavailableView {
                Label("Couldn't load rooms", systemImage: "wifi.slash")
            } description: {
                Text("Check your connection and try again.")
            } actions: {
                Button("Try again") { Task { await rooms.load() } }
                    .accessibilityIdentifier("rooms.retry")
            }
        case .loaded:
            List {
                if rooms.isStale {
                    Text("Couldn't refresh. Pull down to try again.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                section("Rooms", rooms.sharedRooms)
                section("Direct messages", rooms.directRooms)
            }
            .listStyle(.insetGrouped)
            .accessibilityIdentifier("rooms.list")
            .overlay {
                if rooms.rooms.isEmpty {
                    ContentUnavailableView("No rooms yet", systemImage: "bubble.left.and.bubble.right")
                }
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [Room]) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { room in
                    NavigationLink(value: room) {
                        HStack(spacing: 12) {
                            Image(systemName: room.isDirect ? "person.fill" : (room.kind == "closed" ? "lock.fill" : "number"))
                                .foregroundStyle(.secondary)
                                .frame(width: 22)
                                .accessibilityHidden(true)
                            Text(room.name)
                                .fontWeight(room.unread ? .semibold : .regular)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            if room.unread {
                                Circle()
                                    .fill(.tint)
                                    .frame(width: 10, height: 10)
                                    .accessibilityLabel("Unread")
                            }
                        }
                    }
                    .accessibilityIdentifier("rooms.room.\(room.id)")
                }
            }
        }
    }
}

extension Room: Hashable {
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}
