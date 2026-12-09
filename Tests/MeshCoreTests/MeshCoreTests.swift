import CryptoKit
import XCTest
@testable import MeshCore

final class MeshCoreTests: XCTestCase {
    func testPacketRoundTripAndSignature() {
        let identity = DeviceIdentity.generate(nickname: "Ada")
        let announcement = Announcement(
            nickname: "Ada",
            noisePublicKey: identity.noisePublicKey,
            signingPublicKey: identity.signingPublicKey
        )
        let packet = MeshPacket(
            type: WireType.announce,
            senderID: identity.peerID,
            recipientID: nil,
            timestamp: 1_700_000_000_000,
            payload: announcement.encode()!,
            signature: nil,
            ttl: 7
        )
        let signed = PacketSigner.sign(packet, with: identity.signingPrivate)!
        let wire = BinaryProtocol.encode(signed, padding: false)!
        let decoded = BinaryProtocol.decode(wire)!
        XCTAssertEqual(decoded.senderID, identity.peerID)
        XCTAssertEqual(decoded.ttl, 7)
        XCTAssertTrue(PacketSigner.verify(decoded, publicKey: identity.signingPublicKey))
        XCTAssertEqual(Announcement.decode(decoded.payload)?.nickname, "Ada")
        XCTAssertEqual(identity.peerID, identity.noisePublicKey.sha256Prefix(8))
    }

    func testNoiseRoundTrip() throws {
        let aliceKey = Curve25519.KeyAgreement.PrivateKey()
        let bobKey = Curve25519.KeyAgreement.PrivateKey()
        let alice = NoiseSessionBox(role: .initiator, localStatic: aliceKey)
        let bob = NoiseSessionBox(role: .responder, localStatic: bobKey)
        let message1 = try alice.start()
        XCTAssertEqual(message1.count, NoiseSessionBox.helloByteCount)
        let message2 = try XCTUnwrap(bob.read(message1))
        let message3 = try XCTUnwrap(alice.read(message2))
        XCTAssertNil(try bob.read(message3))
        XCTAssertTrue(alice.isEstablished)
        XCTAssertTrue(bob.isEstablished)
        XCTAssertEqual(alice.remoteStaticKey, bobKey.publicKey.rawRepresentation)
        let cipher = try alice.encrypt(Data("hello".utf8))
        XCTAssertEqual(try bob.decrypt(cipher), Data("hello".utf8))
    }

    func testRelayedEncryptedHelloFragmentsAcrossHop() {
        let alice = node("Ada")
        let relay = node("Relay")
        let charlie = node("Chen")
        let net = LineNetwork(nodes: [alice, relay, charlie])
        alice.engine.announce()
        charlie.engine.announce()

        var received: [IncomingChat] = []
        var statuses: [(String, DeliveryStatus)] = []
        charlie.engine.onEvent = { event in
            if case .incoming(let chat) = event { received.append(chat) }
        }
        alice.engine.onEvent = { event in
            if case .delivery(let id, let status) = event { statuses.append((id, status)) }
        }

        let status = alice.engine.sendText("hello", to: charlie.engine.identity.peerID, messageID: "m1")
        XCTAssertEqual(status, .sent)
        XCTAssertEqual(received.map(\.content), [.text("hello")])
        XCTAssertTrue(statuses.contains(where: { $0.0 == "m1" && $0.1 == .delivered }))
        XCTAssertEqual(relay.forwarded, true)
        _ = net
    }

    func testOutboxWaitsUntilANeighborExists() {
        let alice = node("Ada")
        let charlie = node("Chen")
        alice.engine.neighborCount = 0
        var status: DeliveryStatus?
        alice.engine.onEvent = { event in
            if case .delivery(let id, let value) = event, id == "m2" { status = value }
        }
        XCTAssertEqual(alice.engine.sendText("later", to: charlie.engine.identity.peerID, messageID: "m2"), .waiting)
        XCTAssertEqual(status, .waiting)

        let relay = node("Relay")
        let network = LineNetwork(nodes: [alice, relay, charlie])
        alice.engine.neighborCount = 0
        alice.engine.setNeighborCount(1)
        XCTAssertEqual(status, .delivered)
        _ = network
    }

