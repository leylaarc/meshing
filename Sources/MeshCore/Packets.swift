import CryptoKit
import Foundation

struct TLVWriter {
    private(set) var data = Data()

    mutating func append(_ tag: UInt8, _ value: Data) {
        precondition(value.count <= 255)
        data.append(tag)
        data.append(UInt8(value.count))
        data.append(value)
    }
}

struct TLVReader {
    enum Next {
        case end
        case malformed
        case entry(UInt8, Data)
    }

    private let bytes: [UInt8]
    private var offset = 0

    init(_ data: Data) {
        bytes = [UInt8](data)
    }

    mutating func next() -> Next {
        if offset == bytes.count { return .end }
        guard offset + 2 <= bytes.count else { return .malformed }
        let tag = bytes[offset]
        let length = Int(bytes[offset + 1])
        offset += 2
        guard offset + length <= bytes.count else { return .malformed }
        let value = Data(bytes[offset..<(offset + length)])
        offset += length
        return .entry(tag, value)
    }
}

struct Announcement: Equatable {
    var nickname: String
    var noisePublicKey: Data
    var signingPublicKey: Data
    /// x-only secp256k1 key. Older announcements omit it. BitChat skips unknown TLV tags.
    var nostrPublicKey: Data? = nil
    /// TLV `0xB1` bit 0. Bitle sets this on a site node.
    var isRelay: Bool = false

    func encode() -> Data? {
        guard let nicknameData = nickname.data(using: .utf8),
              nicknameData.count <= 255,
              noisePublicKey.count == 32,
              signingPublicKey.count == 32 else { return nil }
        var writer = TLVWriter()
        writer.append(0x01, nicknameData)
        writer.append(0x02, noisePublicKey)
        writer.append(0x03, signingPublicKey)
        if let nostrPublicKey, nostrPublicKey.count == 32 {
            writer.append(0x04, nostrPublicKey)
        }
        if isRelay {
            writer.append(0xB1, Data([0x01]))
        }
        return writer.data
    }

    static func decode(_ data: Data) -> Announcement? {
        var reader = TLVReader(data)
        var nickname: String?
        var noise: Data?
        var signing: Data?
        var nostr: Data?
        var isRelay = false
        while true {
            switch reader.next() {
            case .end:
                guard let nickname, let noise, let signing, noise.count == 32, signing.count == 32 else {
                    return nil
                }
                return Announcement(
                    nickname: nickname,
                    noisePublicKey: noise,
                    signingPublicKey: signing,
                    nostrPublicKey: nostr?.count == 32 ? nostr : nil,
                    isRelay: isRelay
                )
            case .malformed:
                return nil
            case .entry(let tag, let value):
                switch tag {
                case 0x01: nickname = String(data: value, encoding: .utf8)
                case 0x02: noise = value
                case 0x03: signing = value
                case 0x04: nostr = value
                case 0xB1: isRelay = value.first.map { $0 & 0x01 != 0 } ?? false
                default: break
                }
            }
        }
    }
}

struct PrivateText: Equatable {
    var messageID: String
    var content: String

    static let maxUTF8Bytes = 255

    func encode() -> Data? {
        guard let id = messageID.data(using: .utf8), id.count <= 255,
              let body = content.data(using: .utf8), body.count <= Self.maxUTF8Bytes else { return nil }
        var writer = TLVWriter()
        writer.append(0x00, id)
        writer.append(0x01, body)
        return writer.data
    }

    static func decode(_ data: Data) -> PrivateText? {
        var reader = TLVReader(data)
        var messageID: String?
        var content: String?
        while true {
            switch reader.next() {
            case .end:
                guard let messageID, let content else { return nil }
                return PrivateText(messageID: messageID, content: content)
            case .malformed:
                return nil
            case .entry(let tag, let value):
                switch tag {
                case 0x00: messageID = String(data: value, encoding: .utf8)
                case 0x01: content = String(data: value, encoding: .utf8)
                default:
                    return nil
                }
            }
        }
    }
}

/// Opaque signed payment carried inside a noiseEncrypted packet.
/// The mesh does not settle it. A phone that later has internet submits `signedPayload`.
struct PaymentEnvelope: Equatable {
    var messageID: String
    var asset: String
    var note: String
    var signedPayload: Data

