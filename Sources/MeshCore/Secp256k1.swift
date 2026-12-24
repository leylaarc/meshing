import CryptoKit
import Foundation
import Security

/// secp256k1 arithmetic for the legacy Cashu blind signature.
enum Secp256k1 {
    struct Scalar {
        var limbs: (UInt64, UInt64, UInt64, UInt64)

        static let zero = Scalar(limbs: (0, 0, 0, 0))
        static let one = Scalar(limbs: (1, 0, 0, 0))

        /// Group order n.
        static let order = Scalar(hex: "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141")

        init(limbs: (UInt64, UInt64, UInt64, UInt64)) {
            self.limbs = limbs
        }

        init(hex: String) {
            let bytes = Hex.decode(hex) ?? Data()
            self.init(bytes: bytes)
        }

        init(bytes: Data) {
            var padded = Data(repeating: 0, count: max(0, 32 - bytes.count))
            padded.append(bytes.suffix(32))
            let b = [UInt8](padded.suffix(32))
            func limb(_ start: Int) -> UInt64 {
                var value: UInt64 = 0
                for offset in 0..<8 {
                    value = (value << 8) | UInt64(b[start + offset])
                }
                return value
            }
            limbs = (limb(24), limb(16), limb(8), limb(0))
        }

        var data: Data {
            var bytes = [UInt8]()
            bytes.reserveCapacity(32)
            for limb in [limbs.3, limbs.2, limbs.1, limbs.0] {
                for shift in stride(from: 56, through: 0, by: -8) {
                    bytes.append(UInt8((limb >> shift) & 0xFF))
                }
            }
            return Data(bytes)
        }

        var isZero: Bool { limbs.0 == 0 && limbs.1 == 0 && limbs.2 == 0 && limbs.3 == 0 }

        static func < (lhs: Scalar, rhs: Scalar) -> Bool {
            if lhs.limbs.3 != rhs.limbs.3 { return lhs.limbs.3 < rhs.limbs.3 }
            if lhs.limbs.2 != rhs.limbs.2 { return lhs.limbs.2 < rhs.limbs.2 }
            if lhs.limbs.1 != rhs.limbs.1 { return lhs.limbs.1 < rhs.limbs.1 }
            return lhs.limbs.0 < rhs.limbs.0
        }
    }

    struct Field {
        var n: Scalar

        static let prime = Field(n: Scalar(hex: "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2F"))
        static let zero = Field(n: .zero)
        static let one = Field(n: .one)
        static let seven = Field(n: Scalar(limbs: (7, 0, 0, 0)))

        static let curveConstant = Scalar(limbs: ((UInt64(1) << 32) + 977, 0, 0, 0))

        static func + (lhs: Field, rhs: Field) -> Field {
            var (sum, carry) = Scalar.add(lhs.n, rhs.n)
            if carry > 0 {
                let added = Scalar.add(sum, Field.curveConstant)
                sum = added.0
            }
            if !(sum < Field.prime.n) {
                sum = Scalar.sub(sum, Field.prime.n).value
            }
            return Field(n: sum)
        }

        static func - (lhs: Field, rhs: Field) -> Field {
            if !(lhs.n < rhs.n) {
                return Field(n: Scalar.sub(lhs.n, rhs.n).value)
            }
            let (diff, _) = Scalar.sub(lhs.n, rhs.n)
            let (reduced, borrow) = Scalar.sub(diff, Field.curveConstant)
            if borrow == 0 { return Field(n: reduced) }
            let (wrapped, _) = Scalar.add(reduced, Field.prime.n)
            return Field(n: wrapped)
        }

        static prefix func - (value: Field) -> Field {
            if value.n.isZero { return value }
            return Field.prime - value
        }

        static func * (lhs: Field, rhs: Field) -> Field {
            Field(n: Scalar.reduce(Scalar.mul(lhs.n, rhs.n)))
        }

        func inverse() -> Field {
            Field(n: Scalar.modularInverse(n, modulo: Field.prime.n))
        }

        func square() -> Field { self * self }

        /// `p % 4 == 3`, so a square root is `value^((p + 1) / 4)`.
        func squareRoot() -> Field? {
            let root = pow(Field.prime.n.plusOneOverFour())
            guard (root * root).n.limbs == n.limbs else { return nil }
            return root
        }

