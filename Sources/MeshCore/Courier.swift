import CryptoKit
import Foundation

/// A BitChat courier envelope (packet type `0x04`).
///
/// A Bitle node stores the envelope when the packet is addressed to that node,
/// signed by the sender, and the sender's announce has already checked out.
/// The node never reads `ciphertext`. It hands the same bytes back when the
/// recipient's announce tag matches. The tag is HMAC-SHA256 of the recipient's
/// Noise static key over `bitchat-courier-tag-v1` and the UTC epoch day.
enum Courier {
    static let tagContext = Data("bitchat-courier-tag-v1".utf8)
    static let lifetimeMillis: UInt64 = 24 * 60 * 60 * 1000
    /// Mailbox record cap is 520 bytes, and 8 of those are the depositor id.
    static let maxEnvelopeBytes = 500

    struct Envelope: Equatable {
        var recipientTag: Data
        var expiryMillis: UInt64
        var ciphertext: Data
    }

    static func epochDay(_ millis: UInt64) -> UInt32 {
        UInt32((millis / 1000) / 86_400)
    }

    static func tag(for noisePublicKey: Data, day: UInt32) -> Data {
        var message = tagContext
        var big = day.bigEndian
        withUnsafeBytes(of: &big) { message.append(contentsOf: $0) }
        let code = HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: noisePublicKey))
        return Data(Data(code).prefix(16))
    }

    /// The node tries yesterday, today, and tomorrow, so a deposit made near midnight still matches.
    static func candidateTags(for noisePublicKey: Data, at millis: UInt64) -> [Data] {
        let day = epochDay(millis)
        let previous: UInt32 = day == 0 ? 0 : day - 1
        return [previous, day, day &+ 1].map { tag(for: noisePublicKey, day: $0) }
    }

    static func encode(_ envelope: Envelope) -> Data? {
        guard envelope.recipientTag.count == 16, !envelope.ciphertext.isEmpty else { return nil }
        var data = Data()
        append(0x01, envelope.recipientTag, to: &data)
        append(0x02, unsigned(envelope.expiryMillis), to: &data)
        append(0x03, envelope.ciphertext, to: &data)
        guard data.count <= maxEnvelopeBytes else { return nil }
        return data
    }

    static func decode(_ data: Data) -> Envelope? {
        let bytes = [UInt8](data)
        var offset = 0
        var tag: Data?
        var expiry: UInt64?
        var ciphertext: Data?
        while offset + 3 <= bytes.count {
            let kind = bytes[offset]
            let length = Int(UInt16(bytes[offset + 1]) << 8 | UInt16(bytes[offset + 2]))
            offset += 3
            guard offset + length <= bytes.count else { return nil }
            let value = Data(bytes[offset..<(offset + length)])
            offset += length
            switch kind {
            case 0x01:
                guard length == 16 else { return nil }
                tag = value
            case 0x02:
                guard length == 8 else { return nil }
                expiry = value.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            case 0x03:
                guard length > 0 else { return nil }
                ciphertext = value
            default:
                break
            }
        }
        guard let tag, let expiry, let ciphertext else { return nil }
        return Envelope(recipientTag: tag, expiryMillis: expiry, ciphertext: ciphertext)
    }

    /// Seals a private text to the recipient's Noise static key. The node stores this opaquely.
    static func seal(
        messageID: String,
        content: String,
        from identity: DeviceIdentity,
        to recipientNoiseKey: Data
    ) -> Data? {
        guard recipientNoiseKey.count == 32,
              let recipient = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: recipientNoiseKey),
              let sender = messageID.data(using: .utf8),
              let body = content.data(using: .utf8),
              sender.count <= 255,
              body.count <= PrivateText.maxUTF8Bytes else { return nil }
        let signed = sender + Data([0]) + body + identity.peerID
        guard let signature = try? identity.signingPrivate.signature(for: signed) else { return nil }
        var writer = TLVWriter()
        writer.append(0x00, sender)
        writer.append(0x01, body)
        writer.append(0x02, identity.peerID)
        writer.append(0x03, identity.signingPublicKey)
        writer.append(0x04, signature)
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let shared = try? ephemeral.sharedSecretFromKeyAgreement(with: recipient)
        guard let shared else { return nil }
        let key = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data("meshing-courier-v1".utf8),
            sharedInfo: recipientNoiseKey,
            outputByteCount: 32
        )
        guard let combined = try? ChaChaPoly.seal(writer.data, using: key).combined else { return nil }
        return Data("mcr1".utf8) + ephemeral.publicKey.rawRepresentation + combined
    }

    /// Opens a seal addressed to this phone. Returns nil when the tag, the box, or the signature does not check.
    static func open(_ ciphertext: Data, with identity: DeviceIdentity) -> (messageID: String, content: String, senderID: Data, signingKey: Data)? {
        let magic = Data("mcr1".utf8)
        guard ciphertext.starts(with: magic), ciphertext.count > magic.count + 32 + 16 else { return nil }
        let ephemeralBytes = ciphertext.dropFirst(magic.count).prefix(32)
        let combined = ciphertext.dropFirst(magic.count + 32)
        guard let ephemeral = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: Data(ephemeralBytes)),
              let shared = try? identity.noisePrivate.sharedSecretFromKeyAgreement(with: ephemeral) else { return nil }
        let key = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data("meshing-courier-v1".utf8),
            sharedInfo: identity.noisePublicKey,
            outputByteCount: 32
        )
        guard let box = try? ChaChaPoly.SealedBox(combined: combined),
              let plain = try? ChaChaPoly.open(box, using: key) else { return nil }
        var reader = TLVReader(plain)
        var messageID: Data?
        var content: Data?
        var senderID: Data?
        var signingKey: Data?
        var signature: Data?
        while true {
            switch reader.next() {
            case .end:
                guard let messageID, let content, let senderID, let signingKey, let signature,
                      senderID.count == 8, signingKey.count == 32, signature.count == 64,
                      let id = String(data: messageID, encoding: .utf8),
                      let text = String(data: content, encoding: .utf8),
                      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: signingKey) else { return nil }
                let signed = messageID + Data([0]) + content + senderID
                guard key.isValidSignature(signature, for: signed) else { return nil }
                return (id, text, senderID, signingKey)
            case .malformed:
                return nil
            case .entry(let tag, let value):
                switch tag {
                case 0x00: messageID = value
                case 0x01: content = value
                case 0x02: senderID = value
                case 0x03: signingKey = value
                case 0x04: signature = value
                default: break
                }
            }
        }
    }

    private static func append(_ tag: UInt8, _ value: Data, to data: inout Data) {
        data.append(tag)
        data.append(UInt8((value.count >> 8) & 0xFF))
        data.append(UInt8(value.count & 0xFF))
        data.append(value)
    }

    private static func unsigned(_ value: UInt64) -> Data {
        var big = value.bigEndian
        return withUnsafeBytes(of: &big) { Data($0) }
    }
}
