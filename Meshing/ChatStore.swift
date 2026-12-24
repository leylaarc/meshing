import Foundation
import MeshCore

struct StoredMessage: Codable, Identifiable, Equatable {
    var id: String
    var text: String
    var kind: String
    var asset: String?
    var outgoing: Bool
    var status: String
    var sentAt: Date
    var sender: String?
    /// Left empty. Signed payment bytes are discarded and are not submitted.
    var payload: Data?
    var submitted: Bool
    /// This phone still needs to tell the sender that a wallet accepted the payment.
    var receiptPending: Bool

    init(
        id: String,
        text: String,
        kind: String,
        asset: String?,
        outgoing: Bool,
        status: String,
        sentAt: Date,
        sender: String? = nil,
        payload: Data? = nil,
        submitted: Bool = false,
        receiptPending: Bool = false
    ) {
        self.id = id
        self.text = text
        self.kind = kind
        self.asset = asset
        self.outgoing = outgoing
        self.status = status
        self.sentAt = sentAt
        self.sender = sender
        self.payload = payload
        self.submitted = submitted
        self.receiptPending = receiptPending
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        text = try container.decode(String.self, forKey: .text)
        kind = try container.decode(String.self, forKey: .kind)
        asset = try container.decodeIfPresent(String.self, forKey: .asset)
        outgoing = try container.decode(Bool.self, forKey: .outgoing)
        status = try container.decode(String.self, forKey: .status)
        sentAt = try container.decode(Date.self, forKey: .sentAt)
        sender = try container.decodeIfPresent(String.self, forKey: .sender)
        payload = try container.decodeIfPresent(Data.self, forKey: .payload)
        submitted = try container.decodeIfPresent(Bool.self, forKey: .submitted) ?? false
        receiptPending = try container.decodeIfPresent(Bool.self, forKey: .receiptPending) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(text, forKey: .text)
        try container.encode(kind, forKey: .kind)
        try container.encodeIfPresent(asset, forKey: .asset)
        try container.encode(outgoing, forKey: .outgoing)
        try container.encode(status, forKey: .status)
        try container.encode(sentAt, forKey: .sentAt)
        try container.encodeIfPresent(sender, forKey: .sender)
        try container.encodeIfPresent(payload, forKey: .payload)
        try container.encode(submitted, forKey: .submitted)
        try container.encode(receiptPending, forKey: .receiptPending)
    }

    private enum CodingKeys: String, CodingKey {
        case id, text, kind, asset, outgoing, status, sentAt, sender, payload, submitted, receiptPending
    }
}

struct GroupMember: Codable, Identifiable, Equatable {
    var id: String
    var name: String
}

enum Retention: String, Codable, CaseIterable, Identifiable {
    case keep
    case day
    case week
    case session

    var id: String { rawValue }

    var title: String {
        switch self {
        case .keep: "Keep"
        case .day: "24 hours"
        case .week: "7 days"
        case .session: "When Meshing closes"
        }
    }

    var detail: String {
        switch self {
        case .keep: "Stays on this phone."
        case .day: "Each message leaves a day after it was sent."
        case .week: "Each message leaves a week after it was sent."
        case .session: "This chat clears when you leave the app."
        }
    }

    func keeps(_ sentAt: Date, now: Date) -> Bool {
        switch self {
        case .keep, .session:
            true
        case .day:
            sentAt > now.addingTimeInterval(-24 * 60 * 60)
        case .week:
            sentAt > now.addingTimeInterval(-7 * 24 * 60 * 60)
        }
    }
}

struct BlockedPerson: Codable, Identifiable, Equatable {
    var id: String
    var name: String
}