    func encode() -> Data? {
        guard let id = messageID.data(using: .utf8), id.count <= 255,
              let assetData = asset.data(using: .utf8), assetData.count <= 255,
              let noteData = note.data(using: .utf8), noteData.count <= 255,
              signedPayload.count <= 255 else { return nil }
        var writer = TLVWriter()
        writer.append(0x00, id)
        writer.append(0x01, assetData)
        writer.append(0x02, noteData)
        writer.append(0x03, signedPayload)
        return writer.data
    }

    static func decode(_ data: Data) -> PaymentEnvelope? {
        var reader = TLVReader(data)
        var messageID: String?
        var asset: String?
        var note: String?
        var payload: Data?
        while true {
            switch reader.next() {
            case .end:
                guard let messageID, let asset, let note, let payload else { return nil }
                return PaymentEnvelope(messageID: messageID, asset: asset, note: note, signedPayload: payload)
            case .malformed:
                return nil
            case .entry(let tag, let value):
                switch tag {
                case 0x00: messageID = String(data: value, encoding: .utf8)
                case 0x01: asset = String(data: value, encoding: .utf8)
                case 0x02: note = String(data: value, encoding: .utf8)
                case 0x03: payload = value
                default: break
                }
            }
        }
    }
}

struct GroupNote: Equatable {
    var messageID: String
    var groupID: String
    var title: String
    var senderName: String
    var content: String
    var memberIDs: [Data]
    var memberNames: [String]

    func encode() -> Data? {
        guard let id = messageID.data(using: .utf8), id.count <= 255,
              let group = groupID.data(using: .utf8), group.count <= 255,
              let titleData = title.data(using: .utf8), titleData.count <= 255,
              let sender = senderName.data(using: .utf8), sender.count <= 255,
              let body = content.data(using: .utf8), body.count <= PrivateText.maxUTF8Bytes,
              !memberIDs.isEmpty,
              memberIDs.allSatisfy({ $0.count == 8 }) else { return nil }
        let packed = memberIDs.reduce(into: Data()) { $0.append($1) }
        guard packed.count <= 255 else { return nil }
        let names = memberNames.joined(separator: "\n")
        guard let namesData = names.data(using: .utf8), namesData.count <= 255 else { return nil }
        var writer = TLVWriter()
        writer.append(0x00, id)
        writer.append(0x01, group)
        writer.append(0x02, titleData)
        writer.append(0x03, sender)
        writer.append(0x04, body)
        writer.append(0x05, packed)
        writer.append(0x06, namesData)
        return writer.data
    }

    static func decode(_ data: Data) -> GroupNote? {
        var reader = TLVReader(data)
        var messageID: String?
        var groupID: String?
        var title: String?
        var senderName: String?
        var content: String?
        var memberIDs: [Data]?
        var memberNames: [String]?
        while true {
            switch reader.next() {
            case .end:
                guard let messageID, let groupID, let title, let senderName, let content, let memberIDs,
                      !memberIDs.isEmpty else { return nil }
                return GroupNote(
                    messageID: messageID,
                    groupID: groupID,
                    title: title,
                    senderName: senderName,
                    content: content,
                    memberIDs: memberIDs,
                    memberNames: memberNames ?? []
                )
            case .malformed:
                return nil
            case .entry(let tag, let value):
                switch tag {
                case 0x00: messageID = String(data: value, encoding: .utf8)
                case 0x01: groupID = String(data: value, encoding: .utf8)
                case 0x02: title = String(data: value, encoding: .utf8)
                case 0x03: senderName = String(data: value, encoding: .utf8)
                case 0x04: content = String(data: value, encoding: .utf8)
                case 0x05:
                    guard value.count % 8 == 0, value.count > 0 else { return nil }
                    memberIDs = stride(from: 0, to: value.count, by: 8).map { value.subdata(in: $0..<($0 + 8)) }
                case 0x06:
                    memberNames = String(data: value, encoding: .utf8)?.components(separatedBy: "\n")
                default:
                    return nil
                }
            }
        }
    }
}

enum TypedPayload {
    static func wrap(_ type: NoiseContentType, _ body: Data) -> Data {
        var data = Data([type.rawValue])
        data.append(body)
        return data
    }

    static func unwrap(_ data: Data) -> (NoiseContentType, Data)? {
        guard let first = data.first, let type = NoiseContentType(rawValue: first) else { return nil }
        return (type, Data(data.dropFirst()))
    }
}

