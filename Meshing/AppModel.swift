import Combine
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
    @Published var siteLink = SiteLink.empty
    /// Result of opening a key link, shown after the other phone scans a compare-keys code.
    @Published var keyCheck: String?
    @Published private(set) var wallet: PocketWallet
    @Published private(set) var mintQuote: MintQuote?
    @Published var mintStatus: String?
    let store: ChatStore

    private var mesh: BluetoothMesh?
    private var activePeer: String?
    /// Chat currently on screen. New messages for anyone else stay unread.
    private var visibleChat: String?
    private var askedForNotifications = false
    private var storeCancellable: AnyCancellable?
    private var online = false
    private var swappingMints = Set<String>()
    private var cashuParts = CashuPartBox()
    private var mintInFlight = false
    private let pathMonitor = NWPathMonitor()
    private var nostr: NostrClient?
    private var nostrIdentity: NostrIdentity?
    private var nostrEvents: [String: String] = [:]
    private var nostrQueued = Set<String>()
    private var nostrTickets: [String: NostrSendTicket] = [:]
    private var nostrLoop: Task<Void, Never>?
    /// Each encrypted copy of a group note, and which chat message it belongs to.
    private var copyOwner: [String: String] = [:]
    private var copyState: [String: DeliveryStatus] = [:]

    init(store: ChatStore) {
        self.store = store
        self.wallet = WalletSeal.load()
        self.mintQuote = MintQuoteStore.load()
        storeCancellable = store.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in
                self?.online = online
                self?.settleOpenQuote()
                self?.swapPendingCashu()
                if online { self?.flushNostrWaiting() }
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "meshing.reachability"))
        if store.hasNickname {
            startIfNeeded()
        }
    }

    deinit {
        pathMonitor.cancel()
        nostrLoop?.cancel()
        nostr?.stop()
    }

    convenience init() {
        self.init(store: ChatStore())
    }

    func setScenePhase(_ phase: ScenePhase) {
        if phase == .active {
            store.expire()
            settleOpenQuote()
            if let visibleChat {
                store.markRead(visibleChat)
            }
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
            if !askedForNotifications, mesh != nil {
                askedForNotifications = true
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
            }
            nostr?.nudge()
            flushNostrWaiting()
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
        let nostrIdentity = NostrIdentity.loadOrCreate()
        self.nostrIdentity = nostrIdentity
        let mesh = BluetoothMesh(identity: identity)
        mesh.engine.nostrPublicKey = nostrIdentity.publicKey
        mesh.onEvent = { [weak self] event in
            Task { @MainActor in
                self?.handle(event)
            }
        }
        self.mesh = mesh
        let client = NostrClient()
        client.onGiftWrap = { [weak self] event in
            Task { @MainActor in
                await self?.receiveNostr(event)
            }
        }
        client.onPublished = { [weak self] eventID in
            Task { @MainActor in
                guard let self, let messageID = self.nostrEvents[eventID] else { return }
                self.noteDelivery(id: messageID, status: .sent)
                self.finishNostrAttempt(messageID)
            }
        }
        client.onRejected = { [weak self] eventID in
            Task { @MainActor in
                guard let self, let messageID = self.nostrEvents.removeValue(forKey: eventID) else { return }
                self.nostrQueued.remove(messageID)
                self.finishNostrAttempt(messageID)
                self.flushNostrWaiting()
            }
        }
        client.start(watching: nostrIdentity.publicKeyHex)
        nostr = client
        nostrLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                self?.flushNostrWaiting()
            }
        }
        mesh.start()
        for pending in store.waitingOutgoing {
            guard let peerID = Hex.decode(pending.peerHex) else { continue }
            if let parts = CashuParts.wire(pending.message.text, limit: PrivateMessageLimit.bytes), parts.count > 1 {
                for (index, part) in parts.enumerated() {
                    let partID = "\(pending.message.id).\(index)"
                    copyOwner[partID] = pending.message.id
                    sendDirect(part, to: peerID, messageID: partID)
                }
            } else {
                sendDirect(pending.message.text, to: peerID, messageID: pending.message.id)
            }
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

    /// Chats, name, keys, and bitcoin notes. The notes cannot be brought back.
    func eraseEverything() {
        nostrLoop?.cancel()
        nostrLoop = nil
        for ticket in nostrTickets.values { ticket.end() }
        nostrTickets = [:]
        nostrEvents = [:]
        nostrQueued = []
        nostr?.stop()
        nostr = nil
        nostrIdentity = nil
        mesh?.stop()
        mesh = nil
        nearby = []
        radioOn = false
        keyCheck = nil
        activePeer = nil
        visibleChat = nil
        copyOwner = [:]
        copyState = [:]
        cashuParts = CashuPartBox()
        swappingMints = []
        mintInFlight = false
        mintStatus = nil
        WalletSeal.erase()
        MintQuoteStore.clear()
        IdentityStore.erase()
        wallet = PocketWallet()
        mintQuote = nil
        store.eraseAll()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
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
        guard !peer.isRelay else { return }
        store.openThread(peerHex: peer.id, title: peer.nickname, fingerprint: peer.fingerprint)
        store.unarchiveThread(peer.id)
        activePeer = peer.id
    }

    func isSiteNode(_ peerHex: String) -> Bool {
        nearby.contains { $0.id == peerHex && $0.isRelay }
    }

    var visibleChats: [StoredThread] {
        store.visibleThreads.filter { !isSiteNode($0.id) }
    }

    var archivedChats: [StoredThread] {
        store.archivedThreads.filter { !isSiteNode($0.id) }
    }

    var archivedUnread: Int {
        archivedChats.reduce(0) { $0 + $1.unread }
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

    /// Asks the mint at `mintURL` for a Lightning invoice. An empty address is refused.
    func requestMint(amount: Int, mintURL: String) async -> String? {
        guard amount > 0 else { return "Enter an amount in sats." }
        let address = mintURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.lowercased().hasPrefix("https://") || address.lowercased().hasPrefix("http://") else {
            return "Paste the link of the place that will hold the bitcoin. This phone does not pick one."
        }
        if let open = mintQuote {
            await settle(open)
            if mintQuote != nil {
                return "An invoice is already on screen. Pay that one, or tap Discard. A new invoice will not see the payment you already sent."
            }
        }
        mintStatus = nil
        do {
            let quote = try await CashuMint.requestQuote(mintURL: address, amount: amount)
            mintQuote = quote
            MintQuoteStore.save(quote)
            return nil
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? "The mint did not answer."
        }
    }

    func cancelMint() {
        mintQuote = nil
        MintQuoteStore.clear()
        mintStatus = nil
    }

    func refreshMint() {
        guard let quote = mintQuote else { return }
        Task { await settle(quote) }
    }

    /// Sats this cash out takes: the invoice plus the mint's fee. `message` is set when it cannot be priced.
    func cashOutTaken(_ raw: String) async -> (taken: Int?, message: String?) {
        switch await planMelt(raw) {
        case .ready(let plan):
            return (plan.taken, nil)
        case .refused(let message):
            return (nil, message)
        }
    }

    /// Pays a Lightning invoice from notes already on this phone. The mint is the one named on those notes.
    func payLightning(_ raw: String) async -> String? {
        let plan: MeltPlan
        switch await planMelt(raw) {
        case .ready(let priced):
            plan = priced
        case .refused(let message):
            return message
        }
        do {
            let change = try await CashuMint.melt(quote: plan.quote, inputs: plan.proofs)
            try wallet.finishMelt(mintURL: plan.mintURL, unit: "sat", spent: plan.proofs, change: change)
            WalletSeal.save(wallet)
            return nil
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? "The mint did not answer."
        }
    }

    private struct MeltPlan {
        var mintURL: String
        var quote: MeltQuote
        var proofs: [CashuProof]
        var taken: Int
    }

    private enum MeltPlanResult {
        case ready(MeltPlan)
        case refused(String)
    }

    private func planMelt(_ raw: String) async -> MeltPlanResult {
        guard online else { return .refused("This phone needs internet so the mint can price that invoice.") }
        guard CashuMint.bolt11(raw) != nil else { return .refused("Paste a Lightning invoice.") }
        guard wallet.spendable() > 0 else {
            if wallet.pendingBatches().isEmpty {
                return .refused("This phone holds 0 sats.")
            }
            return .refused("Those sats are still on the way until the mint swaps them. Keep internet on.")
        }
        guard let mint = wallet.largestMint() else { return .refused("This phone holds 0 sats.") }
        do {
            let quote = try await CashuMint.meltQuote(mintURL: mint.mintURL, request: raw)
            let fees = await CashuMint.inputFees(mintURL: mint.mintURL, unit: "sat")
            var target = quote.amount + quote.feeReserve
            var chosen: PocketWallet.Cover?
            var taken = target
            for _ in 0..<6 {
                guard let cover = wallet.cover(amount: target, unit: "sat", mintURL: mint.mintURL) else {
                    return .refused("This phone holds \(mint.amount) sats at that mint. The invoice needs \(target).")
                }
                let fee = CashuMint.proofFee(cover.proofs, fees: fees)
                let need = quote.amount + quote.feeReserve + fee
                if cover.proofs.reduce(0, { $0 + $1.amount }) >= need {
                    chosen = cover
                    taken = need
                    break
                }
                target = need
            }
            guard let chosen else {
                return .refused("This phone holds \(mint.amount) sats at that mint. The invoice needs \(target).")
            }
            return .ready(MeltPlan(mintURL: chosen.mintURL, quote: quote, proofs: chosen.proofs, taken: taken))
        } catch {
            return .refused((error as? LocalizedError)?.errorDescription ?? "The mint did not answer.")
        }
    }

    /// Sends notes as one chat message. If they do not add up, asks that note's mint for change first.
    func sendCashu(amount: Int, memo: String, to peerHex: String) async -> String? {
        guard Hex.decode(peerHex) != nil, !isSiteNode(peerHex) else { return nil }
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
            sendDirect(part, to: peerID, messageID: partID)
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

    func isThisPhone(_ peerHex: String) -> Bool {
        peerHex == selfPeerHex
    }

    /// Stops sealing new group notes for this person. Notes already in the chat stay.
    func stopSending(to memberID: String, in groupID: String) {
        guard memberID != selfPeerHex else { return }
        store.stopSending(groupID: groupID, memberID: memberID)
    }

    @discardableResult
    func createGroup(title: String, people: [NearbyPeer]) -> String? {
        let trimmed = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        let others = people.filter { !$0.id.isEmpty && !$0.isRelay && !store.isBlocked($0.id) }.prefix(7)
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
        guard !isSiteNode(peerHex) else { return }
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
            sendDirect(part, to: peerID, messageID: id)
        }
    }

    func fingerprintQR(for fingerprint: String) -> String {
        KeyLink.url(for: fingerprint)
    }

    /// The other phone scanned a compare-keys code and opened it here.
    func openKeyLink(_ url: URL) {
        guard let fingerprint = KeyLink.fingerprint(in: url) else {
            keyCheck = "That code has no key in it."
            return
        }
        if let own = mesh?.engine.identity.fingerprint,
           own.caseInsensitiveCompare(fingerprint) == .orderedSame {
            keyCheck = "This matches the key on this phone."
            return
        }
        if let peer = nearby.first(where: { $0.fingerprint.caseInsensitiveCompare(fingerprint) == .orderedSame }) {
            keyCheck = "This matches \(peer.nickname) on this phone."
            return
        }
        if let thread = store.threads.first(where: { $0.fingerprint.caseInsensitiveCompare(fingerprint) == .orderedSame }) {
            keyCheck = "This matches \(thread.title) on this phone."
            return
        }
        keyCheck = "This does not match the key on this phone."
    }

    private func handle(_ event: MeshEvent) {
        switch event {
        case .peers(let peers):
            nearby = peers
            for peer in peers where peer.isRelay {
                store.deleteThread(peer.id)
            }
            for peer in peers where !peer.isRelay && !store.isBlocked(peer.id) {
                if let key = peer.nostrPublicKey {
                    store.rememberNostrKey(key, for: peer.id)
                }
                if let index = store.threads.firstIndex(where: { $0.id == peer.id }) {
                    store.openThread(peerHex: peer.id, title: peer.nickname, fingerprint: peer.fingerprint)
                    _ = index
                }
            }
            flushNostrWaiting()
        case .incoming(let chat):
            let peerHex = chat.from.peerHex
            guard !store.isBlocked(peerHex), !isSiteNode(peerHex) else { return }
            let title = nearby.first(where: { $0.peerID == chat.from })?.nickname ?? shortName(peerHex)
            switch chat.content {
            case .text(let text):
                receiveText(id: chat.messageID, text: text, peerHex: peerHex, sentAt: chat.sentAt)
                return
            case .payment:
                return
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
                fileGroup(
                    messageID: chat.messageID,
                    groupID: id,
                    title: groupTitle,
                    senderName: sender,
                    text: text,
                    members: members,
                    fromPeer: peerHex,
                    sentAt: chat.sentAt
                )
                return
            }
        case .delivery(let id, let status):
            noteDelivery(id: id, status: status)
        case .paymentAccepted:
            break
        case .radio(let on):
            radioOn = on
            if !on { flushNostrWaiting() }
        case .site(let link):
            siteLink = link
        }
    }

    var siteLine: String {
        guard siteLink.radioOn || radioOn else { return "Bluetooth is off" }
        guard let name = siteLink.nodeName else { return "No site node connected" }
        let handshake: String
        switch siteLink.handshake {
        case .none: handshake = "seen"
        case .started: handshake = "handshake started"
        case .ready: handshake = "handshake ready"
        }
        let links = siteLink.linkCount == 1 ? "1 link" : "\(siteLink.linkCount) links"
        return "\(name) · \(handshake) · \(links)"
    }

    /// Bluetooth first. A note that stays a clock goes out on the relay now. One already handed to Bluetooth waits until that phone goes quiet.
    private func sendDirect(_ text: String, to peerID: Data, messageID: String) {
        let status = mesh?.sendText(text, to: peerID, messageID: messageID) ?? DeliveryStatus.waiting
        publishNostr(
            .text(id: messageID, body: text, peer: selfPeerHex),
            tracking: messageID,
            peerHex: peerID.peerHex,
            onlyWhenAway: status == .sent
        )
    }

    private func reachableOnMesh(_ peerHex: String) -> Bool {
        guard radioOn, let peer = nearby.first(where: { $0.id == peerHex }) else { return false }
        return Date().timeIntervalSince(peer.lastSeen) < 20
    }

    private func flushNostrWaiting() {
        guard online else { return }
        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        for pending in store.undeliveredOutgoing where pending.message.sentAt > cutoff {
            guard Hex.decode(pending.peerHex) != nil, !reachableOnMesh(pending.peerHex) else { continue }
            let meshTookIt = pending.message.status != DeliveryStatus.waiting.rawValue
            if let parts = CashuParts.wire(pending.message.text, limit: PrivateMessageLimit.bytes), parts.count > 1 {
                for (index, part) in parts.enumerated() {
                    let partID = "\(pending.message.id).\(index)"
                    copyOwner[partID] = pending.message.id
                    publishNostr(
                        .text(id: partID, body: part, peer: selfPeerHex),
                        tracking: partID,
                        peerHex: pending.peerHex,
                        onlyWhenAway: meshTookIt
                    )
                }
            } else {
                publishNostr(
                    .text(id: pending.message.id, body: pending.message.text, peer: selfPeerHex),
                    tracking: pending.message.id,
                    peerHex: pending.peerHex,
                    onlyWhenAway: meshTookIt
                )
            }
        }
        for pending in store.undeliveredGroups where pending.message.sentAt > cutoff {
            relayGroup(
                pending.message.text,
                visibleID: pending.message.id,
                thread: pending.thread,
                meshTookIt: pending.message.status != DeliveryStatus.waiting.rawValue
            )
        }
    }

    private func publishNostr(_ letter: NostrLetter, tracking: String, peerHex: String, onlyWhenAway: Bool) {
        guard online, !nostrQueued.contains(tracking) else { return }
        if onlyWhenAway, reachableOnMesh(peerHex) { return }
        guard let recipientHex = store.nostrKey(for: peerHex),
              let recipient = Hex.decode(recipientHex),
              let sender = nostrIdentity else { return }
        nostrQueued.insert(tracking)
        let ticket = NostrSendTicket()
        ticket.begin()
        nostrTickets[tracking] = ticket
        Task.detached { [weak self] in
            let event = NostrDM.wrap(letter: letter, recipientPublicKey: recipient, sender: sender)
            await self?.finishNostrPublish(event, tracking: tracking)
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            self?.giveUpNostrAttempt(tracking)
        }
    }

    private func finishNostrPublish(_ event: NostrEvent?, tracking: String) {
        guard let event else {
            nostrQueued.remove(tracking)
            finishNostrAttempt(tracking)
            return
        }
        nostrEvents[event.id] = tracking
        nostr?.publish(event)
    }

    /// A relay that never answers should not leave the note stuck on a clock.
    private func giveUpNostrAttempt(_ tracking: String) {
        guard nostrTickets[tracking] != nil else { return }
        guard messageStatus(tracking) == .waiting else {
            finishNostrAttempt(tracking)
            return
        }
        nostrQueued.remove(tracking)
        finishNostrAttempt(tracking)
        flushNostrWaiting()
    }

    private func finishNostrAttempt(_ tracking: String) {
        nostrTickets.removeValue(forKey: tracking)?.end()
    }

    private func messageStatus(_ id: String) -> DeliveryStatus? {
        for thread in store.threads {
            if let message = thread.messages.first(where: { $0.id == id }) {
                return DeliveryStatus(rawValue: message.status)
            }
        }
        return nil
    }

    private func receiveNostr(_ event: NostrEvent) async {
        guard let identity = nostrIdentity else { return }
        let opened = await Task.detached {
            NostrDM.open(event, recipient: identity)
        }.value
        guard let opened,
              let letter = NostrLetter.decode(opened.content) else { return }
        let senderHex = Hex.encode(opened.senderPublicKey)
        switch letter {
        case .text(let id, let body, let claimedPeer):
            let peerHex = store.peerHex(forNostrKey: senderHex) ?? claimedPeer
            guard peerHex.count == 16, !store.isBlocked(peerHex) else { return }
            store.rememberNostrKey(senderHex, for: peerHex)
            receiveText(id: id, text: body, peerHex: peerHex, sentAt: opened.sentAt)
            publishNostr(.delivered(id: id), tracking: "ack-\(id)", peerHex: peerHex, onlyWhenAway: false)
        case .group(let id, let group, let title, let sender, let body, let memberIDs, let memberNames):
            guard let fromPeer = store.peerHex(forNostrKey: senderHex),
                  !store.isBlocked(fromPeer),
                  memberIDs.contains(fromPeer),
                  memberIDs.contains(selfPeerHex) else { return }
            let members = zip(memberIDs, memberNames).map { memberID, name in
                GroupMember(id: memberID, name: name.isEmpty ? shortName(memberID) : name)
            }
            fileGroup(
                messageID: id,
                groupID: group,
                title: title,
                senderName: sender,
                text: body,
                members: members,
                fromPeer: fromPeer,
                sentAt: opened.sentAt
            )
            publishNostr(.delivered(id: id), tracking: "ack-\(id)", peerHex: fromPeer, onlyWhenAway: false)
        case .delivered(let id):
            noteDelivery(id: id, status: .delivered)
        }
    }

    /// Files one sealed group copy. A second arrival of the same copy does not post again.
    private func fileGroup(
        messageID: String,
        groupID: String,
        title: String,
        senderName: String,
        text: String,
        members: [GroupMember],
        fromPeer: String,
        sentAt: Date
    ) {
        guard members.count >= 2, !title.isEmpty else { return }
        if store.thread(for: groupID)?.messages.contains(where: { $0.id == messageID }) == true { return }
        let body: String
        if CashuParts.parse(text) != nil {
            guard let token = cashuParts.add(text) else { return }
            body = token
        } else {
            body = text
        }
        store.openGroup(id: groupID, title: title, members: members)
        let message = StoredMessage(
            id: messageID,
            text: body,
            kind: "group",
            asset: nil,
            outgoing: false,
            status: DeliveryStatus.delivered.rawValue,
            sentAt: sentAt,
            sender: senderName.isEmpty ? shortName(fromPeer) : senderName
        )
        let groupOnScreen = visibleChat == groupID && UIApplication.shared.applicationState == .active
        store.appendIncoming(peerHex: groupID, title: title, message: message, markUnread: !groupOnScreen)
        notify(title: title, body: "\(message.sender ?? senderName): \(message.text)", id: message.id, peerHex: groupID)
    }

    private func receiveText(id: String, text: String, peerHex: String, sentAt: Date) {
        guard !store.isBlocked(peerHex), !isSiteNode(peerHex) else { return }
        if store.thread(for: peerHex)?.messages.contains(where: { $0.id == id }) == true { return }
        let title = nearby.first(where: { $0.id == peerHex })?.nickname
            ?? store.thread(for: peerHex)?.title
            ?? shortName(peerHex)
        let message: StoredMessage
        if CashuParts.parse(text) != nil {
            guard let token = cashuParts.add(text) else { return }
            message = StoredMessage(
                id: id,
                text: token,
                kind: "text",
                asset: nil,
                outgoing: false,
                status: DeliveryStatus.delivered.rawValue,
                sentAt: sentAt
            )
        } else {
            message = StoredMessage(
                id: id,
                text: text,
                kind: "text",
                asset: nil,
                outgoing: false,
                status: DeliveryStatus.delivered.rawValue,
                sentAt: sentAt
            )
        }
        let onScreen = visibleChat == peerHex && UIApplication.shared.applicationState == .active
        store.appendIncoming(peerHex: peerHex, title: title, message: message, markUnread: !onScreen)
        let preview = PaymentLinks.listTitle(for: message.text) ?? message.text
        notify(title: title, body: preview, id: message.id, peerHex: peerHex)
    }

    private func noteDelivery(id: String, status: DeliveryStatus) {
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
            let status = mesh?.sendGroupNote(
                messageID: copy,
                groupID: thread.id,
                title: thread.title,
                senderName: store.nickname,
                text: text,
                memberIDs: ids,
                memberNames: names,
                to: peerID
            ) ?? .waiting
            publishGroupCopy(text, copy: copy, thread: thread, to: member.id, onlyWhenAway: status == .sent)
        }
    }

    /// Retries each member who is not on Bluetooth. A member still nearby is left to the mesh.
    private func relayGroup(_ text: String, visibleID: String, thread: StoredThread, meshTookIt: Bool) {
        let pieces: [(Int, String)]
        if let parts = CashuParts.wire(text, limit: PrivateMessageLimit.bytes), parts.count > 1 {
            pieces = Array(parts.enumerated())
        } else {
            pieces = [(0, text)]
        }
        let ids = thread.members.compactMap { Hex.decode($0.id) }
        guard ids.count == thread.members.count else { return }
        for member in thread.members where member.id != selfPeerHex && !store.isBlocked(member.id) {
            if !meshTookIt && reachableOnMesh(member.id) { continue }
            for (index, body) in pieces {
                let copy = "\(visibleID)|\(member.id)|\(index)"
                copyOwner[copy] = visibleID
                if copyState[copy] == nil { copyState[copy] = .waiting }
                publishGroupCopy(body, copy: copy, thread: thread, to: member.id, onlyWhenAway: meshTookIt)
            }
        }
    }

    private func publishGroupCopy(_ text: String, copy: String, thread: StoredThread, to peerHex: String, onlyWhenAway: Bool) {
        publishNostr(
            .group(
                id: copy,
                group: thread.id,
                title: thread.title,
                sender: store.nickname,
                body: text,
                memberIDs: thread.members.map(\.id),
                memberNames: thread.members.map(\.name)
            ),
            tracking: copy,
            peerHex: peerHex,
            onlyWhenAway: onlyWhenAway
        )
    }

    /// Finishes an invoice this phone already asked a mint for. It does not ask for a new one.
    private func settleOpenQuote() {
        guard online, let quote = mintQuote ?? MintQuoteStore.load() else { return }
        Task { [weak self] in
            await self?.settle(quote)
        }
    }

    private func settle(_ quote: MintQuote) async {
        guard !mintInFlight else { return }
        mintInFlight = true
        defer { mintInFlight = false }
        do {
            let state = try await CashuMint.quoteState(mintURL: quote.mintURL, quoteID: quote.quoteID)
            guard mintQuote?.quoteID == quote.quoteID || MintQuoteStore.load()?.quoteID == quote.quoteID else { return }
            switch state {
            case .paid, .issued:
                let proofs = try await CashuMint.redeem(quote)
                guard mintQuote?.quoteID == quote.quoteID || MintQuoteStore.load()?.quoteID == quote.quoteID else { return }
                try wallet.keepMinted(mintURL: quote.mintURL, unit: quote.unit, proofs: proofs)
                WalletSeal.save(wallet)
                mintQuote = nil
                MintQuoteStore.clear()
                mintStatus = "Added \(quote.amount) sats."
            case .unpaid:
                if let expiry = quote.expiry, expiry < Int(Date().timeIntervalSince1970) {
                    mintQuote = nil
                    MintQuoteStore.clear()
                    mintStatus = "That invoice expired. Get a new one. Do not pay this one again."
                } else {
                    mintStatus = "The mint has not seen that payment yet."
                }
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

    static func erase() {
        try? FileManager.default.removeItem(at: fileURL)
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ] as CFDictionary)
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

/// Keeps the process alive long enough to seal a note and hand it to a relay after the screen locks.
private final class NostrSendTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var id: UIBackgroundTaskIdentifier = .invalid

    func begin() {
        var task: UIBackgroundTaskIdentifier = .invalid
        task = UIApplication.shared.beginBackgroundTask(withName: "meshing.nostr") { [weak self] in
            self?.end()
        }
        lock.lock()
        id = task
        lock.unlock()
    }

    func end() {
        lock.lock()
        let task = id
        id = .invalid
        lock.unlock()
        if task != .invalid {
            UIApplication.shared.endBackgroundTask(task)
        }
    }
}
