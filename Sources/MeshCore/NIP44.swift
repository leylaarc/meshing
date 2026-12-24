import CryptoKit
import Foundation

/// NIP-44 version 2, the encryption inside a Nostr gift wrap.
enum NIP44 {
    static func conversationKey(secret: Data, publicKey: Data) -> Data? {
        guard let scalar = Schnorr.secretScalar(secret), let point = Schnorr.lift(publicKey) else { return nil }
        let shared = point * scalar
        guard !shared.infinity else { return nil }
        let code = HMAC<SHA256>.authenticationCode(
            for: shared.x.n.data,
            using: SymmetricKey(data: Data("nip44-v2".utf8))
        )
        return Data(code)
    }

    static func encrypt(plaintext: String, conversationKey: Data, nonce: Data) -> String? {
        guard conversationKey.count == 32, nonce.count == 32,
              let keys = messageKeys(conversationKey: conversationKey, nonce: nonce),
              let padded = pad(plaintext) else { return nil }
        let ciphertext = ChaCha20.xor(key: keys.cipher, nonce: keys.nonce, input: padded)
        let mac = hmac(key: keys.mac, nonce: nonce, ciphertext: ciphertext)
        return (Data([2]) + nonce + ciphertext + mac).base64EncodedString()
    }

    static func decrypt(payload: String, conversationKey: Data) -> String? {
        guard conversationKey.count == 32, payload.count >= 132, !payload.hasPrefix("#"),
              let data = Data(base64Encoded: payload), data.count >= 99, data[0] == 2 else { return nil }
        let nonce = data.subdata(in: 1..<33)
        let ciphertext = data.subdata(in: 33..<(data.count - 32))
        let mac = data.suffix(32)
        guard let keys = messageKeys(conversationKey: conversationKey, nonce: nonce) else { return nil }
        let calculated = hmac(key: keys.mac, nonce: nonce, ciphertext: ciphertext)
        guard constantTimeEqual(Data(mac), calculated) else { return nil }
        let padded = ChaCha20.xor(key: keys.cipher, nonce: keys.nonce, input: ciphertext)
        return unpad(padded)
    }

    static func paddedLength(for plaintextLength: Int) -> Int {
        if plaintextLength <= 32 { return 32 }
        var nextPower = 1
        while nextPower < plaintextLength { nextPower <<= 1 }
        let chunk = nextPower <= 256 ? 32 : nextPower / 8
        return chunk * (((plaintextLength - 1) / chunk) + 1)
    }

    private struct MessageKeys {
        var cipher: Data
        var nonce: Data
        var mac: Data
    }

    private static func messageKeys(conversationKey: Data, nonce: Data) -> MessageKeys? {
        guard conversationKey.count == 32, nonce.count == 32 else { return nil }
        let expanded = hkdfExpand(prk: conversationKey, info: nonce, length: 76)
        return MessageKeys(
            cipher: expanded.subdata(in: 0..<32),
            nonce: expanded.subdata(in: 32..<44),
            mac: expanded.subdata(in: 44..<76)
        )
    }

    private static func pad(_ plaintext: String) -> Data? {
        let body = Data(plaintext.utf8)
        guard body.count >= 1, body.count <= 65_535 else { return nil }
        let target = paddedLength(for: body.count)
        var out = Data()
        out.append(UInt8((body.count >> 8) & 0xFF))
        out.append(UInt8(body.count & 0xFF))
        out.append(body)
        if target > body.count {
            out.append(Data(count: target - body.count))
        }
        return out
    }

    private static func unpad(_ padded: Data) -> String? {
        guard padded.count >= 2 else { return nil }
        let length = Int(padded[0]) << 8 | Int(padded[1])
        let prefix = 2
        guard length >= 1, length <= 65_535, padded.count >= prefix + length else { return nil }
        let body = padded.subdata(in: prefix..<(prefix + length))
        guard padded.count == prefix + paddedLength(for: length) else { return nil }
        let tail = padded.subdata(in: (prefix + length)..<padded.count)
        guard tail.allSatisfy({ $0 == 0 }) else { return nil }
        return String(data: body, encoding: .utf8)
    }

