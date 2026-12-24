import CryptoKit
import Foundation

/// BIP-340 Schnorr signatures on the secp256k1 arithmetic already used for Cashu.
/// Nostr event ids are signed with this, not with the Noise key.
enum Schnorr {
    static func publicKey(for secret: Data) -> Data? {
        guard let scalar = secretScalar(secret) else { return nil }
        let point = Secp256k1.Point.generator * scalar
        guard !point.infinity else { return nil }
        return point.x.n.data
    }

    static func sign(message: Data, secret: Data, aux: Data) -> Data? {
        guard aux.count == 32, let d0 = secretScalar(secret) else { return nil }
        let point = Secp256k1.Point.generator * d0
        guard !point.infinity else { return nil }
        let d = point.y.n.limbs.0 & 1 == 0 ? d0 : Order.subtractFromOrder(d0)
        let px = point.x.n.data
        let tweak = xor(d.data, taggedHash("BIP0340/aux", aux))
        let nonceHash = taggedHash("BIP0340/nonce", tweak + px + message)
        let k0 = Order.reduce(nonceHash)
        guard !k0.isZero else { return nil }
        let noncePoint = Secp256k1.Point.generator * k0
        guard !noncePoint.infinity else { return nil }
        let k = noncePoint.y.n.limbs.0 & 1 == 0 ? k0 : Order.subtractFromOrder(k0)
        let rx = noncePoint.x.n.data
        let challenge = Order.reduce(taggedHash("BIP0340/challenge", rx + px + message))
        return rx + Order.add(k, Order.multiply(challenge, d)).data
    }

    static func verify(message: Data, publicKey: Data, signature: Data) -> Bool {
        guard publicKey.count == 32, signature.count == 64 else { return false }
        let rBytes = Data(signature.prefix(32))
        let sBytes = Data(signature.suffix(32))
        guard lessThan(rBytes, fieldPrime), lessThan(sBytes, orderHex) else { return false }
        guard let point = lift(publicKey) else { return false }
        let challenge = Order.reduce(taggedHash("BIP0340/challenge", rBytes + publicKey + message))
        let s = Secp256k1.Scalar(bytes: sBytes)
        let nonce = Secp256k1.Point.generator * s - point * challenge
        guard !nonce.infinity, nonce.y.n.limbs.0 & 1 == 0 else { return false }
        return nonce.x.n.data == rBytes
    }

    static func lift(_ publicKey: Data) -> Secp256k1.Point? {
        guard publicKey.count == 32, lessThan(publicKey, fieldPrime) else { return nil }
        return Secp256k1.Point.decompress(Data([0x02]) + publicKey)
    }

    static func secretScalar(_ secret: Data) -> Secp256k1.Scalar? {
        guard secret.count == 32, !lessThan(orderHex, secret), secret != Data(count: 32) else { return nil }
        let scalar = Secp256k1.Scalar(bytes: secret)
        guard !scalar.isZero, scalar < Secp256k1.Scalar.order else { return nil }
        return scalar
    }

    private static let fieldPrime = Hex.decode("FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2F")!
    private static let orderHex = Hex.decode("FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141")!

    static func taggedHash(_ tag: String, _ message: Data) -> Data {
        let tagHash = Data(SHA256.hash(data: Data(tag.utf8)))
        return Data(SHA256.hash(data: tagHash + tagHash + message))
    }

    private static func xor(_ left: Data, _ right: Data) -> Data {
        Data(zip(left, right).map { $0 ^ $1 })
    }

    private static func lessThan(_ left: Data, _ right: Data) -> Bool {
        guard left.count == right.count else { return left.count < right.count }
        for (lhs, rhs) in zip(left, right) {
            if lhs != rhs { return lhs < rhs }
        }
        return false
    }
}

/// Arithmetic modulo the secp256k1 group order. Field reduction is a different prime.
private enum Order {
    static func reduce(_ hash: Data) -> Secp256k1.Scalar {
        let raw = Secp256k1.Scalar(bytes: hash)
        if raw < Secp256k1.Scalar.order { return raw }
        return Secp256k1.Scalar.sub(raw, Secp256k1.Scalar.order).value
    }

    static func add(_ lhs: Secp256k1.Scalar, _ rhs: Secp256k1.Scalar) -> Secp256k1.Scalar {
        let (sum, carry) = Secp256k1.Scalar.add(lhs, rhs)
        var value = sum
        if carry > 0 {
            let folded = Secp256k1.Scalar.add(value, two256MinusOrder)
            value = folded.0
            if folded.1 > 0 {
                value = Secp256k1.Scalar.add(value, two256MinusOrder).0
            }
        }
        if !(value < Secp256k1.Scalar.order) {
            value = Secp256k1.Scalar.sub(value, Secp256k1.Scalar.order).value
        }
        return value
    }

    static func multiply(_ lhs: Secp256k1.Scalar, _ rhs: Secp256k1.Scalar) -> Secp256k1.Scalar {
        mod(Secp256k1.Scalar.mul(lhs, rhs))
    }

    static func subtractFromOrder(_ value: Secp256k1.Scalar) -> Secp256k1.Scalar {
        Secp256k1.Scalar.sub(Secp256k1.Scalar.order, value).value
    }

    private static let two256MinusOrder: Secp256k1.Scalar = {
        let order = Secp256k1.Scalar.order
        let inverted = Secp256k1.Scalar(limbs: (~order.limbs.0, ~order.limbs.1, ~order.limbs.2, ~order.limbs.3))
        return Secp256k1.Scalar.add(inverted, .one).0
    }()

    private static func mod(_ wide: [UInt64]) -> Secp256k1.Scalar {
        var acc = Secp256k1.Scalar.zero
        guard !wide.isEmpty else { return acc }
        let lastBit = wide.count * 64 - 1
        for bit in stride(from: lastBit, through: 0, by: -1) {
            acc = doubled(acc)
            if (wide[bit / 64] >> (bit % 64)) & 1 == 1 {
                acc = add(acc, .one)
            }
        }
        return acc
    }

    private static func doubled(_ value: Secp256k1.Scalar) -> Secp256k1.Scalar {
        let low = value.limbs.0 << 1
        let mid = value.limbs.1 << 1 | value.limbs.0 >> 63
        let high = value.limbs.2 << 1 | value.limbs.1 >> 63
        let top = value.limbs.3 << 1 | value.limbs.2 >> 63
        let carry = value.limbs.3 >> 63
        var shifted = Secp256k1.Scalar(limbs: (low, mid, high, top))
        if carry > 0 {
            let folded = Secp256k1.Scalar.add(shifted, two256MinusOrder)
            shifted = folded.0
            if folded.1 > 0 {
                shifted = Secp256k1.Scalar.add(shifted, two256MinusOrder).0
            }
        }
        if !(shifted < Secp256k1.Scalar.order) {
            shifted = Secp256k1.Scalar.sub(shifted, Secp256k1.Scalar.order).value
        }
        return shifted
    }
}
