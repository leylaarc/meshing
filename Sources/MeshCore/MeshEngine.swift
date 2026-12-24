import CryptoKit
import Foundation
import Security

public struct DeviceIdentity {
    public var nickname: String
    public let peerID: Data
    public let noisePublicKey: Data
    public let signingPublicKey: Data
    let noisePrivate: Curve25519.KeyAgreement.PrivateKey
    let signingPrivate: Curve25519.Signing.PrivateKey

    public static func generate(nickname: String) -> DeviceIdentity {
        let noise = Curve25519.KeyAgreement.PrivateKey()
        let signing = Curve25519.Signing.PrivateKey()
        return DeviceIdentity(
            nickname: nickname,
            noisePrivate: noise,
            signingPrivate: signing
        )
    }

    public var fingerprint: String { noisePublicKey.peerHex }

    init(
        nickname: String,
        noisePrivate: Curve25519.KeyAgreement.PrivateKey,
        signingPrivate: Curve25519.Signing.PrivateKey
    ) {
        self.nickname = nickname
        self.noisePrivate = noisePrivate
        self.signingPrivate = signingPrivate
        let noisePublic = noisePrivate.publicKey.rawRepresentation
        self.noisePublicKey = noisePublic
        self.signingPublicKey = signingPrivate.publicKey.rawRepresentation
        self.peerID = noisePublic.sha256Prefix(8)
    }
}

public enum DeliveryStatus: String, Codable, Equatable {
    case waiting
    case sent
    case delivered
}

public struct GroupPerson: Equatable {
    public var id: String
    public var name: String
}

public enum MeshContent: Equatable {
    case text(String)
    case payment(asset: String, note: String, signedPayload: Data)
    case group(id: String, title: String, sender: String, text: String, members: [GroupPerson])
}

public struct NearbyPeer: Equatable, Identifiable {
    public var id: String { peerID.peerHex }
    public let peerID: Data
    public var nickname: String
    public var fingerprint: String
    public var lastSeen: Date
    /// Hex x-only key, learned from an announcement after the two phones have met.
    public var nostrPublicKey: String? = nil
    /// Announce TLV `0xB1`. A Bitle site node sets this.
    public var isRelay: Bool = false
    public var signingPublicKey: Data = Data()
}

public struct IncomingChat: Equatable {
    public let messageID: String
    public let from: Data
    public let content: MeshContent
    public let sentAt: Date
}

public enum NodeHandshakeState: Equatable {
    case none
    case started
    case ready
}

/// What the chat screen shows while a site node is in the test.
public struct SiteLink: Equatable {
    public var radioOn: Bool
    public var linkCount: Int
    public var nodeName: String?
    public var handshake: NodeHandshakeState
    public var handoff: String?

    public static let empty = SiteLink(radioOn: false, linkCount: 0, nodeName: nil, handshake: .none, handoff: nil)
}

public enum MeshEvent: Equatable {
    case peers([NearbyPeer])
    case incoming(IncomingChat)
    case delivery(id: String, status: DeliveryStatus)
    /// The other phone's wallet accepted the payment with this id.
    case paymentAccepted(id: String)
    case radio(Bool)
    case site(SiteLink)
}

public extension DeviceIdentity {
    static let nicknameDefaultsKey = "meshing.nickname"
}

/// One phone on the mesh. Call it from a single queue.
///
/// `transmit` sends one radio frame to every neighbor except `except`, which is the
/// link the frame arrived on. That is the split horizon that keeps a relay from
/// echoing a packet straight back.
public final class MeshEngine {
    public private(set) var identity: DeviceIdentity
    public var maxFrameBytes: Int
    public var neighborCount = 0
    public var onEvent: ((MeshEvent) -> Void)?
    public var transmit: ((_ frame: Data, _ except: String?) -> Void)?
    /// Included in announcements so someone we have met can reach us over Nostr later.
    public var nostrPublicKey: Data?
    /// Test hook. A phone leaves this off. A stand-in node sets it so the other phone deposits mail.
    var announcesAsRelay = false

