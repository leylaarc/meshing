import CryptoKit
import Foundation
import Security

/// A secp256k1 key used only for Nostr. It is not the Noise key, so a relay
/// cannot connect a gift wrap to the Bluetooth identity.
public struct NostrIdentity: Equatable {
    public let secret: Data
    public let publicKey: Data

    public var publicKeyHex: String { Hex.encode(publicKey) }

    public init?(secret: Data) {
        guard let publicKey = Schnorr.publicKey(for: secret) else { return nil }
        self.secret = secret
        self.publicKey = publicKey
    }

    public static func generate() -> NostrIdentity {
        while true {
            var bytes = Data(count: 32)
            let status = bytes.withUnsafeMutableBytes { raw in
                SecRandomCopyBytes(kSecRandomDefault, 32, raw.baseAddress!)
            }
            if status == errSecSuccess, let identity = NostrIdentity(secret: bytes) {
                return identity
            }
        }
    }

    public static func loadOrCreate() -> NostrIdentity {
        if let stored = IdentityStore.nostrSecret(), let identity = NostrIdentity(secret: stored) {
            return identity
        }
        let created = generate()
        IdentityStore.saveNostrSecret(created.secret)
        return created
    }
}

public struct NostrEvent: Equatable {
    public var id: String
    public var pubkey: String
    public var createdAt: Int
    public var kind: Int
    public var tags: [[String]]
    public var content: String
    public var signature: String