        private func pow(_ exponent: Scalar) -> Field {
            var result = Field.one
            var base = self
            var exp = exponent
            while !exp.isZero {
                if exp.limbs.0 & 1 == 1 { result = result * base }
                base = base.square()
                exp = exp.shiftRightOne()
            }
            return result
        }
    }

    struct Point {
        var x: Field
        var y: Field
        var infinity: Bool

        static let infinity = Point(x: .zero, y: .zero, infinity: true)
        static let generator = Point(
            x: Field(n: Scalar(hex: "79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798")),
            y: Field(n: Scalar(hex: "483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8")),
            infinity: false
        )

        static func * (point: Point, scalar: Scalar) -> Point {
            var result = Point.infinity
            var base = point
            var exp = scalar
            while !exp.isZero {
                if exp.limbs.0 & 1 == 1 { result = result + base }
                base = base + base
                exp = exp.shiftRightOne()
            }
            return result
        }

        static func + (lhs: Point, rhs: Point) -> Point {
            if lhs.infinity { return rhs }
            if rhs.infinity { return lhs }
            if lhs.x.n.limbs == rhs.x.n.limbs {
                if lhs.y.n.limbs != rhs.y.n.limbs || lhs.y.n.isZero { return .infinity }
                let lambda = (lhs.x.square() * Field(n: Scalar(limbs: (3, 0, 0, 0)))) * (lhs.y + lhs.y).inverse()
                let x = lambda.square() - lhs.x - rhs.x
                let y = lambda * (lhs.x - x) - lhs.y
                return Point(x: x, y: y, infinity: false)
            }
            let lambda = (rhs.y - lhs.y) * (rhs.x - lhs.x).inverse()
            let x = lambda.square() - lhs.x - rhs.x
            let y = lambda * (lhs.x - x) - lhs.y
            return Point(x: x, y: y, infinity: false)
        }

        static func - (lhs: Point, rhs: Point) -> Point {
            lhs + Point(x: rhs.x, y: -rhs.y, infinity: rhs.infinity)
        }

        var compressed: Data {
            guard !infinity else { return Data() }
            var bytes = Data([y.n.limbs.0 & 1 == 0 ? 0x02 : 0x03])
            bytes.append(x.n.data)
            return bytes
        }

        static func decompress(_ data: Data) -> Point? {
            guard data.count == 33, data[0] == 0x02 || data[0] == 0x03 else { return nil }
            let x = Field(n: Scalar(bytes: Data(data.dropFirst())))
            let ySquared = x.square() * x + Field.seven
            guard var y = ySquared.squareRoot() else { return nil }
            let odd = y.n.limbs.0 & 1 == 1
            if odd != (data[0] == 0x03) { y = -y }
            let point = Point(x: x, y: y, infinity: false)
            let check = point.y.square()
            guard check.n.limbs == ySquared.n.limbs else { return nil }
            return point
        }
    }

    static func hashToCurve(_ secret: String) -> Point? {
        let domain = Data("Secp256k1_HashToCurve_Cashu_".utf8)
        let message = Data(secret.utf8)
        let prefix = Data(SHA256.hash(data: domain + message))
        for counter in 0..<65_536 {
            var mixed = prefix
            var little = UInt32(counter).littleEndian
            withUnsafeBytes(of: &little) { mixed.append(contentsOf: $0) }
            let digest = Data(SHA256.hash(data: mixed))
            if let point = Point.decompress(Data([0x02]) + digest) {
                return point
            }
        }
        return nil
    }

    static func randomScalar() -> Scalar {
        while true {
            var bytes = Data(count: 32)
            bytes.withUnsafeMutableBytes { raw in
                _ = SecRandomCopyBytes(kSecRandomDefault, 32, raw.baseAddress!)
            }
            let scalar = Scalar(bytes: bytes)
            if !scalar.isZero && scalar < Scalar.order { return scalar }
        }
    }
}

extension Secp256k1.Scalar {
    static func add(_ lhs: Secp256k1.Scalar, _ rhs: Secp256k1.Scalar) -> (Secp256k1.Scalar, UInt64) {
        var carry: UInt64 = 0
        func step(_ a: UInt64, _ b: UInt64) -> UInt64 {
            let (s1, c1) = a.addingReportingOverflow(b)
            let (s2, c2) = s1.addingReportingOverflow(carry)
            carry = (c1 ? 1 : 0) + (c2 ? 1 : 0)
            return s2
        }
        let value = Secp256k1.Scalar(limbs: (
            step(lhs.limbs.0, rhs.limbs.0),
            step(lhs.limbs.1, rhs.limbs.1),
            step(lhs.limbs.2, rhs.limbs.2),
            step(lhs.limbs.3, rhs.limbs.3)
        ))
        return (value, carry)
    }