    private var sessions: [String: NoiseSessionBox] = [:]
    private var peers: [String: NearbyPeer] = [:]
    private var outbox: [String: Pending] = [:]
    private var incomingIDs = Set<String>()
    private var seen = SeenCache()
    private var fragments = FragmentAssembler()
    private var handshakeRole: [String: NoiseRole] = [:]
    private var handshakeAttempt: [String: Date] = [:]
    private var radioOn = false
    private var linkCount = 0
    private var handoffNote: String?
    private var publishedSite: SiteLink?
    private var courierQueue: [CourierItem] = []

    private struct CourierItem {
        var messageID: String
        var recipientPeerID: Data
        var recipientNoiseKey: Data
        var content: String
    }

    private struct Pending {
        var peerID: Data
        var messageID: String
        var typedPayload: Data
        var lastAttempt: Date?
    }

    public init(identity: DeviceIdentity, maxFrameBytes: Int = 180) {
        self.identity = identity
        self.maxFrameBytes = max(64, maxFrameBytes)
    }

    public func nearbyPeers() -> [NearbyPeer] {
        peers.values.sorted { $0.nickname.localizedCaseInsensitiveCompare($1.nickname) == .orderedAscending }
    }

    public func rename(_ nickname: String) {
        identity.nickname = nickname
        announce()
    }

    public func announce() {
        guard let payload = Announcement(
            nickname: identity.nickname,
            noisePublicKey: identity.noisePublicKey,
            signingPublicKey: identity.signingPublicKey,
            nostrPublicKey: nostrPublicKey,
            isRelay: announcesAsRelay
        ).encode() else { return }
        let packet = MeshPacket(
            type: WireType.announce,
            senderID: identity.peerID,
            recipientID: nil,
            timestamp: Self.nowMillis(),
            payload: payload,
            signature: nil,
            ttl: RelayPolicy.defaultTTL
        )
        guard let signed = PacketSigner.sign(packet, with: identity.signingPrivate) else { return }
        send(signed, except: nil)
    }

    @discardableResult
    public func sendText(_ text: String, to peerID: Data, messageID: String) -> DeliveryStatus {
        guard let body = PrivateText(messageID: messageID, content: text).encode() else {
            return .waiting
        }
        let status = enqueue(TypedPayload.wrap(.privateMessage, body), to: peerID, messageID: messageID)
        let deposited = depositCourier(messageID: messageID, content: text, to: peerID)
        if deposited {
            noteHandoff("Handed to the radio")
            if status == .waiting {
                onEvent?(.delivery(id: messageID, status: .sent))
            }
            return .sent
        }
        if status == .sent {
            noteHandoff("Handed to the radio")
        } else if neighborCount == 0 {
            noteHandoff("Waiting for a node")
        } else {
            noteHandoff("Waiting for a handshake")
        }
        return status
    }

    /// Bluetooth calls this whenever the radio or the connection count changes.
    func noteLink(radioOn: Bool, linkCount: Int) {
        self.radioOn = radioOn
        self.linkCount = linkCount
        publishSite()
    }

    func currentSiteLink() -> SiteLink {
        makeSiteLink()
    }

    /// One member's encrypted copy of a group note. `messageID` is this copy's id, so a delivery ack maps back to it.
    @discardableResult
    public func sendGroupNote(
        messageID: String,
        groupID: String,
        title: String,
        senderName: String,
        text: String,
        memberIDs: [Data],
        memberNames: [String],
        to peerID: Data
    ) -> DeliveryStatus {
        guard let body = GroupNote(
            messageID: messageID,
            groupID: groupID,
            title: title,
            senderName: senderName,
            content: text,
            memberIDs: memberIDs,
            memberNames: memberNames
        ).encode() else { return .waiting }
        return enqueue(TypedPayload.wrap(.groupNote, body), to: peerID, messageID: messageID)
    }

    /// Queues a signed payment inside the encrypted packet. The receiving phone drops it.
    @discardableResult
    public func sendPayment(
        asset: String,
        note: String,
        signedPayload: Data,
        to peerID: Data,
        messageID: String
    ) -> DeliveryStatus {
        guard let body = PaymentEnvelope(
            messageID: messageID,
            asset: asset,
            note: note,
            signedPayload: signedPayload
        ).encode() else {
            return .waiting
        }
        return enqueue(TypedPayload.wrap(.payment, body), to: peerID, messageID: messageID)
    }

