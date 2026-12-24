import Compression
import Foundation

/// BitChat v1/v2 frame codec.
///
/// Header, then sender id, optional recipient, optional v2 route, payload, optional 64-byte signature.
/// Multi-byte integers are big-endian. PKCS#7 padding, when requested, is applied to the whole frame
/// and is not counted in the payload length. Noise handshake and noise encrypted frames are padded.
/// Announces, fragments, and other control frames are not.
enum WireType {
    static let announce: UInt8 = 0x01
    static let leave: UInt8 = 0x03
    /// Store-and-forward envelope. A Bitle node keeps one of these when it is addressed to that node.
    static let courier: UInt8 = 0x04
    static let noiseHandshake: UInt8 = 0x10
    static let noiseEncrypted: UInt8 = 0x11
    static let fragment: UInt8 = 0x20
    static let requestSync: UInt8 = 0x21

    static func padsFrame(_ type: UInt8) -> Bool {
        type == noiseHandshake || type == noiseEncrypted
    }
}

enum NoiseContentType: UInt8 {
    /// BitChat private chat TLV. Relays and BitChat clients both understand this.
    case privateMessage = 0x01
    case readReceipt = 0x02
    case delivered = 0x03
    /// Meshing payment carried inside an existing encrypted packet.
    /// BitChat has no case for this value, so a BitChat recipient drops it after decrypt.
    /// BitChat relays still forward the outer noiseEncrypted frame.
    case payment = 0x30
    /// A group note. Each member gets their own encrypted copy. Relays still only see the outer frame.
    case groupNote = 0x31
    /// Id of a payment whose signed payload a wallet has accepted. No payload is included.
    case paymentReceipt = 0x32
}

struct MeshPacket: Equatable {
    var version: UInt8 = 1
    var type: UInt8
    var senderID: Data
    var recipientID: Data?
    var timestamp: UInt64
    var payload: Data
    var signature: Data?
    var ttl: UInt8
    var route: [Data]?
    var isRSR: Bool = false

    func signingBytes() -> Data? {
        var unsigned = self
        unsigned.signature = nil
        unsigned.ttl = 0
        unsigned.isRSR = false
        return BinaryProtocol.encode(unsigned, padding: true)
    }
}

enum BinaryProtocol {
    static let headerV1 = 14
    static let headerV2 = 16
    static let idSize = 8
    static let signatureSize = 64

    struct Flags {
        static let hasRecipient: UInt8 = 0x01
        static let hasSignature: UInt8 = 0x02
        static let isCompressed: UInt8 = 0x04
        static let hasRoute: UInt8 = 0x08
        static let isRSR: UInt8 = 0x10
    }

    /// BitChat `MessagePadding` blocks. The signed bytes pick the smallest block that
    /// fits the packet plus 16 bytes of overhead. A pad longer than 255 is left off,
    /// which is what a Bitle node rebuilds when it checks an announce or a courier deposit.
    static let blockSizes = [256, 512, 1024, 2048]

    static func encode(_ packet: MeshPacket, padding: Bool) -> Data? {
        guard packet.version == 1 || packet.version == 2 else { return nil }
        let payload = packet.payload
        guard payload.count <= maxPayload(for: packet.type) else { return nil }

        var flags: UInt8 = 0
        if packet.recipientID != nil { flags |= Flags.hasRecipient }
        if packet.signature != nil { flags |= Flags.hasSignature }
        let route = packet.version >= 2 ? (packet.route ?? []) : []
        if !route.isEmpty { flags |= Flags.hasRoute }
        if packet.isRSR { flags |= Flags.isRSR }
        if !route.isEmpty && route.count > 255 { return nil }

        var data = Data()
        data.append(packet.version)
        data.append(packet.type)
        data.append(packet.ttl)
        appendBE(packet.timestamp, to: &data)
        data.append(flags)
        if packet.version == 2 {
            appendBE(UInt32(payload.count), to: &data)
        } else {
            guard payload.count <= Int(UInt16.max) else { return nil }
            appendBE(UInt16(payload.count), to: &data)
        }
        data.append(fixed(packet.senderID, length: idSize))
        if let recipientID = packet.recipientID {
            data.append(fixed(recipientID, length: idSize))
        }
        if !route.isEmpty {
            data.append(UInt8(route.count))
            for hop in route {
                data.append(fixed(hop, length: idSize))
            }
        }
        data.append(payload)
        if let signature = packet.signature {
            guard signature.count == signatureSize else { return nil }
            data.append(signature)
        }
        if padding {
            padInPlace(&data)
        }
        return data
    }

    static func decode(_ data: Data) -> MeshPacket? {
        if let packet = decodeCore(data, validCount: data.count) {
            return packet
        }
        guard let unpadded = unpaddedCount(data) else { return nil }
        return decodeCore(data, validCount: unpadded)
    }

    static func padInPlace(_ data: inout Data) {
        let target = optimalBlockSize(for: data.count)
        let needed = target - data.count
        guard needed > 0, needed <= 255 else { return }
        data.append(Data(repeating: UInt8(needed), count: needed))
    }

    static func optimalBlockSize(for size: Int) -> Int {
        for block in blockSizes where size + 16 <= block {
            return block
        }
        return size
    }

    private static func unpaddedCount(_ data: Data) -> Int? {
        guard let last = data.last else { return nil }
        let paddingLength = Int(last)
        guard paddingLength > 0, paddingLength <= data.count else { return nil }
        let start = data.count - paddingLength
        for byte in data[start...] where byte != last {
            return nil
        }
        return start
    }