    func testDuplicateFrameIsDeliveredOnce() {
        let alice = node("Ada")
        let charlie = node("Chen")
        let network = LineNetwork(nodes: [alice, charlie])
        alice.engine.announce()
        var count = 0
        charlie.engine.onEvent = { event in
            if case .incoming = event { count += 1 }
        }
        _ = alice.engine.sendText("once", to: charlie.engine.identity.peerID, messageID: "same")
        let captured = alice.engine.transmit
        alice.engine.transmit = { frame, except in
            captured?(frame, except)
            captured?(frame, except)
        }
        _ = alice.engine.sendText("once", to: charlie.engine.identity.peerID, messageID: "same")
        XCTAssertEqual(count, 1)
        _ = network
    }

    func testPaymentLinksInChatText() {
        let cashu = "cashuA" + String(repeating: "ab", count: 8)
        XCTAssertEqual(PaymentLinks.chips(in: "hello"), [])
        XCTAssertEqual(PaymentLinks.chips(in: cashu).map(\.value), [cashu])
        XCTAssertEqual(PaymentLinks.chips(in: "pay cashu:\(cashu) thanks").map(\.value), [cashu])
        XCTAssertEqual(PaymentLinks.listTitle(for: cashu), "Cashu")
        XCTAssertNil(PaymentLinks.listTitle(for: "coffee \(cashu)"))

        let invoice = "lnbc1" + String(repeating: "q", count: 20)
        let links = PaymentLinks.chips(in: "bolt \(invoice).")
        XCTAssertEqual(links.map(\.value), ["lightning:\(invoice)"])
        XCTAssertEqual(PaymentLinks.listTitle(for: "lightning:\(invoice)"), "Lightning")
        XCTAssertEqual(PaymentLinks.chips(in: "not\(cashu)"), [])

        let repeated = PaymentLinks.chips(in: "\(cashu) \(cashu)")
        XCTAssertEqual(repeated.count, 1)

        XCTAssertEqual(PaymentLinks.chips(in: "lightning:\(invoice)").map(\.value), ["lightning:\(invoice)"])
        XCTAssertEqual(PaymentLinks.chunks("hello", limit: 255), ["hello"])
        XCTAssertEqual(PaymentLinks.chunks(String(repeating: "a", count: 300), limit: 255)?.count, 2)
        let packed = String(repeating: "a", count: 250) + " " + cashu
        let parts = PaymentLinks.chunks(packed, limit: 255)
        XCTAssertEqual(parts?.count, 2)
        XCTAssertEqual(parts?.last, cashu)
        let tooLong = "cashuB" + String(repeating: "z", count: 260)
        XCTAssertNil(PaymentLinks.chunks(tooLong, limit: 255))
    }

    func testPocketWalletSendsExactNotes() throws {
        let c = "02" + String(repeating: "ab", count: 32)
        let one = CashuProof(id: "00ad268c4d1f5826", amount: 1, secret: "one", c: c)
        let four = CashuProof(id: "00ad268c4d1f5826", amount: 4, secret: "four", c: c)
        let mint = "https://mint.example.com"
        func token(_ proofs: [CashuProof], memo: String? = nil) -> CashuToken {
            CashuToken(mintURL: mint, unit: "sat", memo: memo, proofs: proofs)
        }
        let encoded = try CashuCodec.encodeV4(token([one, four], memo: "coffee"))
        let decoded = try CashuCodec.decode(encoded)
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded[0].mintURL, mint)
        XCTAssertEqual(decoded[0].memo, "coffee")
        XCTAssertEqual(decoded[0].proofs.map(\.amount).sorted(), [1, 4])
        XCTAssertEqual(decoded[0].proofs[0].c, c)

        var wallet = PocketWallet()
        XCTAssertEqual(try wallet.claim(encoded), .saved(amount: 5, unit: "sat"))
        XCTAssertEqual(try wallet.claim("cashu:\(encoded)"), .alreadySaved)
        XCTAssertTrue(wallet.contains(encoded))
        XCTAssertEqual(wallet.spendable(), 5)
        XCTAssertThrowsError(try wallet.send(amount: 3, memo: nil, maxUTF8Bytes: 255)) { error in
            XCTAssertEqual(error as? PocketWalletError, .noExactProofs(available: 5, requested: 3))
        }

        let sent = try wallet.send(amount: 4, memo: nil, maxUTF8Bytes: 255)
        XCTAssertEqual(try CashuCodec.decode(sent)[0].amount, 4)
        XCTAssertEqual(wallet.spendable(), 1)
        XCTAssertThrowsError(try wallet.send(amount: 4, memo: nil, maxUTF8Bytes: 255)) { error in
            XCTAssertEqual(error as? PocketWalletError, .insufficient(available: 1, requested: 4))
        }