    private static func hkdfExpand(prk: Data, info: Data, length: Int) -> Data {
        var previous = Data()
        var output = Data()
        var counter: UInt8 = 1
        while output.count < length {
            var mac = HMAC<SHA256>(key: SymmetricKey(data: prk))
            mac.update(data: previous)
            mac.update(data: info)
            mac.update(data: Data([counter]))
            previous = Data(mac.finalize())
            output.append(previous)
            counter &+= 1
        }
        return Data(output.prefix(length))
    }

    private static func hmac(key: Data, nonce: Data, ciphertext: Data) -> Data {
        var mac = HMAC<SHA256>(key: SymmetricKey(data: key))
        mac.update(data: nonce)
        mac.update(data: ciphertext)
        return Data(mac.finalize())
    }

    private static func constantTimeEqual(_ left: Data, _ right: Data) -> Bool {
        guard left.count == right.count else { return false }
        var diff: UInt8 = 0
        for (lhs, rhs) in zip(left, right) { diff |= lhs ^ rhs }
        return diff == 0
    }
}

/// IETF ChaCha20 with a 12-byte nonce and the counter starting at zero.
enum ChaCha20 {
    static func xor(key: Data, nonce: Data, input: Data) -> Data {
        precondition(key.count == 32 && nonce.count == 12)
        let source = [UInt8](input)
        var output = Data()
        output.reserveCapacity(source.count)
        var offset = 0
        var counter: UInt32 = 0
        while offset < source.count {
            let stream = block(key: [UInt8](key), nonce: [UInt8](nonce), counter: counter)
            counter &+= 1
            let count = min(64, source.count - offset)
            for index in 0..<count {
                output.append(source[offset + index] ^ stream[index])
            }
            offset += count
        }
        return output
    }

    private static func block(key: [UInt8], nonce: [UInt8], counter: UInt32) -> [UInt8] {
        var state: [UInt32] = [
            0x61707865, 0x3320646e, 0x79622d32, 0x6b206574,
            load(key, 0), load(key, 4), load(key, 8), load(key, 12),
            load(key, 16), load(key, 20), load(key, 24), load(key, 28),
            counter, load(nonce, 0), load(nonce, 4), load(nonce, 8)
        ]
        let original = state
        for _ in 0..<10 {
            quarter(&state, 0, 4, 8, 12)
            quarter(&state, 1, 5, 9, 13)
            quarter(&state, 2, 6, 10, 14)
            quarter(&state, 3, 7, 11, 15)
            quarter(&state, 0, 5, 10, 15)
            quarter(&state, 1, 6, 11, 12)
            quarter(&state, 2, 7, 8, 13)
            quarter(&state, 3, 4, 9, 14)
        }
        var out: [UInt8] = []
        out.reserveCapacity(64)
        for index in 0..<16 {
            store(original[index] &+ state[index], into: &out)
        }
        return out
    }

    private static func quarter(_ state: inout [UInt32], _ a: Int, _ b: Int, _ c: Int, _ d: Int) {
        state[a] = state[a] &+ state[b]
        state[d] ^= state[a]
        state[d] = (state[d] << 16) | (state[d] >> 16)
        state[c] = state[c] &+ state[d]
        state[b] ^= state[c]
        state[b] = (state[b] << 12) | (state[b] >> 20)
        state[a] = state[a] &+ state[b]
        state[d] ^= state[a]
        state[d] = (state[d] << 8) | (state[d] >> 24)
        state[c] = state[c] &+ state[d]
        state[b] ^= state[c]
        state[b] = (state[b] << 7) | (state[b] >> 25)
    }

    private static func load(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func store(_ value: UInt32, into bytes: inout [UInt8]) {
        bytes.append(UInt8(value & 0xFF))
        bytes.append(UInt8((value >> 8) & 0xFF))
        bytes.append(UInt8((value >> 16) & 0xFF))
        bytes.append(UInt8((value >> 24) & 0xFF))
    }
}
