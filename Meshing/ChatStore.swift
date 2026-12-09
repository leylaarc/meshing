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

    var lastMessage: StoredMessage? { messages.max(by: { $0.sentAt < $1.sentAt }) }
    var retentionRule: Retention { Retention(rawValue: retention) ?? .keep }

    init(id: String, title: String, fingerprint: String, messages: [StoredMessage], retention: String = Retention.keep.rawValue, archived: Bool = false, unread: Int = 0) {
        self.id = id
        self.title = title
        self.fingerprint = fingerprint
        self.messages = messages
        self.retention = retention
        self.archived = archived
        self.unread = unread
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
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, fingerprint, messages, retention, archived, unread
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
    var archivedUnread: Int { archivedThreads.reduce(0) { $0 + $1.unread } }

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
        for threadIndex in threads.indices {
            guard let messageIndex = threads[threadIndex].messages.firstIndex(where: { $0.id == messageID }) else { continue }
            threads[threadIndex].messages[messageIndex].status = status.rawValue
        }
        save()
    }

    var waitingOutgoing: [(peerHex: String, message: StoredMessage)] {
        threads.flatMap { thread in
            thread.messages
                .filter { $0.outgoing && $0.status == DeliveryStatus.waiting.rawValue && $0.kind == "text" }
                .map { (thread.id, $0) }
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
            copy.unread = 0
            return copy
        }
        guard let data = try? JSONEncoder().encode(stored) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
