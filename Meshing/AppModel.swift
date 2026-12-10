import CryptoKit
import Foundation
import MeshCore
import Network
import Security
import SwiftUI
import UIKit
import UserNotifications

@MainActor
final class AppModel: ObservableObject {
    @Published var nearby: [NearbyPeer] = []
    @Published var radioOn = false
    @Published private(set) var wallet: PocketWallet
    @Published private(set) var mintQuote: MintQuote?
    @Published var mintStatus: String?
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
    private var swappingMints = Set<String>()
    private var cashuParts = CashuPartBox()
    private var mintPoll: Task<Void, Never>?
    private var mintInFlight = false
    private let pathMonitor = NWPathMonitor()
    /// Each encrypted copy of a group note, and which chat message it belongs to.
    private var copyOwner: [String: String] = [:]
    private var copyState: [String: DeliveryStatus] = [:]

    init(store: ChatStore) {
        self.store = store
        self.wallet = WalletSeal.load()
        self.mintQuote = MintQuoteStore.load()
        startMintPoll()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in
                self?.online = online
                self?.flushPayments()
                self?.swapPendingCashu()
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
            } else if let parts = CashuParts.wire(pending.message.text, limit: PrivateMessageLimit.bytes), parts.count > 1 {
                for (index, part) in parts.enumerated() {
                    let partID = "\(pending.message.id).\(index)"
                    copyOwner[partID] = pending.message.id
                    mesh.sendText(part, to: peerID, messageID: partID)
                }
            } else {
                mesh.sendText(pending.message.text, to: peerID, messageID: pending.message.id)
            }
        }
        for receipt in store.pendingReceipts {
            guard let peerID = Hex.decode(receipt.peerHex) else { continue }
            mesh.sendPaymentReceipt(for: receipt.messageID, to: peerID)
        }
        for pending in store.waitingGroups {
            if let parts = CashuParts.wire(pending.message.text, limit: PrivateMessageLimit.bytes), parts.count > 1 {
                for (index, part) in parts.enumerated() {
                    fanOut(part, visibleID: pending.message.id, thread: pending.thread, part: index)
                }
            } else {
                fanOut(pending.message.text, visibleID: pending.message.id, thread: pending.thread)
            }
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
            swapPendingCashu()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Asks a mint for a Lightning invoice. The notes arrive after that invoice is paid.
    func requestMint(amount: Int, mintURL: String) async -> String? {
        guard amount > 0 else { return "Enter an amount in sats." }
        mintStatus = nil
        do {
            let quote = try await CashuMint.requestQuote(mintURL: CashuMint.resolvedMintURL(mintURL), amount: amount)
            rememberMint(quote)
            return nil
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? "The mint did not answer."
        }
    }

    func cancelMint() {
        rememberMint(nil)
        mintStatus = nil
    }

    /// Sends notes as one chat message. If they do not add up, asks the mint for change first.
    func sendCashu(amount: Int, memo: String, to peerHex: String) async -> String? {
        guard Hex.decode(peerHex) != nil else { return nil }
        do {
            try sendCashuNow(amount: amount, memo: memo, to: peerHex)
            return nil
        } catch let error as PocketWalletError {
            switch error {
            case .noExactProofs, .tokenTooLong:
                guard online else { return PocketWalletError.needsInternet.errorDescription }
                do {
                    try await makeChange(amount: amount)
                    try sendCashuNow(amount: amount, memo: memo, to: peerHex)
                    return nil
                } catch {
                    return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
            default:
                return error.errorDescription
            }
        } catch {
            return error.localizedDescription
        }
    }

    private func sendCashuNow(amount: Int, memo: String, to peerHex: String) throws {
        let token = try wallet.send(amount: amount, memo: memo, maxUTF8Bytes: CashuParts.maxTokenBytes(limit: PrivateMessageLimit.bytes))
        WalletSeal.save(wallet)
        sendCashuToken(token, to: peerHex)
    }

    /// One chip in the chat. The mesh may carry that token as several 255-byte messages.
    private func sendCashuToken(_ token: String, to peerHex: String) {
        guard let parts = CashuParts.wire(token, limit: PrivateMessageLimit.bytes), !parts.isEmpty else { return }
        let visibleID = UUID().uuidString
        if let thread = store.thread(for: peerHex), thread.isGroup {
            store.appendOutgoing(peerHex: peerHex, message: StoredMessage(
                id: visibleID,
                text: token,
                kind: "group",
                asset: nil,
                outgoing: true,
                status: DeliveryStatus.waiting.rawValue,
                sentAt: Date()
            ))
            for (index, part) in parts.enumerated() {
                fanOut(part, visibleID: visibleID, thread: store.thread(for: peerHex) ?? thread, part: index)
            }
            return
        }
        guard Hex.decode(peerHex) != nil, let peerID = Hex.decode(peerHex) else { return }
        store.appendOutgoing(peerHex: peerHex, message: StoredMessage(
            id: visibleID,
            text: token,
            kind: "text",
            asset: nil,
            outgoing: true,
            status: DeliveryStatus.waiting.rawValue,
            sentAt: Date()
        ))
        for (index, part) in parts.enumerated() {
            let partID = parts.count == 1 ? visibleID : "\(visibleID).\(index)"
            if parts.count > 1 { copyOwner[partID] = visibleID }
            mesh?.sendText(part, to: peerID, messageID: partID)
        }
    }

    private func makeChange(amount: Int) async throws {
        guard let cover = wallet.cover(amount: amount) else {
            throw PocketWalletError.noExactProofs(available: wallet.spendable(), requested: amount)
        }
        let fresh = try await CashuMint.swap(
            mintURL: cover.mintURL,
            unit: "sat",
            inputs: cover.proofs,
            sendAmount: amount
        )
        try wallet.replaceUnspent(mintURL: cover.mintURL, unit: "sat", spent: cover.proofs, received: fresh)
        WalletSeal.save(wallet)
    }

    func sendPayment(asset: String, note: String, signedPayload: Data, to peerHex: String) {
        let asset = asset.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let peerID = Hex.decode(peerHex),
              let assetData = asset.data(using: .utf8), !assetData.isEmpty, assetData.count <= 255,
              let noteData = note.data(using: .utf8), noteData.count <= 255,
              !signedPayload.isEmpty, signedPayload.count <= 255 else { return }
        let id = UUID().uuidString
        store.appendOutgoing(peerHex: peerHex, message: StoredMessage(
            id: id,
            text: note,
            kind: "payment",
            asset: asset,
            outgoing: true,
            status: DeliveryStatus.waiting.rawValue,
            sentAt: Date(),
            payload: signedPayload
        ))
        mesh?.sendPayment(asset: asset, note: note, signedPayload: signedPayload, to: peerID, messageID: id)
    }

    @discardableResult
    func createGroup(title: String, people: [NearbyPeer]) -> String? {
        let trimmed = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        let others = people.filter { !$0.id.isEmpty && !store.isBlocked($0.id) }.prefix(7)
        guard !trimmed.isEmpty, !others.isEmpty else { return nil }
        let id = UUID().uuidString
        var members = [GroupMember(id: selfPeerHex, name: store.nickname)]
        for person in others where person.id != selfPeerHex {
            members.append(GroupMember(id: person.id, name: person.nickname))
        }
        guard members.count >= 2 else { return nil }
        store.openGroup(id: id, title: trimmed, members: members)
        activePeer = id
        return id
    }

    func send(text: String, to peerHex: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let thread = store.thread(for: peerHex), thread.isGroup {
            guard !trimmed.isEmpty else { return }
            guard let parts = Self.chunks(trimmed) else { return }
            for part in parts {
                let id = UUID().uuidString
                store.appendOutgoing(peerHex: peerHex, message: StoredMessage(
                    id: id,
                    text: part,
                    kind: "group",
                    asset: nil,
                    outgoing: true,
                    status: DeliveryStatus.waiting.rawValue,
                    sentAt: Date()
                ))
                fanOut(part, visibleID: id, thread: store.thread(for: peerHex) ?? thread)
            }
            return
        }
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
                if CashuParts.parse(text) != nil {
                    guard let token = cashuParts.add(text) else { return }
                    message = StoredMessage(
                        id: chat.messageID,
                        text: token,
                        kind: "text",
                        asset: nil,
                        outgoing: false,
                        status: DeliveryStatus.delivered.rawValue,
                        sentAt: chat.sentAt
                    )
                } else {
                    message = StoredMessage(
                        id: chat.messageID,
                        text: text,
                        kind: "text",
                        asset: nil,
                        outgoing: false,
                        status: DeliveryStatus.delivered.rawValue,
                        sentAt: chat.sentAt
                    )
                }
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
            case .group(let id, let groupTitle, let sender, let text, let people):
                guard !store.isBlocked(peerHex) else { return }
                var members = people.map { person in
                    GroupMember(id: person.id, name: person.name.isEmpty ? shortName(person.id) : person.name)
                }
                if !members.contains(where: { $0.id == peerHex }) {
                    members.append(GroupMember(id: peerHex, name: sender.isEmpty ? title : sender))
                }
                if !members.contains(where: { $0.id == selfPeerHex }) {
                    members.append(GroupMember(id: selfPeerHex, name: store.nickname))
                }
                store.openGroup(id: id, title: groupTitle, members: members)
                let body: String
                if CashuParts.parse(text) != nil {
                    guard let token = cashuParts.add(text) else { return }
                    body = token
                } else {
                    body = text
                }
                let message = StoredMessage(
                    id: chat.messageID,
                    text: body,
                    kind: "group",
                    asset: nil,
                    outgoing: false,
                    status: DeliveryStatus.delivered.rawValue,
                    sentAt: chat.sentAt,
                    sender: sender.isEmpty ? shortName(peerHex) : sender
                )
                store.appendIncoming(peerHex: id, title: groupTitle, message: message)
                notify(title: groupTitle, body: "\(message.sender ?? sender): \(message.text)", id: message.id, peerHex: id)
                return
            }
            store.appendIncoming(peerHex: peerHex, title: title, message: message)
            if message.kind == "payment" {
                flushPayments()
            }
            let preview = message.kind == "payment"
                ? (message.text.isEmpty ? "Payment on the way" : message.text)
                : (PaymentLinks.listTitle(for: message.text) ?? message.text)
            notify(title: title, body: preview, id: message.id, peerHex: peerHex)
        case .delivery(let id, let status):
            if let paymentID = PaymentReceipt.messageID(fromOutboxID: id) {
                if status == .delivered {
                    store.finishReceipt(paymentID)
                }
                return
            }
            guard let visible = copyOwner[id] else {
                store.updateStatus(messageID: id, status: status)
                return
            }
            copyState[id] = status
            let copies = copyOwner.filter { $0.value == visible }.map(\.key)
            let states = copies.compactMap { copyState[$0] }
            guard states.count == copies.count else { return }
            if states.allSatisfy({ $0 == .delivered }) {
                store.updateStatus(messageID: visible, status: .delivered)
            } else if states.allSatisfy({ $0 == .sent || $0 == .delivered }) {
                store.updateStatus(messageID: visible, status: .sent)
            }
        case .paymentAccepted(let id):
            guard store.outgoingPayment(id) else { break }
            store.markPaymentSubmitted(id, awaitReceipt: false)
        case .radio(let on):
            radioOn = on
        }
    }

    private var selfPeerHex: String {
        IdentityStore.loadOrCreate(nickname: store.nickname).peerID.peerHex
    }

    private func fanOut(_ text: String, visibleID: String, thread: StoredThread, part: Int = 0) {
        let ids = thread.members.compactMap { Hex.decode($0.id) }
        let names = thread.members.map(\.name)
        guard ids.count == thread.members.count else { return }
        for member in thread.members where member.id != selfPeerHex && !store.isBlocked(member.id) {
            guard let peerID = Hex.decode(member.id) else { continue }
            let copy = "\(visibleID)|\(member.id)|\(part)"
            copyOwner[copy] = visibleID
            copyState[copy] = .waiting
            mesh?.sendGroupNote(
                messageID: copy,
                groupID: thread.id,
                title: thread.title,
                senderName: store.nickname,
                text: text,
                memberIDs: ids,
                memberNames: names,
                to: peerID
            )
        }
    }

    private func rememberMint(_ quote: MintQuote?) {
        mintQuote = quote
        if let quote {
            MintQuoteStore.save(quote)
        } else {
            MintQuoteStore.clear()
        }
        startMintPoll()
    }

    private func startMintPoll() {
        mintPoll?.cancel()
        guard mintQuote != nil else { return }
        mintPoll = Task { [weak self] in
            while !Task.isCancelled {
                await self?.collectMintOnce()
                if self?.mintQuote == nil || Task.isCancelled { return }
                try? await Task.sleep(nanoseconds: 4_000_000_000)
            }
        }
    }

    private func collectMintOnce() async {
        guard online, let quote = mintQuote, !mintInFlight else { return }
        mintInFlight = true
        defer { mintInFlight = false }
        do {
            let state = try await CashuMint.quoteState(mintURL: quote.mintURL, quoteID: quote.quoteID)
            guard mintQuote?.quoteID == quote.quoteID else { return }
            switch state {
            case .unpaid:
                if let expiry = quote.expiry, expiry < Int(Date().timeIntervalSince1970) {
                    rememberMint(nil)
                    mintStatus = "That invoice expired."
                }
            case .issued:
                rememberMint(nil)
                mintStatus = "The mint already issued this invoice."
            case .paid:
                let proofs = try await CashuMint.redeem(quote)
                guard mintQuote?.quoteID == quote.quoteID else { return }
                try wallet.keepMinted(mintURL: quote.mintURL, unit: quote.unit, proofs: proofs)
                WalletSeal.save(wallet)
                rememberMint(nil)
                mintStatus = nil
            }
        } catch {
            mintStatus = (error as? LocalizedError)?.errorDescription ?? "The mint did not answer."
        }
    }

    private func swapPendingCashu() {
        guard online else { return }
        for batch in wallet.pendingBatches() {
            let key = batch.mintURL + "\n" + batch.unit
            guard swappingMints.insert(key).inserted else { continue }
            let inputs = batch.proofs
            let mint = batch.mintURL
            let unit = batch.unit
            Task.detached { [weak self] in
                do {
                    let fresh = try await CashuMint.swap(mintURL: mint, unit: unit, inputs: inputs)
                    await self?.storeSwappedCashu(mint: mint, unit: unit, spent: inputs, received: fresh, key: key)
                } catch {
                    await self?.endCashuSwap(key)
                }
            }
        }
    }

    private func storeSwappedCashu(mint: String, unit: String, spent: [CashuProof], received: [CashuProof], key: String) {
        if (try? wallet.finishSwap(mintURL: mint, unit: unit, spent: spent, received: received)) != nil {
            WalletSeal.save(wallet)
        }
        swappingMints.remove(key)
    }

    private func endCashuSwap(_ key: String) {
        swappingMints.remove(key)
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

private enum MintQuoteStore {
    private static let key = "meshing.mintQuote"

    static func load() -> MintQuote? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(MintQuote.self, from: data)
    }

    static func save(_ quote: MintQuote) {
        guard let data = try? JSONEncoder().encode(quote) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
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
