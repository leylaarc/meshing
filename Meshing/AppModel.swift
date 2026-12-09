import Foundation
import MeshCore
import Network
import SwiftUI
import UIKit
import UserNotifications

@MainActor
final class AppModel: ObservableObject {
    @Published var nearby: [NearbyPeer] = []
    @Published var radioOn = false
    let store: ChatStore

    /// A wallet sets this to take signed payloads once this phone has internet.
    /// Return true only after the bytes are accepted. Return false to try again later.
    var paymentSubmitter: ((HeldPayment) -> Bool)? {
        didSet { flushPayments() }
    }

    private var mesh: BluetoothMesh?
    private var activePeer: String?
    private var askedForNotifications = false
    private var online = false
    private var submitting = Set<String>()
    private let pathMonitor = NWPathMonitor()

    init(store: ChatStore) {
        self.store = store
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in
                self?.online = online
                self?.flushPayments()
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "meshing.reachability"))
        if store.hasNickname {
            startIfNeeded()
        }
    }

    deinit {
        pathMonitor.cancel()
    }

    convenience init() {
        self.init(store: ChatStore())
    }

    func setScenePhase(_ phase: ScenePhase) {
        if phase == .active {
            store.expire()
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
            if pending.message.kind == "payment", let payload = pending.message.payload {
                mesh.sendPayment(
                    asset: pending.message.asset ?? "",
                    note: pending.message.text,
                    signedPayload: payload,
                    to: peerID,
                    messageID: pending.message.id
                )
            } else {
                mesh.sendText(pending.message.text, to: peerID, messageID: pending.message.id)
            }
        }
        for receipt in store.pendingReceipts {
            guard let peerID = Hex.decode(receipt.peerHex) else { continue }
            mesh.sendPaymentReceipt(for: receipt.messageID, to: peerID)
        }
    }

    func sendPayment(asset: String, note: String, signedPayload: Data, to peerHex: String) {
        let asset = asset.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let peerID = Hex.decode(peerHex),
              let assetData = asset.data(using: .utf8), !assetData.isEmpty, assetData.count <= 255,
              let noteData = note.data(using: .utf8), noteData.count <= 255,
              !signedPayload.isEmpty, signedPayload.count <= 255 else { return }
        let id = UUID().uuidString
        let message = StoredMessage(
            id: id,
            text: note,
            kind: "payment",
            asset: asset,
            outgoing: true,
            status: DeliveryStatus.waiting.rawValue,
            sentAt: Date(),
            payload: signedPayload
        )
        store.appendOutgoing(peerHex: peerHex, message: message)
        mesh?.sendPayment(asset: asset, note: note, signedPayload: signedPayload, to: peerID, messageID: id)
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
        activePeer = peer.id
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
            case .payment(let asset, let note, let signedPayload):
                message = StoredMessage(
                    id: chat.messageID,
                    text: note,
                    kind: "payment",
                    asset: asset,
                    outgoing: false,
                    status: DeliveryStatus.delivered.rawValue,
                    sentAt: chat.sentAt,
                    payload: signedPayload
                )
            }
            store.appendIncoming(peerHex: peerHex, title: title, message: message)
            if message.kind == "payment" {
                flushPayments()
            }
            let body = message.kind == "payment"
                ? (message.text.isEmpty ? "Payment on the way" : message.text)
                : message.text
            notify(title: title, body: body, id: message.id, peerHex: peerHex)
        case .delivery(let id, let status):
            if let paymentID = PaymentReceipt.messageID(fromOutboxID: id) {
                if status == .delivered {
                    store.finishReceipt(paymentID)
                }
            } else {
                store.updateStatus(messageID: id, status: status)
            }
        case .paymentAccepted(let id):
            guard store.outgoingPayment(id) else { break }
            store.markPaymentSubmitted(id, awaitReceipt: false)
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

    private func flushPayments() {
        guard online, let paymentSubmitter else { return }
        let accepted = PaymentHandoff.attempt(store.heldPayments(), online: true) { payment in
            guard store.heldPayments().contains(where: { $0.messageID == payment.messageID }) else { return false }
            guard submitting.insert(payment.messageID).inserted else { return false }
            defer { submitting.remove(payment.messageID) }
            return paymentSubmitter(payment)
        }
        for id in accepted {
            store.markPaymentSubmitted(id, awaitReceipt: true)
            guard let peerHex = store.peerHex(forMessage: id), let peerID = Hex.decode(peerHex) else { continue }
            mesh?.sendPaymentReceipt(for: id, to: peerID)
        }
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