    /// Tells the sender that a wallet accepted the payment. The body is only the message id.
    @discardableResult
    public func sendPaymentReceipt(for messageID: String, to peerID: Data) -> DeliveryStatus {
        let body = Data(messageID.utf8)
        guard !messageID.isEmpty, body.count <= 255 else { return .waiting }
        return enqueue(
            TypedPayload.wrap(.paymentReceipt, body),
            to: peerID,
            messageID: "receipt:" + messageID
        )
    }

    public func handleIncoming(_ data: Data, from link: String?) {
        guard let packet = BinaryProtocol.decode(data) else { return }
        let digest = Data(SHA256.hash(data: packet.payload)).prefix(8)
        let seenKey = "\(packet.senderID.peerHex)|\(packet.timestamp)|\(packet.type)|\(Hex.encode(digest))"
        guard seen.insert(seenKey) else { return }
        if packet.senderID == identity.peerID { return }

        if packet.type == WireType.fragment {
            let directed = packet.recipientID != nil
            let forMe = packet.recipientID == identity.peerID
            if !forMe {
                relay(packet, from: link, fragment: true, directedFragment: directed)
            }
            if forMe || packet.recipientID == nil, let complete = fragments.add(packet) {
                handleIncoming(complete, from: link)
            }
            return
        }

        let forMe = packet.recipientID == nil || packet.recipientID == identity.peerID
        if packet.type == WireType.announce {
            acceptAnnounce(packet)
        }
        if forMe {
            switch packet.type {
            case WireType.noiseHandshake:
                acceptHandshake(packet)
            case WireType.noiseEncrypted:
                acceptEncrypted(packet)
            case WireType.courier:
                acceptCourier(packet)
            default:
                break
            }
        }
        if !forMe || packet.recipientID == nil {
            relay(
                packet,
                from: link,
                fragment: false,
                directedFragment: false,
                handshake: packet.type == WireType.noiseHandshake,
                directedEncrypted: packet.type == WireType.noiseEncrypted && packet.recipientID != nil,
                announce: packet.type == WireType.announce,
                requestSync: packet.type == WireType.requestSync
            )
        }
    }

    public func setNeighborCount(_ count: Int) {
        let becameReachable = neighborCount == 0 && count > 0
        neighborCount = count
        if becameReachable {
            for peer in Set(outbox.values.map(\.peerID.peerHex)) {
                flush(peerHex: peer)
            }
        }
    }

    /// Drops the Noise session as if this phone just relaunched. Tests use this;
    /// a live phone does the same when the other side starts a handshake over.
    func dropTransport(with peerID: Data) {
        forgetSession(peerID.peerHex)
    }

    /// Retries handshakes and messages that have not been acknowledged.
    /// A handshake is one attempt until this runs again; a lost radio write is not fatal.
    public func maintain(now: Date = Date()) {
        for peer in peers.values where sessions[peer.id]?.isEstablished != true {
            let key = peer.id
            if handshakeRole[key] == .responder { continue }
            if let started = handshakeAttempt[key],
               sessions[key] != nil,
               now.timeIntervalSince(started) < Self.handshakeRetryInterval {
                continue
            }
            if handshakeRole[key] == .initiator || outbox.values.contains(where: { $0.peerID.peerHex == key }) {
                startHandshake(with: peer.peerID, now: now)
            }
        }
        for peerHex in Set(outbox.values.map(\.peerID.peerHex)) {
            flush(peerHex: peerHex, now: now)
        }
        flushCourier()
    }

    private func enqueue(_ payload: Data, to peerID: Data, messageID: String) -> DeliveryStatus {
        outbox[messageID] = Pending(peerID: peerID, messageID: messageID, typedPayload: payload)
        onEvent?(.delivery(id: messageID, status: .waiting))
        flush(peerHex: peerID.peerHex)
        if outbox[messageID] == nil || outbox[messageID]?.lastAttempt != nil {
            return .sent
        }
        return .waiting
    }

