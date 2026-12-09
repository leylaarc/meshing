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
    /// Signed payment bytes. Cleared once a wallet accepts them.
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
    var members: [GroupMember]

    var lastMessage: StoredMessage? { messages.max(by: { $0.sentAt < $1.sentAt }) }
    var retentionRule: Retention { Retention(rawValue: retention) ?? .keep }
    var isGroup: Bool { !members.isEmpty }

    init(id: String, title: String, fingerprint: String, messages: [StoredMessage], retention: String = Retention.keep.rawValue, archived: Bool = false, members: [GroupMember] = []) {
        self.id = id
        self.title = title
        self.fingerprint = fingerprint
        self.messages = messages
        self.retention = retention
        self.archived = archived
        self.members = members
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        fingerprint = try container.decode(String.self, forKey: .fingerprint)
        messages = try container.decode([StoredMessage].self, forKey: .messages)
        retention = try container.decodeIfPresent(String.self, forKey: .retention) ?? Retention.keep.rawValue
        archived = try container.decodeIfPresent(Bool.self, forKey: .archived) ?? false
        members = try container.decodeIfPresent([GroupMember].self, forKey: .members) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, fingerprint, messages, retention, archived, members
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(fingerprint, forKey: .fingerprint)
        try container.encode(messages, forKey: .messages)
        try container.encode(retention, forKey: .retention)
        try container.encode(archived, forKey: .archived)
        try container.encode(members, forKey: .members)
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
        if let previewThreads {
            threads = previewThreads
            return
        }
        load()
        loadBlocked()
        expire()
        expiry = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.expire()
            }
        }
    }

    private var expiry: Timer?

    var hasNickname: Bool { !nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func thread(for peerHex: String) -> StoredThread? {
        threads.first { $0.id == peerHex }
    }

    func isBlocked(_ peerHex: String) -> Bool {
        blocked.contains { $0.id == peerHex }
    }

    var visibleThreads: [StoredThread] { threads.filter { !$0.archived } }
    var archivedThreads: [StoredThread] { threads.filter(\.archived) }

    func deleteThread(_ peerHex: String) {
        threads.removeAll { $0.id == peerHex }
        save()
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
            threads[index].members = merge(threads[index].members, members)
        } else {
            threads.insert(StoredThread(id: id, title: trimmed, fingerprint: "", messages: [], members: members), at: 0)
        }
        save()
    }

    private func merge(_ current: [GroupMember], _ incoming: [GroupMember]) -> [GroupMember] {
        var byID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        for member in incoming {
            if let existing = byID[member.id], !existing.name.isEmpty, member.name.isEmpty {
                continue
            }
            byID[member.id] = member
        }
        return incoming.map { byID[$0.id] ?? $0 }
    }

    func appendIncoming(peerHex: String, title: String, message: StoredMessage) {
        guard !isBlocked(peerHex) else { return }
        openThread(peerHex: peerHex, title: title, fingerprint: thread(for: peerHex)?.fingerprint ?? "")
        guard let index = threads.firstIndex(where: { $0.id == peerHex }) else { return }
        guard !threads[index].messages.contains(where: { $0.id == message.id }) else { return }
        threads[index].messages.append(message)
        threads[index].archived = false
        let updated = threads.remove(at: index)
        threads.insert(updated, at: 0)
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
            if kept.count != threads[index].messages.count {
                threads[index].messages = kept
                changed = true
            }
        }
        if changed { save() }
    }

    func heldPayments() -> [HeldPayment] {
        threads.flatMap { thread in
            thread.messages.compactMap { message in
                guard message.kind == "payment", !message.submitted, let payload = message.payload else { return nil }
                return HeldPayment(
                    messageID: message.id,
                    asset: message.asset ?? "",
                    note: message.text,
                    signedPayload: payload
                )
            }
        }
    }

    func markPaymentSubmitted(_ messageID: String, awaitReceipt: Bool) {
        var changed = false
        for threadIndex in threads.indices {
            guard let messageIndex = threads[threadIndex].messages.firstIndex(where: { $0.id == messageID }) else { continue }
            threads[threadIndex].messages[messageIndex].submitted = true
            threads[threadIndex].messages[messageIndex].payload = nil
            if awaitReceipt {
                threads[threadIndex].messages[messageIndex].receiptPending = true
            }
            changed = true
        }
        if changed { save() }
    }

    func finishReceipt(_ messageID: String) {
        var changed = false
        for threadIndex in threads.indices {
            guard let messageIndex = threads[threadIndex].messages.firstIndex(where: { $0.id == messageID }) else { continue }
            guard threads[threadIndex].messages[messageIndex].receiptPending else { continue }
            threads[threadIndex].messages[messageIndex].receiptPending = false
            changed = true
        }
        if changed { save() }
    }

    func peerHex(forMessage messageID: String) -> String? {
        threads.first { thread in thread.messages.contains { $0.id == messageID } }?.id
    }

    func outgoingPayment(_ messageID: String) -> Bool {
        threads.contains { thread in
            thread.messages.contains { $0.id == messageID && $0.outgoing && $0.kind == "payment" }
        }
    }

    var pendingReceipts: [(peerHex: String, messageID: String)] {
        threads.flatMap { thread in
            thread.messages.compactMap { message in
                guard message.kind == "payment", message.receiptPending else { return nil }
                return (thread.id, message.id)
            }
        }
    }

    func updateStatus(messageID: String, status: DeliveryStatus) {
        for threadIndex in threads.indices {
            guard let messageIndex = threads[threadIndex].messages.firstIndex(where: { $0.id == messageID }) else { continue }
            threads[threadIndex].messages[messageIndex].status = status.rawValue
        }
        save()
    }

    var waitingOutgoing: [(peerHex: String, message: StoredMessage)] {
        threads.flatMap { thread in
            guard !thread.isGroup else { return [(peerHex: String, message: StoredMessage)]() }
            return thread.messages
                .filter { message in
                    guard message.outgoing, message.status == DeliveryStatus.waiting.rawValue else { return false }
                    if message.kind == "text" { return true }
                    return message.kind == "payment" && message.payload != nil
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

    private func save() {
        let stored = threads.map { thread -> StoredThread in
            guard thread.retentionRule == .session else { return thread }
            var copy = thread
            copy.messages = []
            return copy
        }
        guard let data = try? JSONEncoder().encode(stored) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
