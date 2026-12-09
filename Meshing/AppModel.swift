import CryptoKit
import Foundation
import MeshCore
import Security
import SwiftUI
import UIKit
import UserNotifications

@MainActor
final class AppModel: ObservableObject {
    @Published var nearby: [NearbyPeer] = []
    @Published var radioOn = false
    @Published private(set) var wallet: PocketWallet
    let store: ChatStore

    private var mesh: BluetoothMesh?
    private var activePeer: String?
    private var askedForNotifications = false

    init(store: ChatStore) {
        self.store = store
        self.wallet = WalletSeal.load()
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
        activePeer = peer.id
    }

    /// Saves an incoming Cashu token into the pocket wallet. The proofs stay on this phone.
    @discardableResult
    func saveCashu(_ raw: String) -> String? {
        do {
            _ = try wallet.claim(raw)
            WalletSeal.save(wallet)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Sends an exact unspent note as one chat message.
    func sendCashu(amount: Int, memo: String, to peerHex: String) throws {
        guard Hex.decode(peerHex) != nil else { return }
        let token = try wallet.send(amount: amount, memo: memo, maxUTF8Bytes: PrivateMessageLimit.bytes)
        WalletSeal.save(wallet)
        send(text: token, to: peerHex)
    }

    func send(text: String, to peerHex: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let peerID = Hex.decode(peerHex) else { return }
        guard let parts = Self.chunks(trimmed) else { return }
        for part in parts {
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
            store.appendIncoming(peerHex: peerHex, title: title, message: message)
            let preview = PaymentLinks.listTitle(for: message.text) ?? message.text
            notify(title: title, body: preview, id: message.id, peerHex: peerHex)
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
    /// A Cashu token or Lightning link stays whole. If one cannot fit, the message is not sent.
    static func chunks(_ text: String) -> [String]? {
        PaymentLinks.chunks(text, limit: PrivateMessageLimit.bytes)
    }
}

enum PrivateMessageLimit {
    static let bytes = 255
}

/// The pocket wallet is bearer secrets, so the file is sealed with a key that stays in the Keychain.
private enum WalletSeal {
    private static let service = "meshing.wallet"
    private static let account = "seal"

    static func load() -> PocketWallet {
        guard let key = key(),
              let sealed = try? Data(contentsOf: fileURL),
              let box = try? AES.GCM.SealedBox(combined: sealed),
              let plain = try? AES.GCM.open(box, using: key),
              let wallet = try? JSONDecoder().decode(PocketWallet.self, from: plain) else {
            return PocketWallet()
        }
        return wallet
    }

    static func save(_ wallet: PocketWallet) {
        guard let key = key(),
              let plain = try? JSONEncoder().encode(wallet),
              let sealed = try? AES.GCM.seal(plain, using: key).combined else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? sealed.write(to: fileURL, options: .atomic)
    }

    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Meshing", isDirectory: true).appendingPathComponent("wallet.sealed")
    }

    private static func key() -> SymmetricKey? {
        if let existing = readKey() { return existing }
        let created = SymmetricKey(size: .bits256)
        let raw = created.withUnsafeBytes { Data($0) }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: raw
        ]
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ] as CFDictionary)
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { return nil }
        return created
    }

    private static func readKey() -> SymmetricKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let raw = item as? Data, raw.count == 32 else { return nil }
        return SymmetricKey(data: raw)
    }
}