    static func sub(_ lhs: Secp256k1.Scalar, _ rhs: Secp256k1.Scalar) -> (value: Secp256k1.Scalar, borrow: UInt64) {
        var borrow: UInt64 = 0
        func step(_ a: UInt64, _ b: UInt64) -> UInt64 {
            let (d1, b1) = a.subtractingReportingOverflow(b)
            let (d2, b2) = d1.subtractingReportingOverflow(borrow)
            borrow = (b1 ? 1 : 0) + (b2 ? 1 : 0)
            return d2
        }
        return (Secp256k1.Scalar(limbs: (
            step(lhs.limbs.0, rhs.limbs.0),
            step(lhs.limbs.1, rhs.limbs.1),
            step(lhs.limbs.2, rhs.limbs.2),
            step(lhs.limbs.3, rhs.limbs.3)
        )), borrow)
    }

    static func mul(_ lhs: Secp256k1.Scalar, _ rhs: Secp256k1.Scalar) -> [UInt64] {
        let left = [lhs.limbs.0, lhs.limbs.1, lhs.limbs.2, lhs.limbs.3]
        let right = [rhs.limbs.0, rhs.limbs.1, rhs.limbs.2, rhs.limbs.3]
        var result = [UInt64](repeating: 0, count: 8)
        for i in 0..<4 {
            var carry: UInt64 = 0
            for j in 0..<4 {
                let (high, low) = left[i].multipliedFullWidth(by: right[j])
                let index = i + j
                let (s1, c1) = result[index].addingReportingOverflow(low)
                let (s2, c2) = s1.addingReportingOverflow(carry)
                result[index] = s2
                carry = high &+ (c1 ? 1 : 0) &+ (c2 ? 1 : 0)
            }
            var index = i + 4
            while carry > 0 && index < result.count {
                let (sum, overflow) = result[index].addingReportingOverflow(carry)
                result[index] = sum
                carry = overflow ? 1 : 0
                index += 1
            }
        }
        return result
    }

    /// Reduces a 512-bit product modulo the field prime.
    static func reduce(_ wide: [UInt64]) -> Secp256k1.Scalar {
        var value = wide
        while value.count < 8 { value.append(0) }
        var low = Secp256k1.Scalar(limbs: (value[0], value[1], value[2], value[3]))
        let high = Secp256k1.Scalar(limbs: (value[4], value[5], value[6], value[7]))
        let folded = fold(low, high)
        low = folded.low
        if !folded.extra.isZero {
            let again = fold(low, folded.extra)
            low = again.low
            if !again.extra.isZero {
                low = fold(low, again.extra).low
            }
        }
        let prime = Secp256k1.Field.prime.n
        while !(low < prime) {
            low = sub(low, prime).value
        }
        return low
    }

    private static func fold(_ low: Secp256k1.Scalar, _ high: Secp256k1.Scalar) -> (low: Secp256k1.Scalar, extra: Secp256k1.Scalar) {
        let times977 = mulSmall(high, 977)
        let shifted = shiftLeft32(high)
        let first = addWide(times977, shifted)
        let second = addWide(first, (low, Secp256k1.Scalar.zero))
        return second
    }

    private static func mulSmall(_ value: Secp256k1.Scalar, _ factor: UInt64) -> (Secp256k1.Scalar, Secp256k1.Scalar) {
        let limbs = [value.limbs.0, value.limbs.1, value.limbs.2, value.limbs.3]
        var result = [UInt64](repeating: 0, count: 5)
        var carry: UInt64 = 0
        for index in 0..<4 {
            let (high, low) = limbs[index].multipliedFullWidth(by: factor)
            let (s1, c1) = low.addingReportingOverflow(carry)
            result[index] = s1
            carry = high &+ (c1 ? 1 : 0)
        }
        result[4] = carry
        return (
            Secp256k1.Scalar(limbs: (result[0], result[1], result[2], result[3])),
            Secp256k1.Scalar(limbs: (result[4], 0, 0, 0))
        )
    }