    private func flush(peerHex: String, now: Date = Date()) {
        guard neighborCount > 0 else { return }
        let pending = outbox.values.filter { $0.peerID.peerHex == peerHex }
        guard !pending.isEmpty else { return }
        guard let peerID = pending.first?.peerID else { return }
        if sessions[peerHex]?.isEstablished == true {
            for item in pending {
                if let last = item.lastAttempt, now.timeIntervalSince(last) < Self.messageRetryInterval {
                    continue
                }
                guard let session = sessions[peerHex], let encrypted = try? session.encrypt(item.typedPayload) else { continue }
                var updated = item
                updated.lastAttempt = now
                outbox[item.messageID] = updated
                onEvent?(.delivery(id: item.messageID, status: .sent))
                let packet = MeshPacket(
                    type: WireType.noiseEncrypted,
                    senderID: identity.peerID,
                    recipientID: peerID,
                    timestamp: Self.nowMillis(),
                    payload: encrypted,
                    signature: nil,
                    ttl: RelayPolicy.defaultTTL
                )
                send(packet, except: nil)
            }
            return
        }
        startHandshake(with: peerID, now: now)
    }

    private func startHandshake(with peerID: Data, now: Date) {
        let key = peerID.peerHex
        if sessions[key]?.isEstablished == true || handshakeRole[key] == .responder { return }
        if let started = handshakeAttempt[key],
           sessions[key] != nil,
           now.timeIntervalSince(started) < Self.handshakeRetryInterval {
            return
        }
        let box = NoiseSessionBox(role: .initiator, localStatic: identity.noisePrivate)
        guard let first = try? box.start() else { return }
        sessions[key] = box
        handshakeRole[key] = .initiator
        handshakeAttempt[key] = now
        let packet = MeshPacket(
            type: WireType.noiseHandshake,
            senderID: identity.peerID,
            recipientID: peerID,
            timestamp: Self.nowMillis(),
            payload: first,
            signature: nil,
            ttl: RelayPolicy.defaultTTL
        )
        send(packet, except: nil)
    }

    /// Lower peer id keeps the initiator role when both phones open the handshake together.
    private func hasPriority(over peerID: Data) -> Bool {
        identity.peerID.lexicographicallyPrecedes(peerID)
    }

    private func acceptAnnounce(_ packet: MeshPacket) {
        guard let announcement = Announcement.decode(packet.payload),
              announcement.noisePublicKey.sha256Prefix(8) == packet.senderID,
              PacketSigner.verify(packet, publicKey: announcement.signingPublicKey) else { return }
        let peer = NearbyPeer(
            peerID: packet.senderID,
            nickname: announcement.nickname,
            fingerprint: announcement.noisePublicKey.peerHex,
            lastSeen: Date(),
            nostrPublicKey: announcement.nostrPublicKey.map(Hex.encode),
            isRelay: announcement.isRelay,
            signingPublicKey: announcement.signingPublicKey
        )
        peers[packet.senderID.peerHex] = peer
        onEvent?(.peers(nearbyPeers()))
        if announcement.isRelay {
            startHandshake(with: packet.senderID, now: Date())
        }
        flush(peerHex: packet.senderID.peerHex)
        flushCourier()
        publishSite()
    }