struct StoredThread: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var fingerprint: String
    var messages: [StoredMessage]
    var retention: String
    var archived: Bool
    var unread: Int
    var members: [GroupMember]
    /// People this phone no longer seals new notes for. Notes already in the chat stay.
    var stopped: [String]

    var lastMessage: StoredMessage? { messages.max(by: { $0.sentAt < $1.sentAt }) }
    var retentionRule: Retention { Retention(rawValue: retention) ?? .keep }
    var isGroup: Bool { !members.isEmpty }

    init(id: String, title: String, fingerprint: String, messages: [StoredMessage], retention: String = Retention.keep.rawValue, archived: Bool = false, unread: Int = 0, members: [GroupMember] = [], stopped: [String] = []) {
        self.id = id
        self.title = title
        self.fingerprint = fingerprint
        self.messages = messages
        self.retention = retention
        self.archived = archived
        self.unread = unread
        self.members = members
        self.stopped = stopped
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        fingerprint = try container.decode(String.self, forKey: .fingerprint)
        messages = try container.decode([StoredMessage].self, forKey: .messages)
        retention = try container.decodeIfPresent(String.self, forKey: .retention) ?? Retention.keep.rawValue
        archived = try container.decodeIfPresent(Bool.self, forKey: .archived) ?? false
        unread = try container.decodeIfPresent(Int.self, forKey: .unread) ?? 0
        members = try container.decodeIfPresent([GroupMember].self, forKey: .members) ?? []
        stopped = try container.decodeIfPresent([String].self, forKey: .stopped) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, fingerprint, messages, retention, archived, unread, members, stopped
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(fingerprint, forKey: .fingerprint)
        try container.encode(messages, forKey: .messages)
        try container.encode(retention, forKey: .retention)
        try container.encode(archived, forKey: .archived)
        try container.encode(unread, forKey: .unread)
        try container.encode(members, forKey: .members)
        try container.encode(stopped, forKey: .stopped)
    }
}

@MainActor
final class ChatStore: ObservableObject {
    @Published private(set) var threads: [StoredThread] = []
    @Published private(set) var blocked: [BlockedPerson] = []
    @Published var nickname: String {
        didSet { UserDefaults.standard.set(nickname, forKey: DeviceIdentity.nicknameDefaultsKey) }
    }

    private let fileURL: URL