    private static func shiftLeft32(_ value: Secp256k1.Scalar) -> (Secp256k1.Scalar, Secp256k1.Scalar) {
        let limbs = [value.limbs.0, value.limbs.1, value.limbs.2, value.limbs.3, 0]
        var shifted = [UInt64](repeating: 0, count: 5)
        var previous: UInt64 = 0
        for index in 0..<5 {
            shifted[index] = (limbs[index] << 32) | previous
            previous = limbs[index] >> 32
        }
        return (
            Secp256k1.Scalar(limbs: (shifted[0], shifted[1], shifted[2], shifted[3])),
            Secp256k1.Scalar(limbs: (shifted[4], 0, 0, 0))
        )
    }

    private static func addWide(
        _ lhs: (Secp256k1.Scalar, Secp256k1.Scalar),
        _ rhs: (Secp256k1.Scalar, Secp256k1.Scalar)
    ) -> (low: Secp256k1.Scalar, extra: Secp256k1.Scalar) {
        let (low, carry) = add(lhs.0, rhs.0)
        var (extra, extraCarry) = add(lhs.1, rhs.1)
        if carry > 0 {
            let added = add(extra, Secp256k1.Scalar(limbs: (carry, 0, 0, 0)))
            extra = added.0
            extraCarry += added.1
        }
        if extraCarry > 0 {
            extra = add(extra, Secp256k1.Scalar(limbs: (0, extraCarry, 0, 0))).0
        }
        return (low, extra)
    }

    /// Inverse modulo an odd modulus. Point addition needs this once per add, so Fermat exponentiation is too slow on a phone.
    static func modularInverse(_ value: Secp256k1.Scalar, modulo: Secp256k1.Scalar) -> Secp256k1.Scalar {
        if value.isZero || modulo.isZero { return .zero }
        var a = value
        var b = modulo
        var x = Secp256k1.Scalar.one
        var y = Secp256k1.Scalar.zero
        while !a.isZero {
            if b.isZero { return .zero }
            while a.limbs.0 & 1 == 0 {
                a = a.shiftRightOne()
                x = shiftRightMod(x, modulo)
            }
            while b.limbs.0 & 1 == 0 {
                b = b.shiftRightOne()
                y = shiftRightMod(y, modulo)
            }
            if !(a < b) {
                a = sub(a, b).value
                x = subMod(x, y, modulo)
            } else {
                b = sub(b, a).value
                y = subMod(y, x, modulo)
            }
        }
        return y
    }

    private static func shiftRightMod(_ value: Secp256k1.Scalar, _ modulo: Secp256k1.Scalar) -> Secp256k1.Scalar {
        if value.limbs.0 & 1 == 0 {
            return value.shiftRightOne()
        }
        let (sum, carry) = add(value, modulo)
        let top = carry & 1
        return Secp256k1.Scalar(limbs: (
            (sum.limbs.0 >> 1) | (sum.limbs.1 << 63),
            (sum.limbs.1 >> 1) | (sum.limbs.2 << 63),
            (sum.limbs.2 >> 1) | (sum.limbs.3 << 63),
            (sum.limbs.3 >> 1) | (top << 63)
        ))
    }

    private static func subMod(
        _ lhs: Secp256k1.Scalar,
        _ rhs: Secp256k1.Scalar,
        _ modulo: Secp256k1.Scalar
    ) -> Secp256k1.Scalar {
        let (value, borrow) = sub(lhs, rhs)
        if borrow == 0 { return value }
        return add(value, modulo).0
    }

    func shiftRightOne() -> Secp256k1.Scalar {
        let l0 = limbs.0 >> 1 | (limbs.1 << 63)
        let l1 = limbs.1 >> 1 | (limbs.2 << 63)
        let l2 = limbs.2 >> 1 | (limbs.3 << 63)
        let l3 = limbs.3 >> 1
        return Secp256k1.Scalar(limbs: (l0, l1, l2, l3))
    }

    func limbsMinusOne() -> Secp256k1.Scalar {
        Secp256k1.Scalar.sub(self, .one).value
    }

    func plusOneOverFour() -> Secp256k1.Scalar {
        let plus = Secp256k1.Scalar.add(self, .one).0
        return Secp256k1.Scalar(limbs: (plus.limbs.0 >> 2 | (plus.limbs.1 << 62), plus.limbs.1 >> 2 | (plus.limbs.2 << 62), plus.limbs.2 >> 2 | (plus.limbs.3 << 62), plus.limbs.3 >> 2))
    }
}