        let v3JSON = #"{"token":[{"mint":"https://mint.example.com/","proofs":[{"id":"00ad268c4d1f5826","amount":2,"secret":"two","C":"\#(c)"}]}],"unit":"sat"}"#
        let v3 = "cashuA" + Data(v3JSON.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        XCTAssertEqual(try wallet.claim(v3), .saved(amount: 2, unit: "sat"))
        XCTAssertEqual(wallet.spendable(), 3)

        let longMint = "https://mint.example.com/" + String(repeating: "a", count: 240)
        let bulky = try CashuCodec.encodeV4(CashuToken(mintURL: longMint, unit: "sat", memo: nil, proofs: [one]))
        var bulkyWallet = PocketWallet()
        _ = try bulkyWallet.claim(bulky)
        XCTAssertThrowsError(try bulkyWallet.send(amount: 1, memo: nil, maxUTF8Bytes: 255)) { error in
            guard case PocketWalletError.tokenTooLong = error as? PocketWalletError else {
                return XCTFail("expected a token that does not fit")
            }
        }
    }

    func testPaymentRidesInsideEncryptedPacket() {
        let alice = node("Ada")
        let charlie = node("Chen")
        let network = LineNetwork(nodes: [alice, charlie])
        var incoming: IncomingChat?
        charlie.engine.onEvent = { event in
            if case .incoming(let chat) = event { incoming = chat }
        }
        let signed = Data("lnbc-signed".utf8)
        let status = alice.engine.sendPayment(
            asset: "lightning",
            note: "coffee",
            signedPayload: signed,
            to: charlie.engine.identity.peerID,
            messageID: "pay-1"
        )
        XCTAssertEqual(status, .sent)
        XCTAssertEqual(incoming?.content, .payment(asset: "lightning", note: "coffee"))
        _ = network
    }

    func testLostHandshakeIsSentAgain() {
        let alice = node("Ada")
        let bob = node("Bea")
        alice.engine.neighborCount = 1
        bob.engine.neighborCount = 1
        var frames: [Data] = []
        alice.engine.transmit = { frame, _ in frames.append(frame) }
        bob.engine.transmit = { _, _ in }
        _ = alice.engine.sendText("hi", to: bob.engine.identity.peerID, messageID: "m")
        let firstAttempt = frames.count
        XCTAssertGreaterThan(firstAttempt, 0)
        frames = []
        alice.engine.maintain(now: Date().addingTimeInterval(5))
        XCTAssertGreaterThan(frames.count, 0)
    }

    func testBothPhonesCanSendAtOnce() {
        let alice = node("Ada")
        let bob = node("Bea")
        alice.engine.neighborCount = 1
        bob.engine.neighborCount = 1
        var aliceFrames: [Data] = []
        var bobFrames: [Data] = []
        alice.engine.transmit = { frame, _ in aliceFrames.append(frame) }
        bob.engine.transmit = { frame, _ in bobFrames.append(frame) }
        _ = alice.engine.sendText("from ada", to: bob.engine.identity.peerID, messageID: "a")
        _ = bob.engine.sendText("from bea", to: alice.engine.identity.peerID, messageID: "b")

        var gotAlice = 0
        var gotBob = 0
        alice.engine.onEvent = { event in
            if case .incoming(let chat) = event, case .text = chat.content { gotAlice += 1 }
        }
        bob.engine.onEvent = { event in
            if case .incoming(let chat) = event, case .text = chat.content { gotBob += 1 }
        }

        for _ in 0..<12 where gotAlice == 0 || gotBob == 0 {
            let fromAlice = aliceFrames
            let fromBob = bobFrames
            aliceFrames = []
            bobFrames = []
            for frame in fromAlice { bob.engine.handleIncoming(frame, from: "alice") }
            for frame in fromBob { alice.engine.handleIncoming(frame, from: "bob") }
        }
        XCTAssertEqual(gotAlice, 1)
        XCTAssertEqual(gotBob, 1)
    }