    public func relayFrame() -> String? {
        let object: [String: Any] = [
            "id": id,
            "pubkey": pubkey,
            "created_at": createdAt,
            "kind": kind,
            "tags": tags,
            "content": content,
            "sig": signature
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: ["EVENT", object], options: [.withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    public var hasValidSignature: Bool {
        guard let digest = Self.digest(pubkey: pubkey, createdAt: createdAt, kind: kind, tags: tags, content: content),
              Hex.encode(digest) == id,
              let key = Hex.decode(pubkey),
              let signature = Hex.decode(signature) else { return false }
        return Schnorr.verify(message: digest, publicKey: key, signature: signature)
    }

    static func sign(
        secret: Data,
        publicKey: Data,
        createdAt: Int,
        kind: Int,
        tags: [[String]],
        content: String
    ) -> NostrEvent? {
        guard let digest = digest(pubkey: Hex.encode(publicKey), createdAt: createdAt, kind: kind, tags: tags, content: content),
              let aux = randomBytes(32),
              let signature = Schnorr.sign(message: digest, secret: secret, aux: aux) else { return nil }
        return NostrEvent(
            id: Hex.encode(digest),
            pubkey: Hex.encode(publicKey),
            createdAt: createdAt,
            kind: kind,
            tags: tags,
            content: content,
            signature: Hex.encode(signature)
        )
    }

    static func digest(pubkey: String, createdAt: Int, kind: Int, tags: [[String]], content: String) -> Data? {
        let canonical = "[0,\"\(pubkey)\",\(createdAt),\(kind),\(json(tags)),\(json(content))]"
        return Data(SHA256.hash(data: Data(canonical.utf8)))
    }

    private static func json(_ tags: [[String]]) -> String {
        "[" + tags.map { "[" + $0.map(json).joined(separator: ",") + "]" }.joined(separator: ",") + "]"
    }

    private static func json(_ value: String) -> String {
        var out = "\""
        for byte in value.utf8 {
            switch byte {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x08: out += "\\b"
            case 0x09: out += "\\t"
            case 0x0A: out += "\\n"
            case 0x0C: out += "\\f"
            case 0x0D: out += "\\r"
            case 0x00...0x1F:
                out += String(format: "\\u%04x", byte)
            default:
                out.append(Character(UnicodeScalar(byte)))
            }
        }
        out += "\""
        return out
    }

    private static func randomBytes(_ count: Int) -> Data? {
        var bytes = Data(count: count)
        let status = bytes.withUnsafeMutableBytes { raw in
            SecRandomCopyBytes(kSecRandomDefault, count, raw.baseAddress!)
        }
        return status == errSecSuccess ? bytes : nil
    }
}

/// What a Meshing gift wrap carries. Another Nostr app sees this blob, not the chat.
public enum NostrLetter: Equatable {
    /// `peer` is the sender's mesh id, so the receiver can file the note even if the key exchange was missed.
    case text(id: String, body: String, peer: String)
    case delivered(id: String)
    /// One member's copy of a group note. `id` is that copy's id, so a delivery notice maps back to it.
    case group(id: String, group: String, title: String, sender: String, body: String, memberIDs: [String], memberNames: [String])

    public func encoded() -> String? {
        let object: [String: String]
        switch self {
        case .text(let id, let body, let peer):
            var fields = ["k": "t", "id": id, "b": body]
            if !peer.isEmpty { fields["p"] = peer }
            object = fields
        case .delivered(let id):
            object = ["k": "d", "id": id]
        case .group(let id, let group, let title, let sender, let body, let memberIDs, let memberNames):
            guard let members = Self.memberFields(ids: memberIDs, names: memberNames),
                  !id.isEmpty, id.utf8.count <= 96,
                  !group.isEmpty, group.utf8.count <= 64,
                  !title.isEmpty, title.utf8.count <= 80,
                  !body.isEmpty, body.utf8.count <= 4000 else { return nil }
            object = ["k": "g", "id": id, "g": group, "t": title, "s": sender, "b": body, "m": members.ids, "n": members.names]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else {
            return nil
        }
        return "m1:" + data.base64EncodedString()
    }

    public static func decode(_ raw: String) -> NostrLetter? {
        guard raw.hasPrefix("m1:"),
              let data = Data(base64Encoded: String(raw.dropFirst(3))),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              let id = object["id"], !id.isEmpty, id.utf8.count <= 96 else { return nil }
        switch object["k"] {
        case "t":
            guard let body = object["b"] else { return nil }
            return .text(id: id, body: body, peer: object["p"] ?? "")
        case "d":
            return .delivered(id: id)
        case "g":
            guard let group = object["g"], !group.isEmpty, group.utf8.count <= 64,
                  let title = object["t"], !title.isEmpty, title.utf8.count <= 80,
                  let sender = object["s"],
                  let body = object["b"], !body.isEmpty, body.utf8.count <= 4000,
                  let packed = Self.members(ids: object["m"] ?? "", names: object["n"] ?? "") else { return nil }
            return .group(
                id: id,
                group: group,
                title: title,
                sender: sender,
                body: body,
                memberIDs: packed.ids,
                memberNames: packed.names
            )
        default:
            return nil
        }
    }

    private static func memberFields(ids: [String], names: [String]) -> (ids: String, names: String)? {
        let memberIDs = ids.map { $0.lowercased() }
        guard (2...8).contains(memberIDs.count), memberIDs.count == names.count,
              memberIDs.allSatisfy(isPeerHex),
              names.allSatisfy({ !$0.contains(nameSeparator) && $0.utf8.count <= 80 }) else { return nil }
        return (memberIDs.joined(separator: ","), names.joined(separator: nameSeparator))
    }

    private static func members(ids: String, names: String) -> (ids: [String], names: [String])? {
        let memberIDs = ids.split(separator: ",", omittingEmptySubsequences: false).map { $0.lowercased() }
        let memberNames = names.components(separatedBy: nameSeparator)
        guard (2...8).contains(memberIDs.count),
              memberIDs.count == memberNames.count,
              memberIDs.allSatisfy(isPeerHex),
              memberNames.allSatisfy({ $0.utf8.count <= 80 }) else { return nil }
        return (memberIDs, memberNames)
    }

    private static func isPeerHex(_ value: String) -> Bool {
        value.count == 16 && value.allSatisfy(\.isHexDigit)
    }

    private static let nameSeparator = "\u{1e}"
}

public struct OpenedNostrMessage: Equatable {
    public var content: String
    public var senderPublicKey: Data
    public var sentAt: Date
}

/// NIP-17 gift wrap. The seal is signed by the real sender. The wrap is signed
/// by a one-time key, so a relay learns who it is for and not who sent it.
public enum NostrDM {
    public static func wrap(
        letter: NostrLetter,
        recipientPublicKey: Data,
        sender: NostrIdentity,
        now: Date = Date()
    ) -> NostrEvent? {
        guard recipientPublicKey.count == 32, let content = letter.encoded() else { return nil }
        let createdAt = Int(now.timeIntervalSince1970)
        let rumorTags = [["p", Hex.encode(recipientPublicKey)]]
        guard let rumorDigest = NostrEvent.digest(
            pubkey: sender.publicKeyHex,
            createdAt: createdAt,
            kind: 14,
            tags: rumorTags,
            content: content
        ) else { return nil }
        let rumor = rumorJSON(
            id: Hex.encode(rumorDigest),
            pubkey: sender.publicKeyHex,
            createdAt: createdAt,
            kind: 14,
            tags: rumorTags,
            content: content
        )
        guard let sealed = encrypt(rumor, from: sender.secret, to: recipientPublicKey),
              let seal = NostrEvent.sign(
                secret: sender.secret,
                publicKey: sender.publicKey,
                createdAt: skewed(createdAt),
                kind: 13,
                tags: [],
                content: sealed
              ),
              let sealJSON = eventJSON(seal),
              let ephemeral = Optional(NostrIdentity.generate()),
              let wrapped = encrypt(sealJSON, from: ephemeral.secret, to: recipientPublicKey) else { return nil }
        return NostrEvent.sign(
            secret: ephemeral.secret,
            publicKey: ephemeral.publicKey,
            createdAt: skewed(createdAt),
            kind: 1059,
            tags: [["p", Hex.encode(recipientPublicKey)]],
            content: wrapped
        )
    }

    public static func open(_ event: NostrEvent, recipient: NostrIdentity) -> OpenedNostrMessage? {
        guard event.kind == 1059, event.hasValidSignature,
              let wrapKey = Hex.decode(event.pubkey),
              let sealJSON = decrypt(event.content, from: wrapKey, to: recipient.secret),
              let seal = parseEvent(sealJSON), seal.kind == 13, seal.hasValidSignature,
              let senderKey = Hex.decode(seal.pubkey),
              let rumorJSON = decrypt(seal.content, from: senderKey, to: recipient.secret),
              let rumor = parseEvent(rumorJSON),
              rumor.pubkey.caseInsensitiveCompare(seal.pubkey) == .orderedSame else { return nil }
        return OpenedNostrMessage(
            content: rumor.content,
            senderPublicKey: senderKey,
            sentAt: Date(timeIntervalSince1970: TimeInterval(rumor.createdAt))
        )
    }

    private static func encrypt(_ plaintext: String, from secret: Data, to publicKey: Data) -> String? {
        guard let conversation = NIP44.conversationKey(secret: secret, publicKey: publicKey),
              let nonce = randomNonce() else { return nil }
        return NIP44.encrypt(plaintext: plaintext, conversationKey: conversation, nonce: nonce)
    }

    private static func decrypt(_ payload: String, from publicKey: Data, to secret: Data) -> String? {
        guard let conversation = NIP44.conversationKey(secret: secret, publicKey: publicKey) else { return nil }
        return NIP44.decrypt(payload: payload, conversationKey: conversation)
    }

    /// NIP-59 asks for up to two days of jitter. Public relays reject a note that old, so the jitter stays inside the window they accept.
    private static func skewed(_ now: Int) -> Int {
        max(0, now - Int.random(in: 0...120))
    }

    private static func randomNonce() -> Data? {
        var bytes = Data(count: 32)
        let status = bytes.withUnsafeMutableBytes { raw in
            SecRandomCopyBytes(kSecRandomDefault, 32, raw.baseAddress!)
        }
        return status == errSecSuccess ? bytes : nil
    }

    private static func rumorJSON(
        id: String,
        pubkey: String,
        createdAt: Int,
        kind: Int,
        tags: [[String]],
        content: String
    ) -> String {
        let encodedTags = tags.map { $0.map(jsonString).joined(separator: ",") }.map { "[\($0)]" }.joined(separator: ",")
        return "{\"id\":\(jsonString(id)),\"pubkey\":\(jsonString(pubkey)),\"created_at\":\(createdAt),\"kind\":\(kind),\"tags\":[\(encodedTags)],\"content\":\(jsonString(content))}"
    }

    private static func eventJSON(_ event: NostrEvent) -> String? {
        let object: [String: Any] = [
            "id": event.id,
            "pubkey": event.pubkey,
            "created_at": event.createdAt,
            "kind": event.kind,
            "tags": event.tags,
            "content": event.content,
            "sig": event.signature
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private static func parseEvent(_ json: String) -> NostrEvent? {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = object["id"] as? String,
              let pubkey = object["pubkey"] as? String,
              let createdAt = object["created_at"] as? NSNumber,
              let kind = object["kind"] as? NSNumber,
              let content = object["content"] as? String else { return nil }
        let tags = (object["tags"] as? [[Any]])?.compactMap { tag -> [String]? in
            let strings = tag.compactMap { $0 as? String }
            return strings.count == tag.count ? strings : nil
        } ?? []
        return NostrEvent(
            id: id,
            pubkey: pubkey,
            createdAt: createdAt.intValue,
            kind: kind.intValue,
            tags: tags,
            content: content,
            signature: object["sig"] as? String ?? ""
        )
    }

    private static func jsonString(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x08: out += "\\b"
            case 0x09: out += "\\t"
            case 0x0A: out += "\\n"
            case 0x0C: out += "\\f"
            case 0x0D: out += "\\r"
            case 0...0x1F:
                out += String(format: "\\u%04x", scalar.value)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
        return out
    }
}