enum PacketSigner {
    static func sign(_ packet: MeshPacket, with key: Curve25519.Signing.PrivateKey) -> MeshPacket? {
        guard let bytes = packet.signingBytes() else { return nil }
        var signed = packet
        signed.signature = try? key.signature(for: bytes)
        guard signed.signature != nil else { return nil }
        return signed
    }

    static func verify(_ packet: MeshPacket, publicKey: Data) -> Bool {
        guard let signature = packet.signature,
              signature.count == 64,
              let bytes = packet.signingBytes(),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else { return false }
        return key.isValidSignature(signature, for: bytes)
    }
}

enum FragmentCodec {
    static let idLength = 8

    struct Piece: Equatable {
        var id: Data
        var index: Int
        var total: Int
        var originalType: UInt8
        var slice: Data
    }

    static func pieces(of wire: Data, id: Data, chunkSize: Int, originalType: UInt8) -> [Piece] {
        guard id.count == idLength, chunkSize > 0, !wire.isEmpty else { return [] }
        let total = (wire.count + chunkSize - 1) / chunkSize
        var pieces: [Piece] = []
        var offset = wire.startIndex
        var index = 0
        while offset < wire.endIndex {
            let end = wire.index(offset, offsetBy: chunkSize, limitedBy: wire.endIndex) ?? wire.endIndex
            pieces.append(Piece(
                id: id,
                index: index,
                total: total,
                originalType: originalType,
                slice: Data(wire[offset..<end])
            ))
            offset = end
            index += 1
        }
        return pieces
    }

    static func encodePayload(_ piece: Piece) -> Data {
        var payload = Data(piece.id.prefix(idLength))
        payload.append(UInt8(piece.index >> 8))
        payload.append(UInt8(piece.index & 0xFF))
        payload.append(UInt8(piece.total >> 8))
        payload.append(UInt8(piece.total & 0xFF))
        payload.append(piece.originalType)
        payload.append(piece.slice)
        return payload
    }

    static func decode(_ payload: Data) -> Piece? {
        guard payload.count >= 13 else { return nil }
        let bytes = [UInt8](payload)
        let index = Int(UInt16(bytes[8]) << 8 | UInt16(bytes[9]))
        let total = Int(UInt16(bytes[10]) << 8 | UInt16(bytes[11]))
        guard total > 0, total <= 10_000, index >= 0, index < total else { return nil }
        return Piece(
            id: Data(bytes[0..<8]),
            index: index,
            total: total,
            originalType: bytes[12],
            slice: Data(bytes[13...])
        )
    }
}

struct FragmentAssembler {
    private struct Assembly {
        var total: Int
        var chunks: [Data?]
        var received = 0
    }

    private var assemblies: [String: Assembly] = [:]

    mutating func add(_ packet: MeshPacket) -> Data? {
        guard let piece = FragmentCodec.decode(packet.payload) else { return nil }
        let key = packet.senderID.peerHex + Hex.encode(piece.id)
        var assembly = assemblies[key] ?? Assembly(total: piece.total, chunks: Array(repeating: nil, count: piece.total))
        guard assembly.total == piece.total, piece.index < assembly.chunks.count else { return nil }
        if assembly.chunks[piece.index] == nil {
            assembly.chunks[piece.index] = piece.slice
            assembly.received += 1
        }
        if assembly.received == assembly.total, assembly.chunks.allSatisfy({ $0 != nil }) {
            assemblies[key] = nil
            return assembly.chunks.compactMap { $0 }.reduce(into: Data()) { $0.append($1) }
        }
        assemblies[key] = assembly
        return nil
    }
}

struct SeenCache {
    private struct Entry {
        var key: String
        var at: Date
    }

    private var order: [Entry] = []
    private var keys = Set<String>()
    var lifetime: TimeInterval = 300
    var limit = 1000

    mutating func insert(_ key: String, now: Date = Date()) -> Bool {
        prune(now: now)
        if keys.contains(key) { return false }
        keys.insert(key)
        order.append(Entry(key: key, at: now))
        if order.count > limit {
            let dropped = order.removeFirst()
            keys.remove(dropped.key)
        }
        return true
    }

    private mutating func prune(now: Date) {
        let cutoff = now.addingTimeInterval(-lifetime)
        while let first = order.first, first.at < cutoff {
            order.removeFirst()
            keys.remove(first.key)
        }
    }
}