    private func acceptHandshake(_ packet: MeshPacket) {
        let key = packet.senderID.peerHex
        let hello = packet.payload.count == NoiseSessionBox.helloByteCount
        if hello, sessions[key]?.isEstablished == true {
            forgetSession(key)
        }
        if sessions[key]?.isEstablished == true { return }

        let box: NoiseSessionBox
        if hello {
            // A Bitle node yields on any fresh hello it receives. Yielding here too
            // leaves both sides waiting. Keep the handshake this phone already started.
            let relay = peers[key]?.isRelay == true
            if relay, handshakeRole[key] == .initiator, sessions[key] != nil {
                return
            }
            if !relay, hasPriority(over: packet.senderID), handshakeRole[key] == .initiator, sessions[key] != nil {
                return
            }
            box = NoiseSessionBox(role: .responder, localStatic: identity.noisePrivate)
            sessions[key] = box
            handshakeRole[key] = .responder
            handshakeAttempt[key] = nil
        } else if let existing = sessions[key] {
            box = existing
        } else {
            return
        }

        let response: Data?
        do {
            response = try box.read(packet.payload)
        } catch {
            forgetSession(key)
            return
        }
        if let response {
            let reply = MeshPacket(
                type: WireType.noiseHandshake,
                senderID: identity.peerID,
                recipientID: packet.senderID,
                timestamp: Self.nowMillis(),
                payload: response,
                signature: nil,
                ttl: RelayPolicy.defaultTTL
            )
            send(reply, except: nil)
        }
        if box.isEstablished {
            // Peer id is the hash of the announced Noise static key. A handshake that
            // proves a different key is not the person this packet claims to be.
            guard let remote = box.remoteStaticKey, remote.sha256Prefix(8) == packet.senderID else {
                forgetSession(key)
                return
            }
            handshakeRole[key] = nil
            handshakeAttempt[key] = nil
            flush(peerHex: key)
            flushCourier()
            publishSite()
        }
    }

    private func acceptEncrypted(_ packet: MeshPacket) {
        let key = packet.senderID.peerHex
        guard let box = sessions[key], box.isEstablished else {
            startHandshake(with: packet.senderID, now: Date())
            return
        }
        // A packet from an old session is dropped. A new hello is what starts over.
        guard let plain = try? box.decrypt(packet.payload),
              let (type, body) = TypedPayload.unwrap(plain) else { return }
        switch type {
        case .privateMessage:
            guard let text = PrivateText.decode(body) else { return }
            if incomingIDs.insert(text.messageID).inserted {
                onEvent?(.incoming(IncomingChat(
                    messageID: text.messageID,
                    from: packet.senderID,
                    content: .text(text.content),
                    sentAt: Date(timeIntervalSince1970: TimeInterval(packet.timestamp) / 1000)
                )))
            }
            sendDeliveryAck(for: text.messageID, to: packet.senderID)
        case .delivered:
            guard let messageID = String(data: body, encoding: .utf8) else { return }
            outbox[messageID] = nil
            onEvent?(.delivery(id: messageID, status: .delivered))
        case .payment:
            // Drop the signed bytes after decrypt. Ack so the packet stops circulating.
            // Nothing is stored, and nothing is handed to a wallet.
            guard let payment = PaymentEnvelope.decode(body) else { return }
            if incomingIDs.insert(payment.messageID).inserted {
                sendDeliveryAck(for: payment.messageID, to: packet.senderID)
            }
        case .paymentReceipt:
            guard let messageID = String(data: body, encoding: .utf8), !messageID.isEmpty else { return }
            onEvent?(.paymentAccepted(id: messageID))
            sendDeliveryAck(for: "receipt:" + messageID, to: packet.senderID)
        case .groupNote:
            guard let note = GroupNote.decode(body) else { return }
            if incomingIDs.insert(note.messageID).inserted {
                let names = note.memberNames
                let members = note.memberIDs.enumerated().map { index, id in
                    GroupPerson(id: id.peerHex, name: index < names.count ? names[index] : "")
                }
                onEvent?(.incoming(IncomingChat(
                    messageID: note.messageID,
                    from: packet.senderID,
                    content: .group(
                        id: note.groupID,
                        title: note.title,
                        sender: note.senderName,
                        text: note.content,
                        members: members
                    ),
                    sentAt: Date(timeIntervalSince1970: TimeInterval(packet.timestamp) / 1000)
                )))
            }
            sendDeliveryAck(for: note.messageID, to: packet.senderID)
        case .readReceipt:
            break
        }
    }

    private func forgetSession(_ key: String) {
        sessions[key] = nil
        handshakeRole[key] = nil
        handshakeAttempt[key] = nil
    }