    private static func decodeCore(_ raw: Data, validCount: Int) -> MeshPacket? {
        guard validCount >= headerV1 + idSize, validCount <= raw.count else { return nil }
        let bytes = [UInt8](raw.prefix(validCount))
        let version = bytes[0]
        guard version == 1 || version == 2 else { return nil }
        let headerSize = version == 2 ? headerV2 : headerV1
        guard validCount >= headerSize + idSize else { return nil }

        let type = bytes[1]
        let ttl = bytes[2]
        guard let timestamp = readUInt64(bytes, offset: 3) else { return nil }
        let flags = bytes[11]
        let hasRecipient = flags & Flags.hasRecipient != 0
        let hasSignature = flags & Flags.hasSignature != 0
        let isCompressed = flags & Flags.isCompressed != 0
        let hasRoute = version >= 2 && (flags & Flags.hasRoute != 0)
        let isRSR = flags & Flags.isRSR != 0

        let payloadLength: Int
        var offset: Int
        if version == 2 {
            guard let length = readUInt32(bytes, offset: 12) else { return nil }
            payloadLength = Int(length)
            offset = 16
        } else {
            guard let length = readUInt16(bytes, offset: 12) else { return nil }
            payloadLength = Int(length)
            offset = 14
        }
        guard payloadLength >= 0 else { return nil }

        guard offset + idSize <= validCount else { return nil }
        let senderID = Data(bytes[offset..<(offset + idSize)])
        offset += idSize

        var recipientID: Data?
        if hasRecipient {
            guard offset + idSize <= validCount else { return nil }
            recipientID = Data(bytes[offset..<(offset + idSize)])
            offset += idSize
        }

        var route: [Data]?
        if hasRoute {
            guard offset < validCount else { return nil }
            let routeCount = Int(bytes[offset])
            offset += 1
            if routeCount > 0 {
                guard offset + routeCount * idSize <= validCount else { return nil }
                var hops: [Data] = []
                for _ in 0..<routeCount {
                    hops.append(Data(bytes[offset..<(offset + idSize)]))
                    offset += idSize
                }
                route = hops
            }
        }

        let payload: Data
        if isCompressed {
            let lengthField = version == 2 ? 4 : 2
            guard payloadLength >= lengthField, offset + payloadLength <= validCount else { return nil }
            let originalSize: Int
            if version == 2 {
                guard let size = readUInt32(bytes, offset: offset) else { return nil }
                originalSize = Int(size)
                offset += 4
            } else {
                guard let size = readUInt16(bytes, offset: offset) else { return nil }
                originalSize = Int(size)
                offset += 2
            }
            let compressedSize = payloadLength - lengthField
            guard originalSize > 0,
                  originalSize <= maxPayload(for: type),
                  compressedSize > 0,
                  originalSize <= compressedSize * 1032,
                  offset + compressedSize <= validCount else { return nil }
            guard let inflated = inflate(Data(bytes[offset..<(offset + compressedSize)]), originalSize: originalSize) else {
                return nil
            }
            payload = inflated
            offset += compressedSize
        } else {
            guard payloadLength <= maxPayload(for: type), offset + payloadLength <= validCount else { return nil }
            payload = Data(bytes[offset..<(offset + payloadLength)])
            offset += payloadLength
        }

        var signature: Data?
        if hasSignature {
            guard offset + signatureSize <= validCount else { return nil }
            signature = Data(bytes[offset..<(offset + signatureSize)])
            offset += signatureSize
        }
        guard offset <= validCount else { return nil }

        return MeshPacket(
            version: version,
            type: type,
            senderID: senderID,
            recipientID: recipientID,
            timestamp: timestamp,
            payload: payload,
            signature: signature,
            ttl: ttl,
            route: route,
            isRSR: isRSR
        )
    }

    static func maxPayload(for type: UInt8) -> Int {
        switch type {
        case WireType.fragment:
            return 1_280
        case WireType.noiseEncrypted:
            return 65_535
        default:
            return 4_096
        }
    }

    private static func inflate(_ data: Data, originalSize: Int) -> Data? {
        let dest = UnsafeMutablePointer<UInt8>.allocate(capacity: originalSize)
        defer { dest.deallocate() }
        let decoded = data.withUnsafeBytes { raw -> Int in
            guard let source = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_decode_buffer(dest, originalSize, source, data.count, nil, COMPRESSION_ZLIB)
        }
        guard decoded == originalSize else { return nil }
        return Data(bytes: dest, count: decoded)
    }

    private static func fixed(_ data: Data, length: Int) -> Data {
        if data.count >= length { return data.prefix(length) }
        var out = data
        out.append(Data(repeating: 0, count: length - data.count))
        return out
    }

    private static func appendBE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var big = value.bigEndian
        withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
    }

    private static func readUInt16(_ bytes: [UInt8], offset: Int) -> UInt16? {
        guard offset + 2 <= bytes.count else { return nil }
        return (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
    }

    private static func readUInt32(_ bytes: [UInt8], offset: Int) -> UInt32? {
        guard offset + 4 <= bytes.count else { return nil }
        return (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private static func readUInt64(_ bytes: [UInt8], offset: Int) -> UInt64? {
        guard offset + 8 <= bytes.count else { return nil }
        var value: UInt64 = 0
        for index in 0..<8 {
            value = (value << 8) | UInt64(bytes[offset + index])
        }
        return value
    }
}