    init(previewThreads: [StoredThread]? = nil) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = base.appendingPathComponent("Meshing", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appendingPathComponent("chats.json")
        nickname = UserDefaults.standard.string(forKey: DeviceIdentity.nicknameDefaultsKey) ?? ""
        if let data = UserDefaults.standard.data(forKey: Self.nostrPeersKey),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            nostrPeers = decoded
        }
        if let previewThreads {
            threads = previewThreads
            return
        }
        load()
        discardSignedPayloads()
        loadBlocked()
        expire()
        expiry = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.expire()
            }
        }
    }

    private var expiry: Timer?
    private var nostrPeers: [String: String] = [:]
    private static let nostrPeersKey = "meshing.nostr.peers"

    var hasNickname: Bool { !nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func thread(for peerHex: String) -> StoredThread? {
        threads.first { $0.id == peerHex }
    }

    func isBlocked(_ peerHex: String) -> Bool {
        blocked.contains { $0.id == peerHex }
    }

    var visibleThreads: [StoredThread] { threads.filter { !$0.archived } }
    var archivedThreads: [StoredThread] { threads.filter(\.archived) }
    var archivedUnread: Int { archivedThreads.reduce(0) { $0 + $1.unread } }

    func deleteThread(_ peerHex: String) {
        threads.removeAll { $0.id == peerHex }
        save()
    }

    /// Chats, blocks, remembered phones, and the name. Files go before the screen updates.
    func eraseAll() {
        threads = []
        blocked = []
        nostrPeers = [:]
        try? FileManager.default.removeItem(at: fileURL)
        UserDefaults.standard.removeObject(forKey: Self.blockedKey)
        UserDefaults.standard.removeObject(forKey: Self.nostrPeersKey)
        nickname = ""
    }

    func archiveThread(_ peerHex: String) {
        setArchived(peerHex, true)
    }

    func unarchiveThread(_ peerHex: String) {
        setArchived(peerHex, false)
    }

    private func setArchived(_ peerHex: String, _ archived: Bool) {
        guard let index = threads.firstIndex(where: { $0.id == peerHex }) else { return }
        threads[index].archived = archived
        save()
    }

    func block(peerHex: String, name: String) {
        if !isBlocked(peerHex) {
            blocked.append(BlockedPerson(id: peerHex, name: name))
            saveBlocked()
        }
        deleteThread(peerHex)
    }

    func unblock(_ peerHex: String) {
        blocked.removeAll { $0.id == peerHex }
        saveBlocked()
    }

    func openThread(peerHex: String, title: String, fingerprint: String) {
        guard !isBlocked(peerHex) else { return }
        if let index = threads.firstIndex(where: { $0.id == peerHex }) {
            threads[index].title = title
            if !fingerprint.isEmpty { threads[index].fingerprint = fingerprint }
        } else {
            threads.insert(StoredThread(id: peerHex, title: title, fingerprint: fingerprint, messages: []), at: 0)
        }
        save()
    }

    func openGroup(id: String, title: String, members: [GroupMember]) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, members.count >= 2 else { return }
        if let index = threads.firstIndex(where: { $0.id == id }) {
            threads[index].title = trimmed
            threads[index].members = merge(threads[index].members, members, stopped: threads[index].stopped)
        } else {
            let kept = members.filter { !stoppedIDs(id).contains($0.id) }
            threads.insert(StoredThread(id: id, title: trimmed, fingerprint: "", messages: [], members: kept), at: 0)
        }
        save()
    }

    /// New notes from this phone are not sealed for this person. Notes already here stay, and they are not told.
    func stopSending(groupID: String, memberID: String) {
        guard let index = threads.firstIndex(where: { $0.id == groupID }),
              threads[index].members.contains(where: { $0.id == memberID }) else { return }
        if !threads[index].stopped.contains(memberID) {
            threads[index].stopped.append(memberID)
        }
        threads[index].members.removeAll { $0.id == memberID }
        save()
    }

    private func stoppedIDs(_ groupID: String) -> Set<String> {
        Set(threads.first { $0.id == groupID }?.stopped ?? [])
    }

    private func merge(_ current: [GroupMember], _ incoming: [GroupMember], stopped: [String]) -> [GroupMember] {
        let stoppedIDs = Set(stopped)
        var byID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        let arriving = incoming.filter { !stoppedIDs.contains($0.id) }
        for member in arriving {
            if let existing = byID[member.id], !existing.name.isEmpty, member.name.isEmpty {
                continue
            }
            byID[member.id] = member
        }
        return arriving.map { byID[$0.id] ?? $0 }
    }

    func appendIncoming(peerHex: String, title: String, message: StoredMessage, markUnread: Bool = true) {
        guard !isBlocked(peerHex) else { return }
        openThread(peerHex: peerHex, title: title, fingerprint: thread(for: peerHex)?.fingerprint ?? "")
        guard let index = threads.firstIndex(where: { $0.id == peerHex }) else { return }
        guard !threads[index].messages.contains(where: { $0.id == message.id }) else { return }
        threads[index].messages.append(message)
        threads[index].archived = false
        if markUnread {
            threads[index].unread += 1
        }
        let updated = threads.remove(at: index)
        threads.insert(updated, at: 0)
        save()
    }

    func markRead(_ peerHex: String) {
        guard let index = threads.firstIndex(where: { $0.id == peerHex }) else { return }
        guard threads[index].unread != 0 else { return }
        threads[index].unread = 0
        save()
    }

    func appendOutgoing(peerHex: String, message: StoredMessage) {
        guard let index = threads.firstIndex(where: { $0.id == peerHex }) else { return }
        threads[index].messages.append(message)
        threads[index].archived = false
        let updated = threads.remove(at: index)
        threads.insert(updated, at: 0)
        save()
    }

    func setRetention(peerHex: String, _ retention: Retention) {
        guard let index = threads.firstIndex(where: { $0.id == peerHex }) else { return }
        threads[index].retention = retention.rawValue
        expire()
        save()
    }

    func expire(now: Date = Date()) {
        var changed = false
        for index in threads.indices {
            let rule = threads[index].retentionRule
            guard rule == .day || rule == .week else { continue }
            let kept = threads[index].messages.filter { rule.keeps($0.sentAt, now: now) }
            let incomingLeft = kept.filter { !$0.outgoing }.count
            let unread = min(threads[index].unread, incomingLeft)
            if kept.count != threads[index].messages.count || unread != threads[index].unread {
                threads[index].messages = kept
                threads[index].unread = unread
                changed = true
            }
        }
        if changed { save() }
    }

    func updateStatus(messageID: String, status: DeliveryStatus) {
        let rank: [DeliveryStatus: Int] = [.waiting: 0, .sent: 1, .delivered: 2]
        var changed = false
        for threadIndex in threads.indices {
            guard let messageIndex = threads[threadIndex].messages.firstIndex(where: { $0.id == messageID }) else { continue }
            let current = DeliveryStatus(rawValue: threads[threadIndex].messages[messageIndex].status) ?? .waiting
            guard (rank[status] ?? 0) > (rank[current] ?? 0) else { continue }
            threads[threadIndex].messages[messageIndex].status = status.rawValue
            changed = true
        }
        if changed { save() }
    }

    func rememberNostrKey(_ nostrHex: String, for peerHex: String) {
        let key = nostrHex.lowercased()
        guard key.count == 64, nostrPeers[peerHex] != key else { return }
        nostrPeers[peerHex] = key
        guard let data = try? JSONEncoder().encode(nostrPeers) else { return }
        UserDefaults.standard.set(data, forKey: Self.nostrPeersKey)
    }

    func nostrKey(for peerHex: String) -> String? {
        nostrPeers[peerHex]
    }

    func peerHex(forNostrKey nostrHex: String) -> String? {
        let key = nostrHex.lowercased()
        return nostrPeers.first { $0.value == key }?.key
    }

    /// Outgoing notes that never reached a filled check. The relay path retries these once Bluetooth goes quiet.
    var undeliveredOutgoing: [(peerHex: String, message: StoredMessage)] {
        threads.flatMap { thread in
            guard !thread.isGroup else { return [(peerHex: String, message: StoredMessage)]() }
            return thread.messages
                .filter { $0.outgoing && $0.kind == "text" && $0.status != DeliveryStatus.delivered.rawValue }
                .map { (thread.id, $0) }
        }
    }

    var waitingOutgoing: [(peerHex: String, message: StoredMessage)] {
        threads.flatMap { thread in
            guard !thread.isGroup else { return [(peerHex: String, message: StoredMessage)]() }
            return thread.messages
                .filter { message in
                    message.outgoing && message.status == DeliveryStatus.waiting.rawValue && message.kind == "text"
                }
                .map { (thread.id, $0) }
        }
    }

    var waitingGroups: [(thread: StoredThread, message: StoredMessage)] {
        threads.flatMap { thread in
            guard thread.isGroup else { return [(thread: StoredThread, message: StoredMessage)]() }
            return thread.messages
                .filter { $0.outgoing && $0.status == DeliveryStatus.waiting.rawValue && $0.kind == "group" }
                .map { (thread, $0) }
        }
    }

    /// Group notes that have not reached every member. Each member's copy can still go out on the relay.
    var undeliveredGroups: [(thread: StoredThread, message: StoredMessage)] {
        threads.flatMap { thread in
            guard thread.isGroup else { return [(thread: StoredThread, message: StoredMessage)]() }
            return thread.messages
                .filter { $0.outgoing && $0.kind == "group" && $0.status != DeliveryStatus.delivered.rawValue }
                .map { (thread, $0) }
        }
    }

    private func loadBlocked() {
        guard let data = UserDefaults.standard.data(forKey: Self.blockedKey),
              let decoded = try? JSONDecoder().decode([BlockedPerson].self, from: data) else { return }
        blocked = decoded
    }

    private func saveBlocked() {
        guard let data = try? JSONEncoder().encode(blocked) else { return }
        UserDefaults.standard.set(data, forKey: Self.blockedKey)
    }

    private static let blockedKey = "meshing.blocked"

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([StoredThread].self, from: data) else { return }
        threads = decoded
    }

    /// Signed payment bytes are not kept and are not handed to a wallet.
    private func discardSignedPayloads() {
        var changed = false
        for threadIndex in threads.indices {
            for messageIndex in threads[threadIndex].messages.indices {
                guard threads[threadIndex].messages[messageIndex].payload != nil
                    || threads[threadIndex].messages[messageIndex].receiptPending else { continue }
                threads[threadIndex].messages[messageIndex].payload = nil
                threads[threadIndex].messages[messageIndex].receiptPending = false
                changed = true
            }
        }
        if changed { save() }
    }

    private func save() {
        let stored = threads.map { thread -> StoredThread in
            guard thread.retentionRule == .session else { return thread }
            var copy = thread
            copy.messages = []
            copy.unread = 0
            return copy
        }
        guard let data = try? JSONEncoder().encode(stored) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