    private func sendDeliveryAck(for messageID: String, to peerID: Data) {
        let payload = TypedPayload.wrap(.delivered, Data(messageID.utf8))
        guard let box = sessions[peerID.peerHex], let encrypted = try? box.encrypt(payload) else { return }
        let packet = MeshPacket(
            type: WireType.noiseEncrypted,
            senderID: identity.peerID,
            recipientID: peerID,
            timestamp: Self.nowMillis(),
            payload: encrypted,
            signature: nil,
            ttl: RelayPolicy.defaultTTL
        )
        send(packet, except: nil)
    }

    private func relay(
        _ packet: MeshPacket,
        from link: String?,
        fragment: Bool,
        directedFragment: Bool,
        handshake: Bool = false,
        directedEncrypted: Bool = false,
        announce: Bool = false,
        requestSync: Bool = false
    ) {
        let forMe = packet.recipientID == identity.peerID
        let decision = RelayPolicy.decide(
            ttl: packet.ttl,
            senderIsSelf: packet.senderID == identity.peerID,
            recipientIsSelf: forMe,
            isHandshake: handshake,
            isDirectedEncrypted: directedEncrypted,
            isFragment: fragment,
            isDirectedFragment: directedFragment,
            isAnnounce: announce,
            isRequestSync: requestSync,
            degree: neighborCount
        )
        guard decision.shouldRelay else { return }
        var forwarded = packet
        forwarded.ttl = decision.newTTL
        send(forwarded, except: link)
    }

    private func send(_ packet: MeshPacket, except: String?) {
        let digest = Data(SHA256.hash(data: packet.payload)).prefix(8)
        let seenKey = "\(packet.senderID.peerHex)|\(packet.timestamp)|\(packet.type)|\(Hex.encode(digest))"
        _ = seen.insert(seenKey)
        for frame in frames(for: packet) {
            transmit?(frame, except)
        }
    }

    private func frames(for packet: MeshPacket) -> [Data] {
        let pad = WireType.padsFrame(packet.type)
        guard let wire = BinaryProtocol.encode(packet, padding: pad) else { return [] }
        if wire.count <= maxFrameBytes { return [wire] }
        let recipientBytes = packet.recipientID == nil ? 0 : 8
        let overhead = 14 + 8 + recipientBytes + 13
        var chunk = min(469, maxFrameBytes - overhead)
        chunk = max(64, chunk)
        while chunk > 64 {
            let sample = FragmentCodec.pieces(of: wire, id: Data(repeating: 1, count: 8), chunkSize: chunk, originalType: packet.type)
            guard let first = sample.first else { return [] }
            let samplePacket = fragmentPacket(packet, piece: first)
            if let encoded = BinaryProtocol.encode(samplePacket, padding: false), encoded.count <= maxFrameBytes {
                break
            }
            chunk -= 16
        }
        var id = Data(count: 8)
        id.withUnsafeMutableBytes { raw in
            _ = SecRandomCopyBytes(kSecRandomDefault, 8, raw.baseAddress!)
        }
        return FragmentCodec.pieces(of: wire, id: id, chunkSize: chunk, originalType: packet.type).compactMap { piece in
            BinaryProtocol.encode(fragmentPacket(packet, piece: piece), padding: false)
        }
    }

    private func fragmentPacket(_ original: MeshPacket, piece: FragmentCodec.Piece) -> MeshPacket {
        MeshPacket(
            type: WireType.fragment,
            senderID: original.senderID,
            recipientID: original.recipientID,
            timestamp: original.timestamp,
            payload: FragmentCodec.encodePayload(piece),
            signature: nil,
            ttl: original.ttl
        )
    }

    /// Deposits a sealed copy with every site node we already have a session with.
    /// The live packet still goes to the person. The copy waits on the node if their phone is locked.
    private func depositCourier(messageID: String, content: String, to peerID: Data) -> Bool {
        guard peers[peerID.peerHex]?.isRelay != true,
              let fingerprint = peers[peerID.peerHex]?.fingerprint,
              let noiseKey = Hex.decode(fingerprint),
              noiseKey.count == 32 else { return false }
        courierQueue.removeAll { $0.messageID == messageID }
        courierQueue.append(CourierItem(
            messageID: messageID,
            recipientPeerID: peerID,
            recipientNoiseKey: noiseKey,
            content: content
        ))
        if courierQueue.count > 8 {
            courierQueue.removeFirst(courierQueue.count - 8)
        }
        return flushCourier()
    }

