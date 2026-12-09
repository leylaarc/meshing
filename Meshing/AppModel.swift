import Combine
import Foundation
import MeshCore
import SwiftUI
import UIKit
import UserNotifications

@MainActor
final class AppModel: ObservableObject {
    @Published var nearby: [NearbyPeer] = []
    @Published var radioOn = false
    let store: ChatStore

    private var mesh: BluetoothMesh?
    /// Chat currently on screen. New messages for anyone else stay unread.
    private var visibleChat: String?
    private var askedForNotifications = false
    private var storeCancellable: AnyCancellable?

    init(store: ChatStore) {
        self.store = store
        storeCancellable = store.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        if store.hasNickname {
            startIfNeeded()
        }
    }

    convenience init() {
        self.init(store: ChatStore())
    }

    func setScenePhase(_ phase: ScenePhase) {
        if phase == .active {
            store.expire()
            if let visibleChat {
                store.markRead(visibleChat)
            }
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
            if !askedForNotifications, mesh != nil {
                askedForNotifications = true
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
            }
        }
        guard mesh != nil else { return }
        let background = phase == .background
        let task = UIApplication.shared.beginBackgroundTask(withName: "meshing.mesh")
        mesh?.setInBackground(background) {
            if task != .invalid {
                UIApplication.shared.endBackgroundTask(task)
            }
        }
    }

    func startIfNeeded() {
        guard mesh == nil, store.hasNickname else { return }
        let identity = IdentityStore.loadOrCreate(nickname: store.nickname)
        let mesh = BluetoothMesh(identity: identity)
        mesh.onEvent = { [weak self] event in
            Task { @MainActor in
                self?.handle(event)
            }
        }
        self.mesh = mesh
        mesh.start()
        for pending in store.waitingOutgoing {
            guard let peerID = Hex.decode(pending.peerHex) else { continue }
            mesh.sendText(pending.message.text, to: peerID, messageID: pending.message.id)
        }
    }

    func finishOnboarding(name: String) {
        updateName(name)
        startIfNeeded()
    }

    func updateName(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        store.nickname = trimmed
        mesh?.setNickname(trimmed)
    }

    func open(_ peer: NearbyPeer) {
        store.openThread(peerHex: peer.id, title: peer.nickname, fingerprint: peer.fingerprint)
        store.unarchiveThread(peer.id)
    }

    func beginViewing(_ peerHex: String) {
        visibleChat = peerHex
        store.markRead(peerHex)
    }

    func endViewing(_ peerHex: String) {
        if visibleChat == peerHex {
            visibleChat = nil
        }
    }

    func send(text: String, to peerHex: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let peerID = Hex.decode(peerHex) else { return }
        for part in Self.chunks(trimmed) {
            let id = UUID().uuidString
            let message = StoredMessage(
                id: id,
                text: part,
                kind: "text",
                asset: nil,
                outgoing: true,
                status: DeliveryStatus.waiting.rawValue,
                sentAt: Date()
            )
            store.appendOutgoing(peerHex: peerHex, message: message)
            mesh?.sendText(part, to: peerID, messageID: id)
        }
    }

    func fingerprintQR(for fingerprint: String) -> String {
        "meshing:\(fingerprint)"
    }

    private func handle(_ event: MeshEvent) {
        switch event {
        case .peers(let peers):
            nearby = peers
            for peer in peers where !store.isBlocked(peer.id) {
                if let index = store.threads.firstIndex(where: { $0.id == peer.id }) {
                    store.openThread(peerHex: peer.id, title: peer.nickname, fingerprint: peer.fingerprint)
                    _ = index
                }
            }
        case .incoming(let chat):
            let peerHex = chat.from.peerHex
            guard !store.isBlocked(peerHex) else { return }
            let title = nearby.first(where: { $0.peerID == chat.from })?.nickname ?? shortName(peerHex)
            let message: StoredMessage
            switch chat.content {
            case .text(let text):
                message = StoredMessage(
                    id: chat.messageID,
                    text: text,
                    kind: "text",
                    asset: nil,
                    outgoing: false,
                    status: DeliveryStatus.delivered.rawValue,
                    sentAt: chat.sentAt
                )
            case .payment(let asset, let note):
                message = StoredMessage(
                    id: chat.messageID,
                    text: note.isEmpty ? "Signed payment is on the way" : note,
                    kind: "payment",
                    asset: asset,
                    outgoing: false,
                    status: DeliveryStatus.delivered.rawValue,
                    sentAt: chat.sentAt
                )
            }
            let onScreen = visibleChat == peerHex && UIApplication.shared.applicationState == .active
            store.appendIncoming(peerHex: peerHex, title: title, message: message, markUnread: !onScreen)
            notify(title: title, body: message.text, id: message.id, peerHex: peerHex)
        case .delivery(let id, let status):
            store.updateStatus(messageID: id, status: status)
        case .radio(let on):
            radioOn = on
        }
    }

    private func notify(title: String, body: String, id: String, peerHex: String) {
        guard UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = peerHex
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    private func shortName(_ peerHex: String) -> String {
        "Phone \(peerHex.prefix(4))"
    }

    /// BitChat private texts are capped at 255 UTF-8 bytes. Longer notes go out as several messages.
    static func chunks(_ text: String) -> [String] {
        var parts: [String] = []
        var current = ""
        for character in text {
            let next = current + String(character)
            if next.utf8.count > PrivateMessageLimit.bytes {
                if !current.isEmpty { parts.append(current) }
                current = String(character)
            } else {
                current = next
            }
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }
}

enum PrivateMessageLimit {
    static let bytes = 255
}
