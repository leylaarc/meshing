import SwiftUI

struct ChatListView: View {
    @ObservedObject var model: AppModel
    @State private var showingNearby = false
    @State private var showingGuide = false
    @State private var showingName = false
    @State private var pending: StoredThread?
    @State private var confirmingDelete = false
    @State private var confirmingBlock = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                header
                if model.store.visibleThreads.isEmpty && model.store.archivedThreads.isEmpty {
                    empty
                } else {
                    threadList
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(MeshingTheme.background)
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showingNearby) {
                NavigationStack {
                    NearbyPeopleView(model: model) {
                        showingNearby = false
                    }
                    .navigationTitle("Nearby")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbarBackground(MeshingTheme.background, for: .navigationBar)
                    .toolbarBackground(.visible, for: .navigationBar)
                    .toolbarColorScheme(.dark, for: .navigationBar)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { showingNearby = false }
                        }
                    }
                }
                .presentationBackground(MeshingTheme.background)
            }
            .sheet(isPresented: $showingGuide) {
                OnboardingView(model: model, review: true) {
                    showingGuide = false
                }
                .presentationBackground(MeshingTheme.background)
            }
            .sheet(isPresented: $showingName) {
                NameTagSheet(model: model)
                    .presentationDetents([.medium])
                    .presentationBackground(MeshingTheme.background)
            }
            .confirmationDialog("Delete this chat?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete chat", role: .destructive) {
                    if let pending { model.store.deleteThread(pending.id) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Messages in this chat are removed from this phone. \(pending?.title ?? "They") can still reach you.")
            }
            .confirmationDialog("Block \(pending?.title ?? "this phone")?", isPresented: $confirmingBlock, titleVisibility: .visible) {
                Button("Block", role: .destructive) {
                    if let pending { model.store.block(peerHex: pending.id, name: pending.title) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This chat is removed. Later messages from this phone stay hidden, and they are not told.")
            }
        }
        .foregroundStyle(MeshingTheme.text)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Meshing")
                    .font(.title3.weight(.semibold))
                Text(model.radioOn ? "People you have already reached" : "Bluetooth is off")
                    .font(.caption)
                    .foregroundStyle(MeshingTheme.muted)
            }
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                headerButton(symbol: "info.circle", label: "How it works") {
                    showingGuide = true
                }
                headerButton(symbol: "person.crop.circle", label: "Your name") {
                    showingName = true
                }
                Button { showingNearby = true } label: {
                    Text("Find")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .background(MeshingTheme.accent.opacity(0.16), in: Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(MeshingTheme.accent)
            }
        }
        .padding(.horizontal, MeshingTheme.screenInset)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    private func headerButton(symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .frame(width: 32, height: 32)
                .background(MeshingTheme.surfaceRaised, in: Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(MeshingTheme.text)
        .accessibilityLabel(label)
    }

    private var empty: some View {
        VStack(spacing: 14) {
            Spacer()
            Text("No one yet")
                .font(.headline)
            Text("People you message show up here. Start with whoever is close enough to reach.")
                .font(.subheadline)
                .foregroundStyle(MeshingTheme.muted)
                .multilineTextAlignment(.center)
            Button { showingNearby = true } label: {
                Text("Find someone")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(MeshingTheme.accent.opacity(0.16), in: Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(MeshingTheme.accent)
            Spacer()
        }
        .padding(.horizontal, 36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var threadList: some View {
        List {
            if model.store.visibleThreads.isEmpty {
                Section {
                    Text("No one yet")
                        .font(.headline)
                        .foregroundStyle(MeshingTheme.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .listRowBackground(Color.clear)
                    Text("People you message show up here. Archived chats stay in the list below.")
                        .font(.subheadline)
                        .foregroundStyle(MeshingTheme.muted)
                        .listRowBackground(Color.clear)
                }
            } else {
                Section {
                    ForEach(model.store.visibleThreads) { thread in
                        threadLink(thread, archived: false)
                    }
                }
            }
            if !model.store.archivedThreads.isEmpty {
                Section {
                    NavigationLink {
                        ArchivedChatsView(model: model)
                    } label: {
                        HStack(spacing: 12) {
                            Label("Archived", systemImage: "archivebox")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(MeshingTheme.text)
                            Spacer(minLength: 8)
                            if model.store.archivedUnread > 0 {
                                UnreadBadge(count: model.store.archivedUnread)
                            }
                        }
                    }
                    .listRowBackground(MeshingTheme.surface)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .listSectionSpacing(16)
    }

    private func threadLink(_ thread: StoredThread, archived: Bool = false) -> some View {
        NavigationLink {
            ConversationView(model: model, peerHex: thread.id)
        } label: {
            row(thread)
        }
        .listRowBackground(MeshingTheme.surface)
        .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                pending = thread
                confirmingDelete = true
            } label: {
                Label("Delete", systemImage: "trash")
            }
            if archived {
                Button {
                    model.store.unarchiveThread(thread.id)
                } label: {
                    Label("Unarchive", systemImage: "tray.and.arrow.up")
                }
                .tint(Color(red: 0.25, green: 0.45, blue: 0.72))
            } else {
                Button {
                    model.store.archiveThread(thread.id)
                } label: {
                    Label("Archive", systemImage: "archivebox")
                }
                .tint(Color(white: 0.28))
            }
        }
        .contextMenu {
            if archived {
                Button("Unarchive") { model.store.unarchiveThread(thread.id) }
            } else {
                Button("Archive") { model.store.archiveThread(thread.id) }
            }
            Button("Delete chat", role: .destructive) {
                pending = thread
                confirmingDelete = true
            }
            Button("Block", role: .destructive) {
                pending = thread
                confirmingBlock = true
            }
        }
    }

    private func row(_ thread: StoredThread) -> some View {
        ThreadRow(thread: thread, preview: messagePreview(thread.lastMessage))
    }
}

private func messagePreview(_ message: StoredMessage?) -> String {
    guard let message else { return "Say hello" }
    if message.kind == "payment" { return "Payment on the way" }
    return message.text
}

private struct ThreadRow: View {
    let thread: StoredThread
    let preview: String

    var body: some View {
        HStack(spacing: 12) {
            Avatar(title: thread.title, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(thread.title)
                    .font(.subheadline.weight(thread.unread > 0 ? .bold : .semibold))
                    .foregroundStyle(MeshingTheme.text)
                Text(preview)
                    .font(.caption.weight(thread.unread > 0 ? .semibold : .regular))
                    .foregroundStyle(thread.unread > 0 ? MeshingTheme.text : MeshingTheme.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                if let last = thread.lastMessage {
                    Text(last.sentAt, format: .dateTime.hour().minute())
                        .font(.caption2.weight(thread.unread > 0 ? .semibold : .regular))
                        .foregroundStyle(thread.unread > 0 ? MeshingTheme.text : MeshingTheme.muted)
                }
                if thread.retentionRule != .keep || thread.unread > 0 {
                    HStack(spacing: 6) {
                        if thread.retentionRule != .keep {
                            Image(systemName: "timer")
                                .font(.caption2)
                                .foregroundStyle(MeshingTheme.accent)
                                .accessibilityLabel(thread.retentionRule.title)
                        }
                        if thread.unread > 0 {
                            UnreadBadge(count: thread.unread)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }
}

private struct ArchivedChatsView: View {
    @ObservedObject var model: AppModel
    @State private var pending: StoredThread?
    @State private var confirmingDelete = false
    @State private var confirmingBlock = false

    var body: some View {
        List {
            Section {
                ForEach(model.store.archivedThreads) { thread in
                    NavigationLink {
                        ConversationView(model: model, peerHex: thread.id)
                    } label: {
                        ThreadRow(thread: thread, preview: messagePreview(thread.lastMessage))
                    }
                    .listRowBackground(MeshingTheme.surface)
                    .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            pending = thread
                            confirmingDelete = true
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        Button {
                            model.store.unarchiveThread(thread.id)
                        } label: {
                            Label("Unarchive", systemImage: "tray.and.arrow.up")
                        }
                        .tint(Color(red: 0.25, green: 0.45, blue: 0.72))
                    }
                    .contextMenu {
                        Button("Unarchive") { model.store.unarchiveThread(thread.id) }
                        Button("Delete chat", role: .destructive) {
                            pending = thread
                            confirmingDelete = true
                        }
                        Button("Block", role: .destructive) {
                            pending = thread
                            confirmingBlock = true
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(MeshingTheme.background)
        .navigationTitle("Archived")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(MeshingTheme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .confirmationDialog("Delete this chat?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete chat", role: .destructive) {
                if let pending { model.store.deleteThread(pending.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Messages in this chat are removed from this phone. \(pending?.title ?? "They") can still reach you.")
        }
        .confirmationDialog("Block \(pending?.title ?? "this phone")?", isPresented: $confirmingBlock, titleVisibility: .visible) {
            Button("Block", role: .destructive) {
                if let pending { model.store.block(peerHex: pending.id, name: pending.title) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This chat is removed. Later messages from this phone stay hidden, and they are not told.")
        }
    }
}