    @discardableResult
    private func flushCourier(nowMillis: UInt64 = MeshEngine.nowMillis()) -> Bool {
        let relays = peers.values.filter { $0.isRelay && sessions[$0.id]?.isEstablished == true }
        guard !relays.isEmpty, !courierQueue.isEmpty else { return false }
        var sent = false
        for item in courierQueue {
            guard let ciphertext = Courier.seal(
                messageID: item.messageID,
                content: item.content,
                from: identity,
                to: item.recipientNoiseKey
            ) else { continue }
            let envelope = Courier.Envelope(
                recipientTag: Courier.tag(for: item.recipientNoiseKey, day: Courier.epochDay(nowMillis)),
                expiryMillis: nowMillis &+ Courier.lifetimeMillis,
                ciphertext: ciphertext
            )
            guard let payload = Courier.encode(envelope) else { continue }
            for relay in relays {
                let packet = MeshPacket(
                    type: WireType.courier,
                    senderID: identity.peerID,
                    recipientID: relay.peerID,
                    timestamp: nowMillis,
                    payload: payload,
                    signature: nil,
                    ttl: RelayPolicy.defaultTTL
                )
                guard let signed = PacketSigner.sign(packet, with: identity.signingPrivate) else { continue }
                send(signed, except: nil)
                sent = true
            }
        }
        if sent {
            courierQueue.removeAll()
        }
        return sent
    }

    private func acceptCourier(_ packet: MeshPacket) {
        let now = Self.nowMillis()
        guard let envelope = Courier.decode(packet.payload),
              envelope.expiryMillis > now,
              Courier.candidateTags(for: identity.noisePublicKey, at: now).contains(envelope.recipientTag),
              let opened = Courier.open(envelope.ciphertext, with: identity) else { return }
        if let known = peers[opened.senderID.peerHex],
           !known.signingPublicKey.isEmpty,
           known.signingPublicKey != opened.signingKey {
            return
        }
        guard incomingIDs.insert(opened.messageID).inserted else { return }
        onEvent?(.incoming(IncomingChat(
            messageID: opened.messageID,
            from: opened.senderID,
            content: .text(opened.content),
            sentAt: Date(timeIntervalSince1970: TimeInterval(packet.timestamp) / 1000)
        )))
        if sessions[opened.senderID.peerHex]?.isEstablished == true {
            sendDeliveryAck(for: opened.messageID, to: opened.senderID)
        }
    }

    private func noteHandoff(_ text: String) {
        guard handoffNote != text else { return }
        handoffNote = text
        publishSite()
    }

    private func publishSite() {
        let link = makeSiteLink()
        guard link != publishedSite else { return }
        publishedSite = link
        onEvent?(.site(link))
    }

    private func makeSiteLink() -> SiteLink {
        let relay = peers.values.filter(\.isRelay).max { rank($0) < rank($1) }
        let handshake: NodeHandshakeState
        if let relay, sessions[relay.id]?.isEstablished == true {
            handshake = .ready
        } else if let relay, sessions[relay.id] != nil || handshakeRole[relay.id] != nil {
            handshake = .started
        } else {
            handshake = .none
        }
        return SiteLink(
            radioOn: radioOn,
            linkCount: linkCount,
            nodeName: relay?.nickname,
            handshake: handshake,
            handoff: handoffNote
        )
    }

    private func rank(_ peer: NearbyPeer) -> Int {
        if sessions[peer.id]?.isEstablished == true { return 2 }
        if sessions[peer.id] != nil || handshakeRole[peer.id] != nil { return 1 }
        return 0
    }

    private static func nowMillis() -> UInt64 {
        UInt64(Date().timeIntervalSince1970 * 1000)
    }

    private static let handshakeRetryInterval: TimeInterval = 3
    private static let messageRetryInterval: TimeInterval = 4
}
