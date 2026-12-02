import CryptoKit
import Foundation

enum NoiseRole {
    case initiator
    case responder
}

enum NoiseHandshakeError: Error {
    case invalidState
    case invalidMessage
    case authenticationFailure
}

/// Noise_XX_25519_ChaChaPoly_SHA256.
///
/// Transport messages prefix a 4-byte big-endian nonce, matching BitChat's extracted-nonce sessions.
final class NoiseSessionBox {
    /// First Noise XX message: a 32-byte ephemeral key and an empty payload.
    static let helloByteCount = 32

    private let role: NoiseRole
    private var handshake: Handshake?
    private var sendCipher: Cipher?
    private var receiveCipher: Cipher?
    private(set) var isEstablished = false
    private(set) var remoteStaticKey: Data?

    init(role: NoiseRole, localStatic: Curve25519.KeyAgreement.PrivateKey) {
        self.role = role
        handshake = Handshake(role: role, localStatic: localStatic)
    }

    func start() throws -> Data {
        guard role == .initiator, let handshake, !isEstablished else { throw NoiseHandshakeError.invalidState }
        return try handshake.writeMessage()
    }

    func read(_ message: Data) throws -> Data? {
        guard let handshake, !isEstablished else { throw NoiseHandshakeError.invalidState }
        _ = try handshake.readMessage(message)
        if handshake.isComplete {
            let (send, receive) = try handshake.split()
            sendCipher = send
            receiveCipher = receive
            remoteStaticKey = handshake.remoteStatic
            isEstablished = true
            self.handshake = nil
            return nil
        }
        let response = try handshake.writeMessage()
        if handshake.isComplete {
            let (send, receive) = try handshake.split()
            sendCipher = send
            receiveCipher = receive
            remoteStaticKey = handshake.remoteStatic
            isEstablished = true
            self.handshake = nil
        }
        return response
    }

    func encrypt(_ plaintext: Data) throws -> Data {
        guard let sendCipher, isEstablished else { throw NoiseHandshakeError.invalidState }
        return try sendCipher.encrypt(plaintext, prefixNonce: true)
    }

    func decrypt(_ ciphertext: Data) throws -> Data {
        guard let receiveCipher, isEstablished else { throw NoiseHandshakeError.invalidState }
        return try receiveCipher.decrypt(ciphertext, nonceIsPrefixed: true)
    }
}

private final class Cipher {
    private var key: SymmetricKey?
    private var nonce: UInt64 = 0
    private var seen: Set<UInt64> = []
    private var highest: UInt64 = 0

    init(key: SymmetricKey) {
        self.key = key
    }

    func encrypt(_ plaintext: Data, associatedData: Data = Data(), prefixNonce: Bool) throws -> Data {
        guard let key else { throw NoiseHandshakeError.invalidState }
        let current = nonce
        guard current <= UInt64(UInt32.max) else { throw NoiseHandshakeError.invalidState }
        let box = try ChaChaPoly.seal(
            plaintext,
            using: key,
            nonce: try Self.chachaNonce(current),
            authenticating: associatedData
        )
        nonce += 1
        var out = Data()
        if prefixNonce {
            var big = UInt32(current).bigEndian
            withUnsafeBytes(of: &big) { out.append(contentsOf: $0) }
        }
        out.append(box.ciphertext)
        out.append(box.tag)
        return out
    }

    func decrypt(_ combined: Data, associatedData: Data = Data(), nonceIsPrefixed: Bool) throws -> Data {
        guard let key else { throw NoiseHandshakeError.invalidState }
        let ciphertext: Data
        let value: UInt64
        if nonceIsPrefixed {
            guard combined.count >= 4 + 16 else { throw NoiseHandshakeError.invalidMessage }
            let prefix = combined.prefix(4)
            value = prefix.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            if seen.contains(value) { throw NoiseHandshakeError.authenticationFailure }
            if highest >= 1024 && value + 1024 < highest { throw NoiseHandshakeError.authenticationFailure }
            ciphertext = Data(combined.dropFirst(4))
        } else {
            guard combined.count >= 16 else { throw NoiseHandshakeError.invalidMessage }
            value = nonce
            ciphertext = combined
        }
        let tag = ciphertext.suffix(16)
        let body = ciphertext.prefix(ciphertext.count - 16)
        let box = try ChaChaPoly.SealedBox(nonce: Self.chachaNonce(value), ciphertext: body, tag: tag)
        let plain = try ChaChaPoly.open(box, using: key, authenticating: associatedData)
        if nonceIsPrefixed {
            seen.insert(value)
            if seen.count > 1024, let oldest = seen.min() { seen.remove(oldest) }
            if value > highest { highest = value }
        }
        nonce += 1
        return plain
    }

    private static func chachaNonce(_ value: UInt64) throws -> ChaChaPoly.Nonce {
        var bytes = [UInt8](repeating: 0, count: 12)
        let low = UInt32(truncatingIfNeeded: value).littleEndian
        let high = UInt32(truncatingIfNeeded: value >> 32).littleEndian
        withUnsafeBytes(of: low) { raw in
            for index in 0..<4 { bytes[4 + index] = raw[index] }
        }
        withUnsafeBytes(of: high) { raw in
            for index in 0..<4 { bytes[8 + index] = raw[index] }
        }
        return try ChaChaPoly.Nonce(data: Data(bytes))
    }
}

private final class SymmetricState {
    private var cipher = Cipher(key: SymmetricKey(data: Data(repeating: 0, count: 32)))
    private var hasKey = false
    private var chaining: Data
    private var hash: Data

    init(protocolName: String) {
        let name = Data(protocolName.utf8)
        if name.count <= 32 {
            hash = name + Data(repeating: 0, count: 32 - name.count)
        } else {
            hash = Data(SHA256.hash(data: name))
        }
        chaining = hash
    }

