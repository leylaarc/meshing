import MeshCore
import SwiftUI

struct ChatListView: View {
    @ObservedObject var model: AppModel
    @State private var showingNearby = false
    @State private var showingGroup = false
    @State private var showingSettings = false
    @State private var pending: StoredThread?
    @State private var confirmingDelete = false
    @State private var confirmingBlock = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                header
                if model.siteLink.nodeName != nil {
                    siteStatus
                }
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
            .sheet(isPresented: $showingGroup) {
                GroupStartView(model: model) {
                    showingGroup = false
                }
                .presentationBackground(MeshingTheme.background)
            }
            .sheet(isPresented: $showingSettings) {
                SettingsView(model: model)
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
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MeshingTheme.accent)
                Text("Chats")
                    .font(.title2.weight(.semibold))
            }
            .layoutPriority(0)
            Spacer(minLength: 8)
            HStack(spacing: 2) {
                headerButton(symbol: "gearshape", label: "Settings") {
                    showingSettings = true
                }
                headerButton(symbol: "person.3", label: "New group") {
                    showingGroup = true
                }
                Button { showingNearby = true } label: {
                    Text("Find")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MeshingTheme.outgoingText)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(MeshingTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.leading, 8)
                .layoutPriority(1)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, MeshingTheme.screenInset)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    private var siteStatus: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(model.siteLine)
            if let handoff = model.siteLink.handoff {
                Text(handoff)
            }
        }
        .font(.caption)
        .foregroundStyle(MeshingTheme.muted)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, MeshingTheme.screenInset)
        .padding(.bottom, 8)
        .accessibilityElement(children: .combine)
    }

    private func headerButton(symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(MeshingTheme.accent)
                .frame(width: 36, height: 36)
        }
        .buttonStyle(.plain)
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
                    .foregroundStyle(MeshingTheme.outgoingText)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(MeshingTheme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .padding(.horizontal, 36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var threadList: some View {
        List {
            if !model.store.archivedThreads.isEmpty {
                Section {
                    NavigationLink {
                        ArchivedChatsView(model: model)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "archivebox.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(MeshingTheme.outgoingText)
                                .frame(width: MeshingTheme.avatar, height: MeshingTheme.avatar)
                                .background(MeshingTheme.accent, in: Circle())
                            Text("Archived")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(MeshingTheme.text)
                            Spacer(minLength: 8)
                            if model.store.archivedUnread > 0 {
                                UnreadBadge(count: model.store.archivedUnread)
                            }
                            Text("\(model.store.archivedThreads.count)")
                                .font(.body)
                                .foregroundStyle(MeshingTheme.muted)
                        }
                        .padding(.vertical, 12)
                    }
                    .listRowBackground(MeshingTheme.background)
                    .listRowSeparatorTint(MeshingTheme.line)
                }
            }
            if model.store.visibleThreads.isEmpty {
                Section {
                    Text("No one yet")
                        .font(.headline)
                        .foregroundStyle(MeshingTheme.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .listRowBackground(Color.clear)
                    Text("People you message show up here. Archived chats stay at the top.")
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
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .listRowSeparatorTint(MeshingTheme.line)
    }

    private func threadLink(_ thread: StoredThread, archived: Bool = false) -> some View {
        NavigationLink {
            ConversationView(model: model, peerHex: thread.id)
        } label: {
            row(thread)
        }
        .listRowBackground(MeshingTheme.background)
        .listRowSeparatorTint(MeshingTheme.line)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .alignmentGuide(.listRowSeparatorLeading) { dimensions in
            dimensions[.leading] + MeshingTheme.avatar + 14
        }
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
                .tint(Color(red: 0.30, green: 0.50, blue: 0.78))
            } else {
                Button {
                    model.store.archiveThread(thread.id)
                } label: {
                    Label("Archive", systemImage: "archivebox")
                }
                .tint(Color(red: 0.30, green: 0.50, blue: 0.78))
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

private struct ThreadRow: View {
    let thread: StoredThread
    let preview: String

    var body: some View {
        HStack(spacing: 14) {
            Avatar(title: thread.title, size: MeshingTheme.avatar)
            VStack(alignment: .leading, spacing: 3) {
                Text(thread.title)
                    .font(.body.weight(thread.unread > 0 ? .bold : .semibold))
                    .foregroundStyle(MeshingTheme.text)
                Text(preview)
                    .font(.subheadline.weight(thread.unread > 0 ? .semibold : .regular))
                    .foregroundStyle(thread.unread > 0 ? MeshingTheme.text : MeshingTheme.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                if let last = thread.lastMessage {
                    Text(last.sentAt, format: .dateTime.hour().minute())
                        .font(.caption.weight(thread.unread > 0 ? .semibold : .regular))
                        .foregroundStyle(thread.unread > 0 ? MeshingTheme.text : MeshingTheme.muted)
                }
                if thread.retentionRule != .keep || thread.unread > 0 {
                    HStack(spacing: 6) {
                        if thread.retentionRule != .keep {
                            Image(systemName: "timer")
                                .font(.caption)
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
        .padding(.vertical, 14)
        .contentShape(Rectangle())
    }
}

private func messagePreview(_ message: StoredMessage?) -> String {
    guard let message else { return "Say hello" }
    if message.kind == "payment" {
        return "Signed payment"
    }
    if let title = PaymentLinks.listTitle(for: message.text) { return title }
    if let sender = message.sender, !message.outgoing { return "\(sender): \(message.text)" }
    return message.text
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
                    .listRowBackground(MeshingTheme.background)
                    .listRowSeparatorTint(MeshingTheme.line)
                    .alignmentGuide(.listRowSeparatorLeading) { dimensions in
                        dimensions[.leading] + MeshingTheme.avatar + 14
                    }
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
                        .tint(Color(red: 0.30, green: 0.50, blue: 0.78))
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
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .listRowSeparatorTint(MeshingTheme.line)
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