    func testRelayFramesDoNotContainThePrivateText() {
        let secret = "audit-plaintext-9f3c1a"
        let alice = node("Ada")
        let relay = node("Relay")
        let charlie = node("Chen")
        var carried: [Data] = []
        let nodes = [alice, relay, charlie]
        for (index, node) in nodes.enumerated() {
            node.engine.neighborCount = index == 1 ? 2 : 1
            node.engine.transmit = { frame, _ in
                if index == 1 { carried.append(frame) }
                for neighbor in [index - 1, index + 1] where neighbor >= 0 && neighbor < nodes.count {
                    nodes[neighbor].engine.handleIncoming(frame, from: "\(index)")
                }
            }
        }
        alice.engine.announce()
        charlie.engine.announce()

        var delivered = false
        var relayOpened = false
        charlie.engine.onEvent = { event in
            if case .incoming(let chat) = event, chat.content == .text(secret) { delivered = true }
        }
        relay.engine.onEvent = { event in
            if case .incoming = event { relayOpened = true }
        }

        XCTAssertEqual(
            alice.engine.sendText(secret, to: charlie.engine.identity.peerID, messageID: "audit"),
            .sent
        )
        XCTAssertTrue(delivered)
        XCTAssertFalse(relayOpened)
        XCTAssertFalse(carried.isEmpty)

        let secretBytes = Data(secret.utf8)
        XCTAssertFalse(carried.contains { $0.range(of: secretBytes) != nil })
        let types = carried.compactMap { BinaryProtocol.decode($0)?.type }
        XCTAssertTrue(types.contains(WireType.fragment) || types.contains(WireType.noiseEncrypted))
    }

    func testHandshakeKeyMustMatchTheAnnouncedPeer() throws {
        let alice = MeshEngine(identity: .generate(nickname: "Ada"), maxFrameBytes: 2048)
        let charlie = DeviceIdentity.generate(nickname: "Chen")
        let malloryKey = Curve25519.KeyAgreement.PrivateKey()
        alice.neighborCount = 1
        var frames: [Data] = []
        alice.transmit = { frame, _ in frames.append(frame) }
        _ = alice.sendText("audit-plaintext-9f3c1a", to: charlie.peerID, messageID: "m")
        let hello = try XCTUnwrap(frames.compactMap { BinaryProtocol.decode($0) }.first { $0.type == WireType.noiseHandshake })
        let mallory = NoiseSessionBox(role: .responder, localStatic: malloryKey)
        let response = try XCTUnwrap(mallory.read(hello.payload))
        let forged = MeshPacket(
            type: WireType.noiseHandshake,
            senderID: charlie.peerID,
            recipientID: alice.identity.peerID,
            timestamp: 1,
            payload: response,
            signature: nil,
            ttl: 7
        )
        frames = []
        alice.handleIncoming(BinaryProtocol.encode(forged, padding: true)!, from: "mallory")
        let opened = frames.compactMap { BinaryProtocol.decode($0) }.contains { packet in
            guard packet.type == WireType.noiseEncrypted,
                  let plain = try? mallory.decrypt(packet.payload) else { return false }
            return plain.range(of: Data("audit-plaintext-9f3c1a".utf8)) != nil
        }
        XCTAssertFalse(opened)
    }

    func testDirectedHandshakeIsRelayed() {
        let decision = RelayPolicy.decide(
            ttl: 7,
            senderIsSelf: false,
            recipientIsSelf: false,
            isHandshake: true,
            isDirectedEncrypted: false,
            isFragment: false,
            isDirectedFragment: false,
            isAnnounce: false,
            isRequestSync: false,
            degree: 2
        )
        XCTAssertTrue(decision.shouldRelay)
        XCTAssertEqual(decision.newTTL, 6)
        let sync = RelayPolicy.decide(
            ttl: 7,
            senderIsSelf: false,
            recipientIsSelf: false,
            isHandshake: false,
            isDirectedEncrypted: false,
            isFragment: false,
            isDirectedFragment: false,
            isAnnounce: false,
            isRequestSync: true,
            degree: 2
        )
        XCTAssertFalse(sync.shouldRelay)
    }

    private func node(_ name: String) -> Node {
        let engine = MeshEngine(identity: .generate(nickname: name), maxFrameBytes: 180)
        return Node(engine: engine)
    }
}

private final class Node {
    let engine: MeshEngine
    var forwarded = false
    init(engine: MeshEngine) {
        self.engine = engine
    }
}

/// Delivers each transmission to the other nodes in the line, not back to the sender.
private final class LineNetwork {
    let nodes: [Node]
    init(nodes: [Node]) {
        self.nodes = nodes
        for (index, node) in nodes.enumerated() {
            node.engine.neighborCount = index == 0 || index == nodes.count - 1 ? min(1, nodes.count - 1) : 2
            node.engine.transmit = { [weak self, weak node] frame, _ in
                guard let self, let node else { return }
                if index != 0 && index != self.nodes.count - 1 {
                    node.forwarded = true
                }
                let neighbors = [index - 1, index + 1].filter { $0 >= 0 && $0 < self.nodes.count }
                for neighbor in neighbors {
                    self.nodes[neighbor].engine.handleIncoming(frame, from: "\(index)")
                }
            }
        }
    }
}