    func mixHash(_ data: Data) {
        var hasher = SHA256()
        hasher.update(data: hash)
        hasher.update(data: data)
        hash = Data(hasher.finalize())
    }

    func mixKey(_ input: Data) {
        let output = hkdf(input, outputs: 2)
        chaining = output[0]
        cipher = Cipher(key: SymmetricKey(data: output[1]))
        hasKey = true
    }

    func encryptAndHash(_ plaintext: Data) throws -> Data {
        if hasKey {
            let ciphertext = try cipher.encrypt(plaintext, associatedData: hash, prefixNonce: false)
            mixHash(ciphertext)
            return ciphertext
        }
        mixHash(plaintext)
        return plaintext
    }

    func decryptAndHash(_ ciphertext: Data) throws -> Data {
        if hasKey {
            let plaintext = try cipher.decrypt(ciphertext, associatedData: hash, nonceIsPrefixed: false)
            mixHash(ciphertext)
            return plaintext
        }
        mixHash(ciphertext)
        return ciphertext
    }

    func split() -> (Cipher, Cipher) {
        let output = hkdf(Data(), outputs: 2)
        return (
            Cipher(key: SymmetricKey(data: output[0])),
            Cipher(key: SymmetricKey(data: output[1]))
        )
    }

    private func hkdf(_ input: Data, outputs: Int) -> [Data] {
        let extracted = Data(HMAC<SHA256>.authenticationCode(for: input, using: SymmetricKey(data: chaining)))
        var result: [Data] = []
        var previous = Data()
        for index in 1...outputs {
            previous = Data(HMAC<SHA256>.authenticationCode(
                for: previous + Data([UInt8(index)]),
                using: SymmetricKey(data: extracted)
            ))
            result.append(previous)
        }
        return result
    }
}

private final class Handshake {
    private let role: NoiseRole
    private let localStatic: Curve25519.KeyAgreement.PrivateKey
    private var localEphemeral: Curve25519.KeyAgreement.PrivateKey?
    private var remoteEphemeral: Curve25519.KeyAgreement.PublicKey?
    private(set) var remoteStatic: Data?
    private var remoteStaticKey: Curve25519.KeyAgreement.PublicKey?
    private let symmetric: SymmetricState
    private var step = 0

    init(role: NoiseRole, localStatic: Curve25519.KeyAgreement.PrivateKey) {
        self.role = role
        self.localStatic = localStatic
        symmetric = SymmetricState(protocolName: "Noise_XX_25519_ChaChaPoly_SHA256")
        symmetric.mixHash(Data())
    }

    var isComplete: Bool { step >= 3 }

    func writeMessage() throws -> Data {
        var message = Data()
        switch (role, step) {
        case (.initiator, 0):
            try writeEphemeral(into: &message)
        case (.responder, 1):
            try writeEphemeral(into: &message)
            try mix(localEphemeral, remoteEphemeral)
            try writeStatic(into: &message)
            try mix(localStatic, remoteEphemeral)
        case (.initiator, 2):
            try writeStatic(into: &message)
            try mix(localStatic, remoteEphemeral)
        default:
            throw NoiseHandshakeError.invalidState
        }
        message.append(try symmetric.encryptAndHash(Data()))
        step += 1
        return message
    }

    func readMessage(_ message: Data) throws {
        var buffer = message
        switch (role, step) {
        case (.responder, 0):
            try readEphemeral(from: &buffer)
        case (.initiator, 1):
            try readEphemeral(from: &buffer)
            try mix(localEphemeral, remoteEphemeral)
            try readStatic(from: &buffer)
            try mix(localEphemeral, remoteStaticKey)
        case (.responder, 2):
            try readStatic(from: &buffer)
            try mix(localEphemeral, remoteStaticKey)
        default:
            throw NoiseHandshakeError.invalidState
        }
        _ = try symmetric.decryptAndHash(buffer)
        step += 1
    }

    func split() throws -> (Cipher, Cipher) {
        guard isComplete else { throw NoiseHandshakeError.invalidState }
        let (first, second) = symmetric.split()
        return role == .initiator ? (first, second) : (second, first)
    }

    private func writeEphemeral(into message: inout Data) throws {
        let key = Curve25519.KeyAgreement.PrivateKey()
        localEphemeral = key
        let raw = key.publicKey.rawRepresentation
        message.append(raw)
        symmetric.mixHash(raw)
    }

    private func readEphemeral(from buffer: inout Data) throws {
        guard buffer.count >= 32 else { throw NoiseHandshakeError.invalidMessage }
        let raw = Data(buffer.prefix(32))
        buffer = Data(buffer.dropFirst(32))
        remoteEphemeral = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw)
        symmetric.mixHash(raw)
    }

    private func writeStatic(into message: inout Data) throws {
        let encrypted = try symmetric.encryptAndHash(localStatic.publicKey.rawRepresentation)
        message.append(encrypted)
    }

    private func readStatic(from buffer: inout Data) throws {
        let length = 48
        guard buffer.count >= length else { throw NoiseHandshakeError.invalidMessage }
        let encrypted = Data(buffer.prefix(length))
        buffer = Data(buffer.dropFirst(length))
        let raw = try symmetric.decryptAndHash(encrypted)
        remoteStaticKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw)
        remoteStatic = raw
    }

    private func mix(_ local: Curve25519.KeyAgreement.PrivateKey?, _ remote: Curve25519.KeyAgreement.PublicKey?) throws {
        guard let local, let remote else { throw NoiseHandshakeError.invalidState }
        let shared = try local.sharedSecretFromKeyAgreement(with: remote)
        let bytes = shared.withUnsafeBytes { Data($0) }
        symmetric.mixKey(bytes)
    }
}
