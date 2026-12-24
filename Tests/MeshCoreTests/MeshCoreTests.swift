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

    func testGroupNoteReachesEachMemberAndStaysHiddenOnTheRelay() {
        let alice = node("Ada")
        let relay = node("Relay")
        let bob = node("Bo")
        let net = LineNetwork(nodes: [alice, relay, bob])
        alice.engine.announce()
        bob.engine.announce()

        var received: [IncomingChat] = []
        var relayOpened = false
        bob.engine.onEvent = { event in
            if case .incoming(let chat) = event { received.append(chat) }
        }
        relay.engine.onEvent = { event in
            if case .incoming = event { relayOpened = true }
        }

        let members = [alice.engine.identity.peerID, bob.engine.identity.peerID]
        let names = ["Ada", "Bo"]
        let status = alice.engine.sendGroupNote(
            messageID: "copy-bo",
            groupID: "group-1",
            title: "The hill",
            senderName: "Ada",
            text: "Meet at the base",
            memberIDs: members,
            memberNames: names,
            to: bob.engine.identity.peerID
        )
        XCTAssertEqual(status, .sent)
        XCTAssertEqual(received.count, 1)
        guard case .group(let id, let title, let sender, let text, let people) = received[0].content else {
            return XCTFail("expected a group note")
        }
        XCTAssertEqual(id, "group-1")
        XCTAssertEqual(title, "The hill")
        XCTAssertEqual(sender, "Ada")
        XCTAssertEqual(text, "Meet at the base")
        XCTAssertEqual(people.map(\.name), names)
        XCTAssertFalse(relayOpened)
        _ = net
    }

    func testHandshakeStartsOverAfterAPhoneRelaunches() {
        let alice = node("Ada")
        let bob = node("Bo")
        let network = LineNetwork(nodes: [alice, bob])
        alice.engine.announce()
        bob.engine.announce()
        var bobGot: [String] = []
        var aliceGot: [String] = []
        bob.engine.onEvent = { event in
            if case .incoming(let chat) = event, case .text(let text) = chat.content {
                bobGot.append(text)
            }
        }
        alice.engine.onEvent = { event in
            if case .incoming(let chat) = event, case .text(let text) = chat.content {
                aliceGot.append(text)
            }
        }
        let deliver = alice.engine.transmit
        var aliceFrames: [Data] = []
        alice.engine.transmit = { frame, except in
            aliceFrames.append(frame)
            deliver?(frame, except)
        }
        _ = alice.engine.sendText("first", to: bob.engine.identity.peerID, messageID: "m1")
        XCTAssertEqual(bobGot, ["first"])
        let stale = aliceFrames
        alice.engine.dropTransport(with: bob.engine.identity.peerID)
        _ = alice.engine.sendText("second", to: bob.engine.identity.peerID, messageID: "m2")
        XCTAssertEqual(bobGot, ["first", "second"])
        for frame in stale {
            bob.engine.handleIncoming(frame, from: "stale")
        }
        _ = alice.engine.sendText("third", to: bob.engine.identity.peerID, messageID: "m3")
        XCTAssertEqual(bobGot, ["first", "second", "third"])
        bob.engine.dropTransport(with: alice.engine.identity.peerID)
        _ = bob.engine.sendText("from bob", to: alice.engine.identity.peerID, messageID: "b1")
        XCTAssertEqual(aliceGot, ["from bob"])
        _ = network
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

    func testCashuTokenSplitsAcrossPrivateMessages() throws {
        let short = "cashuBzzzzzzzzzzzz"
        XCTAssertEqual(CashuParts.wire(short, limit: 255), [short])
        let token = "cashuB" + String(repeating: "z", count: 300)
        XCTAssertGreaterThan(token.utf8.count, 255)
        let parts = CashuParts.wire(token, limit: 255)!
        XCTAssertEqual(parts.count, 2)
        XCTAssertTrue(parts.allSatisfy { $0.utf8.count <= 255 })
        XCTAssertTrue(parts.allSatisfy { $0.hasPrefix("mshc") })
        XCTAssertNil(PaymentLinks.chips(in: parts[0]).first)
        var box = CashuPartBox()
        XCTAssertNil(box.add(parts[1]))
        XCTAssertEqual(box.add(parts[0]), token)
        XCTAssertGreaterThan(CashuParts.maxTokenBytes(limit: 255), 350)

        let budget = CashuParts.maxTokenBytes(limit: 255)
        var mixed = "cashuB"
        while mixed.utf8.count + 3 <= budget { mixed += "€" }
        while mixed.utf8.count < budget { mixed += "a" }
        let mixedParts = try XCTUnwrap(CashuParts.wire(mixed, limit: 255))
        XCTAssertLessThanOrEqual(mixedParts.count, CashuParts.maxParts)
        XCTAssertTrue(mixedParts.allSatisfy { $0.utf8.count <= 255 })
        var mixedBox = CashuPartBox()
        var mixedJoined: String?
        for part in mixedParts.reversed() {
            mixedJoined = mixedBox.add(part) ?? mixedJoined
        }
        XCTAssertEqual(mixedJoined, mixed)
    }

    func testCashuPaymentCrossesTheMesh() throws {
        let mint = "https://mint.example.com"
        let signature = "02" + String(repeating: "ab", count: 32)
        func note(_ amount: Int, _ secret: String) -> CashuProof {
            CashuProof(id: "00ad268c4d1f5826", amount: amount, secret: secret, c: signature)
        }

        var sender = PocketWallet()
        try sender.keepMinted(mintURL: mint, unit: "sat", proofs: [note(8, String(repeating: "a", count: 64))])
        let short = try sender.send(amount: 8, memo: nil, maxUTF8Bytes: CashuParts.maxTokenBytes())
        XCTAssertLessThanOrEqual(short.utf8.count, PrivateText.maxUTF8Bytes)
        XCTAssertEqual(sender.spendable(), 0)

        var proofs = [note(1, String(repeating: "b", count: 64))]
        var long = ""
        for extra in 1...24 {
            proofs.append(note(1, String(repeating: "c", count: 32) + String(extra)))
            var trial = PocketWallet()
            try trial.keepMinted(mintURL: mint, unit: "sat", proofs: proofs)
            long = try trial.send(amount: proofs.count, memo: "coffee", maxUTF8Bytes: CashuParts.maxTokenBytes())
            if long.utf8.count > PrivateText.maxUTF8Bytes { break }
        }
        XCTAssertGreaterThan(long.utf8.count, PrivateText.maxUTF8Bytes)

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

        var texts: [String] = []
        var relayOpened = false
        charlie.engine.onEvent = { event in
            if case .incoming(let chat) = event, case .text(let text) = chat.content {
                texts.append(text)
            }
        }
        relay.engine.onEvent = { event in
            if case .incoming = event { relayOpened = true }
        }

        let shortParts = try XCTUnwrap(CashuParts.wire(short))
        let longParts = try XCTUnwrap(CashuParts.wire(long))
        XCTAssertEqual(shortParts, [short])
        XCTAssertGreaterThan(longParts.count, 1)
        XCTAssertTrue(longParts.allSatisfy { $0.utf8.count <= PrivateText.maxUTF8Bytes })

        for (index, part) in (shortParts + longParts).enumerated() {
            XCTAssertEqual(
                alice.engine.sendText(part, to: charlie.engine.identity.peerID, messageID: "pay-\(index)"),
                .sent
            )
        }
        XCTAssertEqual(texts, shortParts + longParts)
        XCTAssertFalse(relayOpened)
        XCTAssertFalse(carried.contains { $0.range(of: Data("cashu".utf8)) != nil })

        var box = CashuPartBox()
        var arrived: [String] = []
        for part in texts.reversed() {
            if CashuParts.parse(part) != nil {
                if let token = box.add(part) { arrived.append(token) }
            } else {
                arrived.append(part)
            }
        }
        XCTAssertEqual(Set(arrived), Set([short, long]))
        XCTAssertEqual(PaymentLinks.chips(in: short).map(\.value), [short])
        XCTAssertEqual(PaymentLinks.chips(in: long).map(\.value), [long])

        var receiver = PocketWallet()
        XCTAssertEqual(try receiver.claim(short), .saved(amount: 8, unit: "sat"))
        XCTAssertEqual(try receiver.claim(long), .saved(amount: proofs.count, unit: "sat"))
        XCTAssertEqual(receiver.hold(short), .pending)
        XCTAssertEqual(receiver.hold(long), .pending)
        XCTAssertEqual(receiver.pendingBatches().first?.proofs.count, 1 + proofs.count)
    }

    func testSecp256k1CashuBlindingRoundTrip() {
        let two = Secp256k1.Field(n: Secp256k1.Scalar(limbs: (2, 0, 0, 0)))
        XCTAssertEqual((two + two).n.limbs.0, 4)
        XCTAssertEqual((two * two).n.limbs.0, 4)
        let almost = Secp256k1.Field.prime - Secp256k1.Field.one
        XCTAssertTrue((almost + Secp256k1.Field.one).n.isZero)
        XCTAssertEqual(Hex.encode((almost * two).n.data), "fffffffffffffffffffffffffffffffffffffffffffffffffffffffefffffc2d")
        XCTAssertEqual(Hex.encode((almost * almost).n.data), "0000000000000000000000000000000000000000000000000000000000000001")
        var power = Secp256k1.Field.one
        for _ in 0..<10 { power = power * two }
        XCTAssertEqual(power.n.limbs.0, 1024)
        XCTAssertEqual((two * two.inverse()).n.limbs.0, 1)
        XCTAssertEqual(
            Hex.encode(Secp256k1.Point.generator.compressed),
            "0279be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798"
        )
        let doubled = (Secp256k1.Point.generator * Secp256k1.Scalar(limbs: (2, 0, 0, 0))).compressed
        XCTAssertEqual(Hex.encode(doubled), "02c6047f9441ed7d6d3045406e95c07cd85c778e4b8cef3ca7abac09b95c709ee5")
        let order = Secp256k1.Point.generator * Secp256k1.Scalar.order
        XCTAssertTrue(order.infinity)
        let secret = "407915bc212be61a77e3e6d2aeb4c727980bda51cd06a6afc29e2861768a7837"
        guard let y = Secp256k1.hashToCurve(secret) else {
            return XCTFail("hash to curve")
        }
        let r = Secp256k1.Scalar(limbs: (7, 0, 0, 0))
        let blinded = y + (Secp256k1.Point.generator * r)
        let key = Secp256k1.Point.generator
        let signed = blinded
        let unblinded = signed - (key * r)
        XCTAssertEqual(unblinded.compressed, y.compressed)
    }

    func testCashuSwapSplitsAndParsesTheMintKeyset() throws {
        XCTAssertEqual(CashuBlind.split(13, denominations: [1, 2, 4, 8]), [8, 4, 1])
        let json: [String: Any] = [
            "keysets": [[
                "id": "00ad268c4d1f5826",
                "unit": "sat",
                "keys": ["1": "02" + String(repeating: "11", count: 32)]
            ]]
        ]
        let keyset = try XCTUnwrap(CashuMint.parseKeysets(json, unit: "sat"))
        XCTAssertEqual(keyset.id, "00ad268c4d1f5826")
        XCTAssertEqual(keyset.amounts[1]?.count, 66)
        var wallet = PocketWallet()
        let proof = CashuProof(id: "00ad268c4d1f5826", amount: 1, secret: "one", c: "02" + String(repeating: "ab", count: 32))
        let token = try CashuCodec.encodeV4(CashuToken(mintURL: "https://mint.example.com", unit: "sat", memo: nil, proofs: [proof]))
        _ = try wallet.claim(token)
        XCTAssertEqual(wallet.pendingBatches().count, 1)
        XCTAssertEqual(wallet.hold(token), .pending)
    }

    func testCashuMintSwapUnblindsTheMintSignature() async throws {
        final class MintStub: URLProtocol {
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                let path = request.url?.path ?? ""
                let data: Data
                if path.hasSuffix("v1/keys") {
                    let key = "0279be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798"
                    let json = #"{"keysets":[{"id":"00","unit":"sat","keys":{"1":"\#(key)"}}]}"#
                    data = Data(json.utf8)
                } else {
                    let posted = Self.payload(request)
                    let object = (try? JSONSerialization.jsonObject(with: posted)) as? [String: Any]
                    let outputs = object?["outputs"] as? [[String: Any]] ?? []
                    let signatures: [[String: Any]] = outputs.map { output in
                        ["amount": output["amount"] as Any, "id": output["id"] as Any, "C_": output["B_"] as Any]
                    }
                    data = (try? JSONSerialization.data(withJSONObject: ["signatures": signatures])) ?? Data()
                }
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}

            private static func payload(_ request: URLRequest) -> Data {
                if let body = request.httpBody { return body }
                guard let stream = request.httpBodyStream else { return Data() }
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    data.append(buffer, count: count)
                }
                return data
            }
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MintStub.self]
        let session = URLSession(configuration: config)
        let input = CashuProof(id: "00", amount: 1, secret: "spent", c: "02" + String(repeating: "11", count: 32))
        let fresh = try await CashuMint.swap(mintURL: "https://mint.example.com", unit: "sat", inputs: [input], session: session)
        let proof = try XCTUnwrap(fresh.first)
        let point = try XCTUnwrap(Secp256k1.hashToCurve(proof.secret))
        XCTAssertEqual(proof.amount, 1)
        XCTAssertEqual(proof.c, Hex.encode(point.compressed))
    }

    func testMintAddressComesFromTheToken() {
        XCTAssertEqual(CashuCodec.canonicalMint("https://mint.example.com/"), "https://mint.example.com")
        XCTAssertEqual(CashuCodec.canonicalMint(""), "")
        XCTAssertNotEqual(CashuCodec.canonicalMint("  "), "https://mint.minibits.cash/Bitcoin")
    }

    func testMintQuoteParsesTheInvoice() {
        let json: [String: Any] = [
            "quote": "q-1",
            "request": "lnbc10n",
            "state": "UNPAID",
            "expiry": 1_700_000_000_000
        ]
        let quote = CashuMint.parseQuote(mintURL: "https://mint.example.com/", amount: 1, unit: "sat", json: json)
        XCTAssertEqual(quote?.mintURL, "https://mint.example.com")
        XCTAssertEqual(quote?.quoteID, "q-1")
        XCTAssertEqual(quote?.request, "lnbc10n")
        XCTAssertEqual(quote?.expiry, 1_700_000_000)
        XCTAssertEqual(CashuMint.parseState(json), .unpaid)
        XCTAssertEqual(CashuMint.parseState(["state": "PENDING"]), .unpaid)
        XCTAssertEqual(CashuMint.parseState(["paid": true]), .paid)
        XCTAssertEqual(CashuMint.parseState(["state": "ISSUED"]), .issued)
    }

    func testSendChangeSplitsTheAmountApart() throws {
        XCTAssertEqual(CashuBlind.sendSplit(amount: 3, change: 1, denominations: [1, 2, 4, 8]), [2, 1, 1])
        let four = CashuProof(id: "00", amount: 4, secret: "four", c: "02" + String(repeating: "ab", count: 32))
        var wallet = PocketWallet()
        try wallet.keepMinted(mintURL: "https://mint.example.com", unit: "sat", proofs: [four])
        XCTAssertEqual(wallet.cover(amount: 3)?.proofs.map(\.amount), [4])
        XCTAssertThrowsError(try wallet.send(amount: 3, memo: nil, maxUTF8Bytes: 255)) { error in
            XCTAssertEqual(error as? PocketWalletError, .noExactProofs(available: 4, requested: 3))
        }
        let two = CashuProof(id: "00", amount: 2, secret: "two", c: "02" + String(repeating: "cd", count: 32))
        let one = CashuProof(id: "00", amount: 1, secret: "one", c: "02" + String(repeating: "ef", count: 32))
        let change = CashuProof(id: "00", amount: 1, secret: "change", c: "02" + String(repeating: "11", count: 32))
        try wallet.replaceUnspent(mintURL: "https://mint.example.com", unit: "sat", spent: [four], received: [two, one, change])
        XCTAssertEqual(wallet.spendable(), 4)
        let sent = try wallet.send(amount: 3, memo: nil, maxUTF8Bytes: 255)
        XCTAssertEqual(try CashuCodec.decode(sent)[0].amount, 3)
        XCTAssertEqual(wallet.spendable(), 1)
    }

    func testMintedNotesAreSpendableImmediately() throws {
        var wallet = PocketWallet()
        let proof = CashuProof(id: "00", amount: 8, secret: "fresh", c: "02" + String(repeating: "ab", count: 32))
        try wallet.keepMinted(mintURL: "https://mint.example.com/", unit: "sat", proofs: [proof])
        XCTAssertEqual(wallet.spendable(), 8)
        XCTAssertEqual(wallet.pendingBatches().count, 0)
        try wallet.keepMinted(mintURL: "https://mint.example.com", unit: "sat", proofs: [proof])
        XCTAssertEqual(wallet.spendable(), 8)
    }

    func testCashuMintRedeemsAPaidInvoice() async throws {
        final class MintStub: URLProtocol {
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                let path = request.url?.path ?? ""
                let data: Data
                if path.contains("quote/bolt11/") {
                    data = Data(#"{"quote":"q-1","request":"lnbc1","state":"PAID","expiry":2000000000}"#.utf8)
                } else if path.hasSuffix("quote/bolt11") {
                    data = Data(#"{"quote":"q-1","request":"lnbc1","state":"UNPAID","expiry":2000000000}"#.utf8)
                } else if path.hasSuffix("mint/bolt11") {
                    let posted = Self.payload(request)
                    let object = (try? JSONSerialization.jsonObject(with: posted)) as? [String: Any]
                    let outputs = object?["outputs"] as? [[String: Any]] ?? []
                    let signatures: [[String: Any]] = outputs.map { output in
                        ["amount": output["amount"] as Any, "id": output["id"] as Any, "C_": output["B_"] as Any]
                    }
                    data = (try? JSONSerialization.data(withJSONObject: ["signatures": signatures])) ?? Data()
                } else {
                    let key = "0279be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798"
                    data = Data(#"{"keysets":[{"id":"00","unit":"sat","keys":{"1":"\#(key)"}}]}"#.utf8)
                }
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}

            private static func payload(_ request: URLRequest) -> Data {
                if let body = request.httpBody { return body }
                guard let stream = request.httpBodyStream else { return Data() }
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    data.append(buffer, count: count)
                }
                return data
            }
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MintStub.self]
        let session = URLSession(configuration: config)
        let quote = try await CashuMint.requestQuote(mintURL: "https://mint.example.com", amount: 1, unit: "sat", session: session)
        XCTAssertEqual(quote.request, "lnbc1")
        let state = try await CashuMint.quoteState(mintURL: quote.mintURL, quoteID: quote.quoteID, session: session)
        XCTAssertEqual(state, .paid)
        let proofs = try await CashuMint.redeem(quote, session: session)
        let proof = try XCTUnwrap(proofs.first)
        let point = try XCTUnwrap(Secp256k1.hashToCurve(proof.secret))
        XCTAssertEqual(proof.amount, 1)
        XCTAssertEqual(proof.c, Hex.encode(point.compressed))
        var wallet = PocketWallet()
        try wallet.keepMinted(mintURL: quote.mintURL, unit: quote.unit, proofs: proofs)
        XCTAssertEqual(wallet.spendable(), 1)
    }

    func testCashuMintSwapMakesSendChange() async throws {
        final class MintStub: URLProtocol {
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                let path = request.url?.path ?? ""
                let data: Data
                if path.hasSuffix("v1/swap") {
                    let posted = Self.payload(request)
                    let object = (try? JSONSerialization.jsonObject(with: posted)) as? [String: Any]
                    let outputs = object?["outputs"] as? [[String: Any]] ?? []
                    let signatures: [[String: Any]] = outputs.map { output in
                        ["amount": output["amount"] as Any, "id": output["id"] as Any, "C_": output["B_"] as Any]
                    }
                    data = (try? JSONSerialization.data(withJSONObject: ["signatures": signatures])) ?? Data()
                } else {
                    let key = "0279be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798"
                    data = Data(#"{"keysets":[{"id":"00","unit":"sat","keys":{"1":"\#(key)","2":"\#(key)","4":"\#(key)"}}]}"#.utf8)
                }
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}

            private static func payload(_ request: URLRequest) -> Data {
                if let body = request.httpBody { return body }
                guard let stream = request.httpBodyStream else { return Data() }
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    data.append(buffer, count: count)
                }
                return data
            }
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MintStub.self]
        let session = URLSession(configuration: config)
        let four = CashuProof(id: "00", amount: 4, secret: "four", c: "02" + String(repeating: "11", count: 32))
        let fresh = try await CashuMint.swap(
            mintURL: "https://mint.example.com",
            unit: "sat",
            inputs: [four],
            sendAmount: 3,
            session: session
        )
        XCTAssertEqual(fresh.map(\.amount).sorted(), [1, 1, 2])
        var wallet = PocketWallet()
        try wallet.keepMinted(mintURL: "https://mint.example.com", unit: "sat", proofs: [four])
        try wallet.replaceUnspent(mintURL: "https://mint.example.com", unit: "sat", spent: [four], received: fresh)
        let sent = try wallet.send(amount: 3, memo: nil, maxUTF8Bytes: 1_000)
        XCTAssertEqual(try CashuCodec.decode(sent)[0].amount, 3)
        XCTAssertEqual(wallet.spendable(), 1)
    }

    func testProofFeeRoundsUp() {
        let priced = CashuProof(id: "00", amount: 1, secret: "a", c: "02" + String(repeating: "aa", count: 32))
        XCTAssertEqual(CashuMint.proofFee([priced, priced], fees: ["00": 1000]), 2)
        XCTAssertEqual(CashuMint.proofFee([priced], fees: [:]), 0)
    }

    func testRequestQuoteRefusesABlankMint() async {
        do {
            _ = try await CashuMint.requestQuote(mintURL: "  ", amount: 1)
            XCTFail("a blank mint address should be refused")
        } catch let error as CashuMintError {
            XCTAssertEqual(error, .invalidResponse)
        } catch {
            XCTFail("unexpected error \(error)")
        }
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
        XCTAssertEqual(wallet.hold(encoded), .pending)
        XCTAssertEqual(wallet.spendable(), 0)
        try wallet.finishSwap(mintURL: mint, unit: "sat", spent: [one, four], received: [one, four])
        XCTAssertEqual(wallet.hold(encoded), .saved)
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
        let two = CashuProof(id: "00ad268c4d1f5826", amount: 2, secret: "two", c: c)
        try wallet.finishSwap(mintURL: mint, unit: "sat", spent: [two], received: [two])
        XCTAssertEqual(wallet.spendable(), 3)

        let longMint = "https://mint.example.com/" + String(repeating: "a", count: 240)
        let bulky = try CashuCodec.encodeV4(CashuToken(mintURL: longMint, unit: "sat", memo: nil, proofs: [one]))
        var bulkyWallet = PocketWallet()
        _ = try bulkyWallet.claim(bulky)
        try bulkyWallet.finishSwap(mintURL: longMint, unit: "sat", spent: [one], received: [one])
        XCTAssertThrowsError(try bulkyWallet.send(amount: 1, memo: nil, maxUTF8Bytes: 255)) { error in
            guard let walletError = error as? PocketWalletError, case .tokenTooLong = walletError else {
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
        XCTAssertNil(incoming)
        _ = network
    }

    func testPaymentPayloadIsNotVisibleToTheRelay() {
        let secret = Data("lnbc-audit-payload-9f3c1a".utf8)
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
            if case .incoming = event { delivered = true }
        }
        relay.engine.onEvent = { event in
            if case .incoming = event { relayOpened = true }
        }

        XCTAssertEqual(
            alice.engine.sendPayment(
                asset: "lightning",
                note: "coffee",
                signedPayload: secret,
                to: charlie.engine.identity.peerID,
                messageID: "pay-audit"
            ),
            .sent
        )
        XCTAssertFalse(delivered)
        XCTAssertFalse(relayOpened)
        XCTAssertFalse(carried.contains { $0.range(of: secret) != nil })
    }

    func testPaymentReceiptReachesTheSenderWithoutThePayload() {
        let secret = Data("lnbc-signed".utf8)
        let alice = node("Ada")
        let charlie = node("Chen")
        let network = LineNetwork(nodes: [alice, charlie])
        var accepted: String?
        alice.engine.onEvent = { event in
            if case .paymentAccepted(let id) = event { accepted = id }
        }
        XCTAssertEqual(
            alice.engine.sendPayment(
                asset: "lightning",
                note: "coffee",
                signedPayload: secret,
                to: charlie.engine.identity.peerID,
                messageID: "pay-1"
            ),
            .sent
        )
        var carried: [Data] = []
        let forward = charlie.engine.transmit
        charlie.engine.transmit = { frame, except in
            carried.append(frame)
            forward?(frame, except)
        }
        XCTAssertEqual(
            charlie.engine.sendPaymentReceipt(for: "pay-1", to: alice.engine.identity.peerID),
            .sent
        )
        XCTAssertEqual(accepted, "pay-1")
        XCTAssertFalse(carried.contains { $0.range(of: secret) != nil })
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

    func testKeyLinkKeepsTheKey() {
        let fingerprint = String(repeating: "ab", count: 32)
        let url = URL(string: KeyLink.url(for: fingerprint))!
        XCTAssertEqual(KeyLink.fingerprint(in: url), fingerprint)
        XCTAssertEqual(KeyLink.fingerprint(in: URL(string: "meshing:\(fingerprint)")!), fingerprint)
        XCTAssertNil(KeyLink.fingerprint(in: URL(string: "meshing://key/")!))
        XCTAssertNil(KeyLink.fingerprint(in: URL(string: "https://example.com")!))
    }

    func testFieldInverseMatchesMultiplication() {
        let samples = [
            Secp256k1.Scalar(limbs: (1, 0, 0, 0)),
            Secp256k1.Scalar(limbs: (2, 0, 0, 0)),
            Secp256k1.Scalar(limbs: (3, 0, 0, 0)),
            Secp256k1.Scalar(limbs: (0xFFFF, 1, 2, 3)),
            Secp256k1.Field.prime.n.limbsMinusOne()
        ]
        for scalar in samples {
            let field = Secp256k1.Field(n: scalar)
            XCTAssertTrue((field * field.inverse()).n.limbs == Secp256k1.Scalar.one.limbs)
        }
    }

    func testSchnorrMatchesBIP340() {
        let secret = hex("0000000000000000000000000000000000000000000000000000000000000003")
        let pub = hex("F9308A019258C31049344F85F89D5229B531C845836F99B08601F113BCE036F9")
        let aux = Data(count: 32)
        let message = Data(count: 32)
        let signature = hex("E907831F80848D1069A5371B402410364BDF1C5F8307B0084C55F1CE2DCA821525F66A4A85EA8B71E482A74F382D2CE5EBEEE8FDB2172F477DF4900D310536C0")
        XCTAssertEqual(Schnorr.publicKey(for: secret), pub)
        XCTAssertEqual(Schnorr.sign(message: message, secret: secret, aux: aux), signature)
        XCTAssertTrue(Schnorr.verify(message: message, publicKey: pub, signature: signature))
        let odd = hex("EEFDEA4CDB677750A420FEE807EACF21EB9898AE79B9768766E4FAA04A2D4A34")
        XCTAssertFalse(Schnorr.verify(message: message, publicKey: odd, signature: signature))
    }

    func testNIP44MatchesTheSpecVector() {
        let secret = Data(count: 31) + Data([1])
        let other = Data(count: 31) + Data([2])
        let publicKey = Schnorr.publicKey(for: other)!
        let conversation = NIP44.conversationKey(secret: secret, publicKey: publicKey)!
        XCTAssertEqual(Hex.encode(conversation), "c41c775356fd92eadc63ff5a0dc1da211b268cbea22316767095b2871ea1412d")
        let nonce = Data(count: 31) + Data([1])
        let payload = NIP44.encrypt(plaintext: "a", conversationKey: conversation, nonce: nonce)
        XCTAssertEqual(
            payload,
            "AgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABee0G5VSK0/9YypIObAtDKfYEAjD35uVkHyB0F4DwrcNaCXlCWZKaArsGrY6M9wnuTMxWfp1RTN9Xga8no+kF5Vsb"
        )
        XCTAssertEqual(NIP44.decrypt(payload: payload!, conversationKey: conversation), "a")
        XCTAssertEqual(NIP44.paddedLength(for: 1), 32)
        XCTAssertEqual(NIP44.paddedLength(for: 33), 64)
    }

    func testGiftWrapRoundTripAndAnnouncementKey() throws {
        let alice = NostrIdentity.generate()
        let bob = NostrIdentity.generate()
        let event = try XCTUnwrap(NostrDM.wrap(
            letter: .text(id: "m1", body: "hello from afar", peer: "0011223344556677"),
            recipientPublicKey: bob.publicKey,
            sender: alice
        ))
        XCTAssertEqual(event.kind, 1059)
        XCTAssertTrue(event.hasValidSignature)
        XCTAssertNotEqual(event.pubkey, alice.publicKeyHex)
        let opened = try XCTUnwrap(NostrDM.open(event, recipient: bob))
        XCTAssertEqual(NostrLetter.decode(opened.content), .text(id: "m1", body: "hello from afar", peer: "0011223344556677"))
        XCTAssertEqual(opened.senderPublicKey, alice.publicKey)
        let members = ["0011223344556677", "aabbccddeeff0011"]
        let names = ["Ada", "Bea"]
        let group = try XCTUnwrap(NostrDM.wrap(
            letter: .group(
                id: "m2|aabbccddeeff0011|0",
                group: "group-1",
                title: "Trip",
                sender: "Ada",
                body: "still here",
                memberIDs: members,
                memberNames: names
            ),
            recipientPublicKey: bob.publicKey,
            sender: alice
        ))
        let openedGroup = try XCTUnwrap(NostrDM.open(group, recipient: bob))
        XCTAssertEqual(
            NostrLetter.decode(openedGroup.content),
            .group(
                id: "m2|aabbccddeeff0011|0",
                group: "group-1",
                title: "Trip",
                sender: "Ada",
                body: "still here",
                memberIDs: members,
                memberNames: names
            )
        )
        XCTAssertNil(NostrLetter.decode(NostrDM.open(group, recipient: alice)?.content ?? ""))
        XCTAssertNil(NostrLetter.group(
            id: "m2",
            group: "group-1",
            title: "Trip",
            sender: "Ada",
            body: "still here",
            memberIDs: ["0011223344556677"],
            memberNames: ["Ada"]
        ).encoded())
        XCTAssertNil(NostrDM.open(event, recipient: alice))

        var broken = event
        broken.signature = String(repeating: "0", count: 128)
        XCTAssertNil(NostrDM.open(broken, recipient: bob))

        let mesh = DeviceIdentity.generate(nickname: "Ada")
        let announcement = Announcement(
            nickname: "Ada",
            noisePublicKey: mesh.noisePublicKey,
            signingPublicKey: mesh.signingPublicKey,
            nostrPublicKey: alice.publicKey
        )
        let decoded = try XCTUnwrap(Announcement.decode(announcement.encode()!))
        XCTAssertEqual(decoded.nostrPublicKey, alice.publicKey)
        let legacy = Announcement(
            nickname: "Ada",
            noisePublicKey: mesh.noisePublicKey,
            signingPublicKey: mesh.signingPublicKey
        )
        XCTAssertNil(Announcement.decode(legacy.encode()!)?.nostrPublicKey)
    }

    func testRelayReturnsAGiftWrap() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MESH_RELAY"] == "1")
        let alice = NostrIdentity.generate()
        let bob = NostrIdentity.generate()
        let event = try XCTUnwrap(NostrDM.wrap(
            letter: .text(id: "relay-1", body: "via relay", peer: "0011223344556677"),
            recipientPublicKey: bob.publicKey,
            sender: alice
        ))
        let probe = RelayProbe(pubkey: bob.publicKeyHex)
        probe.start()
        let opened = expectation(description: "socket open")
        probe.onOpen = { opened.fulfill() }
        wait(for: [opened], timeout: 20)
        let arrived = expectation(description: "relay returned the gift wrap")
        probe.onEvent = { incoming in
            if incoming.id == event.id { arrived.fulfill() }
        }
        probe.send(try XCTUnwrap(event.relayFrame()))
        let result = XCTWaiter.wait(for: [arrived], timeout: 20)
        let log = probe.log.joined(separator: "\n")
        try? log.write(toFile: "/tmp/nostr-relay-log.txt", atomically: true, encoding: .utf8)
        if result != .completed {
            XCTFail(log)
        }
        probe.stop()
    }

    /// The same client the app uses, against a relay that is up. damus was returning 503.
    func testClientReturnsAGiftWrap() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MESH_RELAY"] == "1")
        let alice = NostrIdentity.generate()
        let bob = NostrIdentity.generate()
        let event = try XCTUnwrap(NostrDM.wrap(
            letter: .text(id: "relay-2", body: "via client", peer: "0011223344556677"),
            recipientPublicKey: bob.publicKey,
            sender: alice
        ))
        let client = NostrClient(relays: [URL(string: "wss://nos.lol")!])
        let published = expectation(description: "relay accepted the gift wrap")
        let arrived = expectation(description: "client returned the gift wrap")
        client.onPublished = { id in
            if id == event.id { published.fulfill() }
        }
        client.onGiftWrap = { incoming in
            if incoming.id == event.id { arrived.fulfill() }
        }
        client.start(watching: bob.publicKeyHex)
        client.publish(event)
        wait(for: [published, arrived], timeout: 40)
        client.stop()
    }

    private func hex(_ value: String) -> Data {
        Hex.decode(value)!
    }

    func testSignedBytesUseBitlePadding() {
        let identity = DeviceIdentity.generate(nickname: "Ada")
        let small = MeshPacket(
            type: WireType.announce,
            senderID: identity.peerID,
            recipientID: nil,
            timestamp: 1,
            payload: Data(repeating: 0xAB, count: 200),
            signature: nil,
            ttl: 7
        )
        XCTAssertEqual(small.signingBytes()?.count, 256)
        let boundary = MeshPacket(
            type: WireType.announce,
            senderID: identity.peerID,
            recipientID: nil,
            timestamp: 1,
            payload: Data(repeating: 0xAB, count: 230),
            signature: nil,
            ttl: 7
        )
        // 22 byte header + 230 = 252. The next block is 512, and a 260-byte pad
        // cannot be written as PKCS#7, so the signed bytes stay unpadded.
        XCTAssertEqual(boundary.signingBytes()?.count, 252)
    }

    func testShortTextCrossesTwoHops() {
        let alice = node("Ada")
        let first = node("NodeA")
        let second = node("NodeB")
        let bob = node("Bo")
        let network = LineNetwork(nodes: [alice, first, second, bob])
        alice.engine.announce()
        bob.engine.announce()
        var received: [String] = []
        bob.engine.onEvent = { event in
            if case .incoming(let chat) = event, case .text(let text) = chat.content {
                received.append(text)
            }
        }
        let status = alice.engine.sendText("across", to: bob.engine.identity.peerID, messageID: "hop")
        XCTAssertEqual(status, .sent)
        XCTAssertEqual(received, ["across"])
        let reply = bob.engine.sendText("back", to: alice.engine.identity.peerID, messageID: "reply")
        XCTAssertEqual(reply, .sent)
        _ = network
    }

    func testCourierWaitsUntilTheRecipientReturns() throws {
        let alice = node("Ada")
        let relay = node("Node")
        relay.engine.announcesAsRelay = true
        relay.engine.maxFrameBytes = 512
        alice.engine.maxFrameBytes = 512
        let network = LineNetwork(nodes: [alice, relay])
        relay.engine.announce()
        alice.engine.announce()
        let link = alice.engine.currentSiteLink()
        XCTAssertEqual(link.nodeName, "Node")
        XCTAssertEqual(link.handshake, .ready)

        let charlie = node("Chen")
        charlie.engine.maxFrameBytes = 512
        var introduction: [Data] = []
        charlie.engine.transmit = { frame, _ in introduction.append(frame) }
        charlie.engine.neighborCount = 1
        charlie.engine.announce()
        for frame in introduction {
            alice.engine.handleIncoming(frame, from: "charlie")
        }

        let deliver = alice.engine.transmit
        var sent: [Data] = []
        alice.engine.transmit = { frame, except in
            sent.append(frame)
            deliver?(frame, except)
        }
        let status = alice.engine.sendText("hello", to: charlie.engine.identity.peerID, messageID: "mail-1")
        XCTAssertEqual(status, .sent)
        XCTAssertEqual(alice.engine.currentSiteLink().handoff, "Handed to the radio")

        let deposits = sent.compactMap { BinaryProtocol.decode($0) }.filter { $0.type == WireType.courier }
        let deposit = try XCTUnwrap(deposits.first)
        XCTAssertEqual(deposit.recipientID, relay.engine.identity.peerID)
        XCTAssertTrue(PacketSigner.verify(deposit, publicKey: alice.engine.identity.signingPublicKey))
        let envelope = try XCTUnwrap(Courier.decode(deposit.payload))
        XCTAssertEqual(
            envelope.recipientTag,
            Courier.tag(for: charlie.engine.identity.noisePublicKey, day: Courier.epochDay(deposit.timestamp))
        )

        var got: [String] = []
        charlie.engine.onEvent = { event in
            if case .incoming(let chat) = event, case .text(let text) = chat.content {
                got.append(text)
            }
        }
        var handover = deposit
        handover.senderID = relay.engine.identity.peerID
        handover.recipientID = charlie.engine.identity.peerID
        handover.signature = nil
        charlie.engine.handleIncoming(BinaryProtocol.encode(handover, padding: false)!, from: "node")
        XCTAssertEqual(got, ["hello"])
        charlie.engine.handleIncoming(BinaryProtocol.encode(handover, padding: false)!, from: "node")
        XCTAssertEqual(got, ["hello"])
        _ = network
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

private final class RelayProbe: NSObject, URLSessionWebSocketDelegate {
    var onOpen: (() -> Void)?
    var onEvent: ((NostrEvent) -> Void)?
    private(set) var log: [String] = []
    private let pubkey: String
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private let lock = NSLock()

    init(pubkey: String) {
        self.pubkey = pubkey
        super.init()
    }

    func start() {
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        self.session = session
        let task = session.webSocketTask(with: URL(string: "wss://nos.lol")!)
        self.task = task
        task.resume()
        listen(task)
    }

    func send(_ text: String) {
        note("send \(text.prefix(180))")
        task?.send(.string(text)) { [weak self] error in
            self?.note("send done \(error?.localizedDescription ?? "ok")")
        }
    }

    func stop() {
        task?.cancel(with: .goingAway, reason: nil)
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        note("open")
        let filter = "{\"kinds\":[1059],\"#p\":[\"\(pubkey)\"],\"limit\":10}"
        task?.send(.string("[\"REQ\",\"meshing\",\(filter)]")) { [weak self] error in
            self?.note("req \(error?.localizedDescription ?? "ok")")
        }
        onOpen?()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        note("closed \(error?.localizedDescription ?? "clean")")
    }

    private func listen(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            switch result {
            case .success(let message):
                let text: String
                switch message {
                case .string(let value): text = value
                case .data(let data): text = String(data: data, encoding: .utf8) ?? "<bytes>"
                @unknown default: text = "?"
                }
                self?.note("in \(text.prefix(500))")
                if let data = text.data(using: .utf8),
                   let frame = try? JSONSerialization.jsonObject(with: data) as? [Any],
                   frame.first as? String == "EVENT",
                   frame.count >= 3,
                   let object = frame[2] as? [String: Any],
                   let id = object["id"] as? String,
                   let pubkey = object["pubkey"] as? String,
                   let created = object["created_at"] as? NSNumber,
                   let kind = object["kind"] as? NSNumber,
                   let content = object["content"] as? String,
                   let sig = object["sig"] as? String {
                    self?.onEvent?(NostrEvent(
                        id: id,
                        pubkey: pubkey,
                        createdAt: created.intValue,
                        kind: kind.intValue,
                        tags: [],
                        content: content,
                        signature: sig
                    ))
                }
                self?.listen(task)
            case .failure(let error):
                self?.note("recv \(error.localizedDescription)")
            }
        }
    }

    private func note(_ line: String) {
        lock.lock()
        log.append(line)
        lock.unlock()
    }
}
