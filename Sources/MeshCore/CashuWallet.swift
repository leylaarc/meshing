import Foundation

/// A Cashu proof. `c` is the 33-byte signature, hex-encoded. DLEQ data is omitted:
/// the mint spends a proof from its secret and `c`, and dropping DLEQ keeps a token inside one chat message.
public struct CashuProof: Codable, Equatable, Hashable {
    public var id: String
    public var amount: Int
    public var secret: String
    public var c: String

    public init(id: String, amount: Int, secret: String, c: String) {
        self.id = id
        self.amount = amount
        self.secret = secret
        self.c = c
    }
}

public struct CashuToken: Equatable {
    public var mintURL: String
    public var unit: String
    public var memo: String?
    public var proofs: [CashuProof]

    public var amount: Int { proofs.reduce(0) { $0 + max(0, $1.amount) } }
}

public enum CashuCodecError: Error, Equatable {
    case invalidToken
}

public enum CashuCodec {
    public static func decode(_ raw: String) throws -> [CashuToken] {
        let bare = bareToken(raw)
        guard bare.count > 6 else { throw CashuCodecError.invalidToken }
        let body = String(bare.dropFirst(6))
        guard let data = Base64URL.decode(body) else { throw CashuCodecError.invalidToken }
        if bare.hasPrefix("cashuA") { return try decodeV3(data) }
        if bare.hasPrefix("cashuB") { return [try decodeV4(data)] }
        throw CashuCodecError.invalidToken
    }

    /// Compact V4 token. DLEQ maps are left out so the string stays small enough for one message.
    public static func encodeV4(_ token: CashuToken) throws -> String {
        let mint = canonicalMint(token.mintURL)
        guard !mint.isEmpty, !token.proofs.isEmpty, token.proofs.count <= 64 else {
            throw CashuCodecError.invalidToken
        }
        var order: [String] = []
        var grouped: [String: [CashuProof]] = [:]
        for proof in token.proofs {
            if grouped[proof.id] == nil { order.append(proof.id) }
            grouped[proof.id, default: []].append(proof)
        }
        let memo = token.memo?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasMemo = memo.map { !$0.isEmpty } ?? false
        var writer = CBORWriter()
        writer.map(hasMemo ? 4 : 3)
        writer.text("m")
        writer.text(mint)
        writer.text("u")
        writer.text(token.unit.isEmpty ? "sat" : token.unit)
        if hasMemo, let memo {
            writer.text("d")
            writer.text(memo)
        }
        writer.text("t")
        writer.array(order.count)
        for keyset in order {
            guard let idBytes = Hex.decode(keyset) else { throw CashuCodecError.invalidToken }
            let proofs = grouped[keyset] ?? []
            writer.map(2)
            writer.text("i")
            writer.bytes(idBytes)
            writer.text("p")
            writer.array(proofs.count)
            for proof in proofs {
                guard proof.amount > 0, let cBytes = Hex.decode(proof.c), cBytes.count == 33, !proof.secret.isEmpty else {
                    throw CashuCodecError.invalidToken
                }
                writer.map(3)
                writer.text("a")
                writer.uint(UInt64(proof.amount))
                writer.text("s")
                writer.text(proof.secret)
                writer.text("c")
                writer.bytes(cBytes)
            }
        }
        return "cashuB" + Base64URL.encode(writer.data)
    }

    private static func decodeV3(_ data: Data) throws -> [CashuToken] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["token"] as? [[String: Any]], !entries.isEmpty else {
            throw CashuCodecError.invalidToken
        }
        let unit = (root["unit"] as? String)?.nonEmpty ?? "sat"
        let memo = (root["memo"] as? String)?.nonEmpty
        return try entries.map { entry in
            guard let mintRaw = (entry["mint"] as? String)?.nonEmpty,
                  let rawProofs = entry["proofs"] as? [[String: Any]], !rawProofs.isEmpty else {
                throw CashuCodecError.invalidToken
            }
            let proofs = try rawProofs.map { raw -> CashuProof in
                guard let id = (raw["id"] as? String)?.nonEmpty,
                      let amount = jsonAmount(raw["amount"]),
                      let secret = (raw["secret"] as? String)?.nonEmpty,
                      let c = (raw["C"] as? String)?.nonEmpty,
                      Hex.decode(c)?.count == 33 else {
                    throw CashuCodecError.invalidToken
                }
                return CashuProof(id: id, amount: amount, secret: secret, c: c.lowercased())
            }
            return CashuToken(mintURL: canonicalMint(mintRaw), unit: unit, memo: memo, proofs: proofs)
        }
    }

    private static func decodeV4(_ data: Data) throws -> CashuToken {
        var reader = CBORReader(data)
        guard case .map(let pairs) = try reader.read() else { throw CashuCodecError.invalidToken }
        var mint = ""
        var unit = "sat"
        var memo: String?
        var proofs: [CashuProof] = []
        for pair in pairs {
            switch pair.key {
            case "m":
                if case .text(let value) = pair.value { mint = canonicalMint(value) }
            case "u":
                if case .text(let value) = pair.value, let cleaned = value.nonEmpty { unit = cleaned }
            case "d":
                if case .text(let value) = pair.value { memo = value.nonEmpty }
            case "t":
                guard case .array(let entries) = pair.value else { throw CashuCodecError.invalidToken }
                for entry in entries {
                    guard case .map(let fields) = entry else { throw CashuCodecError.invalidToken }
                    var keyset = ""
                    var rawProofs: [CBORValue] = []
                    for field in fields {
                        if field.key == "i" {
                            if case .bytes(let bytes) = field.value { keyset = Hex.encode(bytes) }
                            if case .text(let text) = field.value { keyset = text }
                        } else if field.key == "p", case .array(let values) = field.value {
                            rawProofs = values
                        }
                    }
                    guard !keyset.isEmpty, !rawProofs.isEmpty else { throw CashuCodecError.invalidToken }
                    for raw in rawProofs {
                        guard proofs.count < 64, case .map(let proofFields) = raw else {
                            throw CashuCodecError.invalidToken
                        }
                        var amount = 0
                        var secret = ""
                        var c = ""
                        for proofField in proofFields {
                            switch (proofField.key, proofField.value) {
                            case ("a", .uint(let value)) where value > 0 && value <= UInt64(Int.max):
                                amount = Int(value)
                            case ("s", .text(let value)):
                                secret = value
                            case ("c", .bytes(let bytes)) where bytes.count == 33:
                                c = Hex.encode(bytes)
                            case ("c", .text(let value)) where Hex.decode(value)?.count == 33:
                                c = value.lowercased()
                            default:
                                break
                            }
                        }
                        guard amount > 0, !secret.isEmpty, !c.isEmpty else { throw CashuCodecError.invalidToken }
                        proofs.append(CashuProof(id: keyset, amount: amount, secret: secret, c: c))
                    }
                }
            default:
                break
            }
        }
        guard !mint.isEmpty, !proofs.isEmpty else { throw CashuCodecError.invalidToken }
        return CashuToken(mintURL: mint, unit: unit, memo: memo, proofs: proofs)
    }

    static func bareToken(_ raw: String) -> String {
        var token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = token.lowercased()
        if lower.hasPrefix("cashu://") {
            token = String(token.dropFirst(8))
        } else if lower.hasPrefix("cashu:") {
            token = String(token.dropFirst(6))
        }
        if token.contains("%"), let decoded = token.removingPercentEncoding {
            token = decoded
        }
        return token.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func canonicalMint(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard var parts = URLComponents(string: trimmed),
              let scheme = parts.scheme?.lowercased(), !scheme.isEmpty,
              let host = parts.host?.lowercased(), !host.isEmpty else {
            return trimmed
        }
        parts.scheme = scheme
        parts.host = host
        if (scheme == "https" && parts.port == 443) || (scheme == "http" && parts.port == 80) {
            parts.port = nil
        }
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        parts.percentEncodedPath = path
        var canonical = parts.string ?? trimmed
        while canonical.hasSuffix("/") { canonical.removeLast() }
        return canonical
    }

    private static func jsonAmount(_ raw: Any?) -> Int? {
        guard let number = raw as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              !CFNumberIsFloatType(number) else { return nil }
        let value = number.int64Value
        guard value > 0, Double(value) == number.doubleValue, let exact = Int(exactly: value) else { return nil }
        return exact
    }
}

public enum PocketWalletError: Error, Equatable, LocalizedError {
    case invalidToken
    case insufficient(available: Int, requested: Int)
    case needsInternet
    case noExactProofs(available: Int, requested: Int)
    case tokenTooLong(bytes: Int, limit: Int)

    public var errorDescription: String? {
        switch self {
        case .invalidToken:
            "That Cashu token does not decode."
        case .insufficient(let available, let requested):
            "This phone holds \(available) sats. \(requested) is more than that."
        case .needsInternet:
            "This phone needs internet to make change at the mint."
        case .noExactProofs(let available, let requested):
            "No notes add up to \(requested) sats. This phone holds \(available) sats."
        case .tokenTooLong(let bytes, let limit):
            "That note is \(bytes) bytes. One message holds \(limit)."
        }
    }
}

public enum CashuClaim: Equatable {
    case saved(amount: Int, unit: String)
    case alreadySaved
}

public enum CashuHold: Equatable {
    case absent
    case pending
    case saved
}

/// Proofs this phone holds. A received note stays pending until the mint swaps it.
public struct PocketWallet: Codable, Equatable {
    public enum State: String, Codable, Equatable {
        case pending
        case unspent
        case sent
    }

    public struct Held: Codable, Equatable, Identifiable {
        public var id: String
        public var mintURL: String
        public var unit: String
        public var proof: CashuProof
        public var state: State
    }

    public private(set) var proofs: [Held]
    /// Proof ids the mint has already swapped. The original token stays marked saved.
    public private(set) var settled: [String]

    public init(proofs: [Held] = [], settled: [String] = []) {
        self.proofs = proofs
        self.settled = settled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        proofs = try container.decodeIfPresent([Held].self, forKey: .proofs) ?? []
        settled = try container.decodeIfPresent([String].self, forKey: .settled) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(proofs, forKey: .proofs)
        try container.encode(settled, forKey: .settled)
    }

    private enum CodingKeys: String, CodingKey {
        case proofs, settled
    }

    public struct PendingBatch: Equatable {
        public var mintURL: String
        public var unit: String
        public var proofs: [CashuProof]
    }

    public func spendable(unit: String = "sat") -> Int {
        proofs.reduce(0) { partial, held in
            guard held.state == .unspent, held.unit == unit else { return partial }
            return partial + held.proof.amount
        }
    }

    public func contains(_ raw: String) -> Bool {
        hold(raw) != .absent
    }

    public func hold(_ raw: String) -> CashuHold {
        guard let tokens = try? CashuCodec.decode(raw) else { return .absent }
        let incoming = tokens.flatMap { token in token.proofs.map { Self.key(mint: token.mintURL, proof: $0) } }
        guard !incoming.isEmpty else { return .absent }
        let settledIDs = Set(settled)
        if incoming.allSatisfy({ settledIDs.contains($0) }) { return .saved }
        let byID = Dictionary(uniqueKeysWithValues: proofs.map { ($0.id, $0.state) })
        guard incoming.allSatisfy({ byID[$0] != nil }) else { return .absent }
        if incoming.contains(where: { byID[$0] == .pending }) { return .pending }
        return .saved
    }

    public func pendingBatches() -> [PendingBatch] {
        var order: [String] = []
        var grouped: [String: [CashuProof]] = [:]
        for held in proofs where held.state == .pending {
            let key = held.mintURL + "\n" + held.unit
            if grouped[key] == nil { order.append(key) }
            grouped[key, default: []].append(held.proof)
        }
        return order.compactMap { key in
            let parts = key.split(separator: "\n", maxSplits: 1).map(String.init)
            guard parts.count == 2, let proofs = grouped[key], !proofs.isEmpty else { return nil }
            return PendingBatch(mintURL: parts[0], unit: parts[1], proofs: proofs)
        }
    }

    @discardableResult
    public mutating func claim(_ raw: String) throws -> CashuClaim {
        let tokens: [CashuToken]
        do {
            tokens = try CashuCodec.decode(raw)
        } catch {
            throw PocketWalletError.invalidToken
        }
        var known = Set(proofs.map(\.id))
        known.formUnion(settled)
        var added = 0
        var unit = "sat"
        for token in tokens {
            unit = token.unit
            for proof in token.proofs {
                let id = Self.key(mint: token.mintURL, proof: proof)
                guard known.insert(id).inserted else { continue }
                proofs.append(Held(id: id, mintURL: token.mintURL, unit: token.unit, proof: proof, state: .pending))
                added += proof.amount
            }
        }
        if added == 0 { return .alreadySaved }
        return .saved(amount: added, unit: unit)
    }

    /// Stores notes that are already spendable. A received token stays pending until a swap.
    public mutating func keepMinted(mintURL: String, unit: String, proofs received: [CashuProof]) throws {
        let mint = CashuCodec.canonicalMint(mintURL)
        guard !mint.isEmpty, !received.isEmpty, received.allSatisfy({ $0.amount > 0 && !$0.secret.isEmpty }) else {
            throw PocketWalletError.invalidToken
        }
        for proof in received {
            let id = Self.key(mint: mint, proof: proof)
            guard !proofs.contains(where: { $0.id == id }), !settled.contains(id) else { continue }
            proofs.append(Held(id: id, mintURL: mint, unit: unit, proof: proof, state: .unspent))
        }
    }

    /// Drops the pending proofs the mint accepted and stores the fresh ones.
    public mutating func finishSwap(mintURL: String, unit: String, spent: [CashuProof], received: [CashuProof]) throws {
        let mint = CashuCodec.canonicalMint(mintURL)
        let spentAmount = spent.reduce(0) { $0 + $1.amount }
        let receivedAmount = received.reduce(0) { $0 + $1.amount }
        guard spentAmount > 0, receivedAmount <= spentAmount else { throw PocketWalletError.invalidToken }
        let spentIDs = Set(spent.map { Self.key(mint: mint, proof: $0) })
        let pending = proofs.filter { spentIDs.contains($0.id) && $0.state == .pending && $0.mintURL == mint && $0.unit == unit }
        guard pending.count == spentIDs.count else { throw PocketWalletError.invalidToken }
        proofs.removeAll { spentIDs.contains($0.id) }
        for id in spentIDs where !settled.contains(id) {
            settled.append(id)
        }
        for proof in received {
            let id = Self.key(mint: mint, proof: proof)
            guard !proofs.contains(where: { $0.id == id }) else { continue }
            proofs.append(Held(id: id, mintURL: mint, unit: unit, proof: proof, state: .unspent))
        }
    }

    public struct Cover: Equatable {
        public var mintURL: String
        public var proofs: [CashuProof]
    }

    /// The mint already named on the notes that hold the most spendable sats.
    public func largestMint(unit: String = "sat") -> (mintURL: String, amount: Int)? {
        var totals: [String: Int] = [:]
        for held in proofs where held.state == .unspent && held.unit == unit {
            totals[held.mintURL, default: 0] += held.proof.amount
        }
        guard let best = totals.max(by: { $0.value < $1.value }), best.value > 0 else { return nil }
        return (best.key, best.value)
    }

    /// Unspent notes at one mint whose sum is at least `amount`.
    public func cover(amount: Int, unit: String = "sat", mintURL: String? = nil) -> Cover? {
        guard amount > 0 else { return nil }
        var best: Cover?
        var bestSum = Int.max
        var bestCount = Int.max
        let only = mintURL.map(CashuCodec.canonicalMint)
        let mints = Set(proofs.filter { $0.state == .unspent && $0.unit == unit }.map(\.mintURL))
        for mint in mints {
            if let only, mint != only { continue }
            let held = proofs.filter { $0.state == .unspent && $0.unit == unit && $0.mintURL == mint }
            guard let picked = Self.coverSubset(held.map(\.proof), target: amount) else { continue }
            let sum = picked.reduce(0) { $0 + $1.amount }
            if sum < bestSum || (sum == bestSum && picked.count < bestCount) {
                best = Cover(mintURL: mint, proofs: picked)
                bestSum = sum
                bestCount = picked.count
            }
        }
        return best
    }

    /// Replaces unspent notes with the mint's change. Spent ids stay out of settled.
    public mutating func replaceUnspent(mintURL: String, unit: String, spent: [CashuProof], received: [CashuProof]) throws {
        let mint = CashuCodec.canonicalMint(mintURL)
        let spentAmount = spent.reduce(0) { $0 + $1.amount }
        let receivedAmount = received.reduce(0) { $0 + $1.amount }
        guard spentAmount > 0, receivedAmount <= spentAmount else { throw PocketWalletError.invalidToken }
        let spentIDs = Set(spent.map { Self.key(mint: mint, proof: $0) })
        let matching = proofs.filter { spentIDs.contains($0.id) && $0.state == .unspent && $0.mintURL == mint && $0.unit == unit }
        guard matching.count == spentIDs.count else { throw PocketWalletError.invalidToken }
        proofs.removeAll { spentIDs.contains($0.id) }
        for proof in received {
            let id = Self.key(mint: mint, proof: proof)
            guard !proofs.contains(where: { $0.id == id }) else { continue }
            proofs.append(Held(id: id, mintURL: mint, unit: unit, proof: proof, state: .unspent))
        }
    }

    /// Drops notes a mint spent on a Lightning invoice and keeps the change.
    public mutating func finishMelt(mintURL: String, unit: String, spent: [CashuProof], change: [CashuProof]) throws {
        let mint = CashuCodec.canonicalMint(mintURL)
        let spentAmount = spent.reduce(0) { $0 + $1.amount }
        let changeAmount = change.reduce(0) { $0 + $1.amount }
        guard spentAmount > 0, changeAmount <= spentAmount else { throw PocketWalletError.invalidToken }
        let spentIDs = Set(spent.map { Self.key(mint: mint, proof: $0) })
        let matching = proofs.filter { spentIDs.contains($0.id) && $0.state == .unspent && $0.mintURL == mint && $0.unit == unit }
        guard matching.count == spentIDs.count else { throw PocketWalletError.invalidToken }
        proofs.removeAll { spentIDs.contains($0.id) }
        for proof in change {
            let id = Self.key(mint: mint, proof: proof)
            guard !proofs.contains(where: { $0.id == id }) else { continue }
            proofs.append(Held(id: id, mintURL: mint, unit: unit, proof: proof, state: .unspent))
        }
    }

    /// Builds a compact token for an exact subset of unspent proofs and marks those proofs sent.
    public mutating func send(amount: Int, unit: String = "sat", memo: String? = nil, maxUTF8Bytes: Int) throws -> String {
        guard amount > 0 else { throw PocketWalletError.insufficient(available: spendable(unit: unit), requested: amount) }
        let available = spendable(unit: unit)
        guard available >= amount else {
            throw PocketWalletError.insufficient(available: available, requested: amount)
        }
        let mints = Set(proofs.filter { $0.state == .unspent && $0.unit == unit }.map(\.mintURL))
        var chosen: (mint: String, indexes: [Int])?
        for mint in mints {
            let indexes = proofs.indices.filter { proofs[$0].state == .unspent && proofs[$0].unit == unit && proofs[$0].mintURL == mint }
            guard let subset = Self.exactSubset(indexes: indexes, amount: { proofs[$0].proof.amount }, target: amount) else {
                continue
            }
            if chosen == nil || subset.count < chosen!.indexes.count {
                chosen = (mint, subset)
            }
        }
        guard let chosen else {
            throw PocketWalletError.noExactProofs(available: available, requested: amount)
        }
        let note = memo?.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = CashuToken(
            mintURL: chosen.mint,
            unit: unit,
            memo: note?.isEmpty == false ? note : nil,
            proofs: chosen.indexes.map { proofs[$0].proof }
        )
        let encoded: String
        do {
            encoded = try CashuCodec.encodeV4(token)
        } catch {
            throw PocketWalletError.invalidToken
        }
        guard encoded.utf8.count <= maxUTF8Bytes else {
            throw PocketWalletError.tokenTooLong(bytes: encoded.utf8.count, limit: maxUTF8Bytes)
        }
        for index in chosen.indexes {
            proofs[index].state = .sent
        }
        return encoded
    }

    static func key(mint: String, proof: CashuProof) -> String {
        "\(mint)|\(proof.id)|\(proof.secret)"
    }

    static func coverSubset(_ proofs: [CashuProof], target: Int) -> [CashuProof]? {
        guard target > 0, proofs.reduce(0, { $0 + $1.amount }) >= target else { return nil }
        if let one = proofs.filter({ $0.amount >= target }).min(by: { $0.amount < $1.amount }) {
            return [one]
        }
        var picked: [CashuProof] = []
        var sum = 0
        for proof in proofs.sorted(by: { $0.amount < $1.amount }) {
            picked.append(proof)
            sum += proof.amount
            if sum >= target { return picked }
        }
        return nil
    }

    /// Fewest proofs whose amounts add up to `target`.
    static func exactSubset(indexes: [Int], amount: (Int) -> Int, target: Int) -> [Int]? {
        guard target > 0 else { return nil }
        struct Pick {
            var count: Int
            var previous: Int
            var index: Int
        }
        var best = [Pick?](repeating: nil, count: target + 1)
        best[0] = Pick(count: 0, previous: -1, index: -1)
        for index in indexes {
            let value = amount(index)
            guard value > 0, value <= target else { continue }
            for sum in stride(from: target - value, through: 0, by: -1) {
                guard let have = best[sum] else { continue }
                let next = sum + value
                let count = have.count + 1
                if best[next] == nil || count < best[next]!.count {
                    best[next] = Pick(count: count, previous: sum, index: index)
                }
            }
        }
        guard best[target] != nil else { return nil }
        var chosen: [Int] = []
        var cursor = target
        while cursor > 0 {
            guard let pick = best[cursor] else { return nil }
            chosen.append(pick.index)
            cursor = pick.previous
        }
        return chosen
    }
}

extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ string: String) -> Data? {
        var padded = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let remainder = padded.count % 4
        if remainder > 0 { padded += String(repeating: "=", count: 4 - remainder) }
        return Data(base64Encoded: padded)
    }
}

struct CBORWriter {
    private(set) var data = Data()

    mutating func map(_ count: Int) { header(major: 5, value: UInt64(count)) }
    mutating func array(_ count: Int) { header(major: 4, value: UInt64(count)) }

    mutating func uint(_ value: UInt64) { header(major: 0, value: value) }

    mutating func text(_ string: String) {
        let bytes = Data(string.utf8)
        header(major: 3, value: UInt64(bytes.count))
        data.append(bytes)
    }

    mutating func bytes(_ value: Data) {
        header(major: 2, value: UInt64(value.count))
        data.append(value)
    }

    private mutating func header(major: UInt8, value: UInt64) {
        let prefix = major << 5
        if value < 24 {
            data.append(prefix | UInt8(value))
        } else if value <= UInt64(UInt8.max) {
            data.append(prefix | 24)
            data.append(UInt8(value))
        } else if value <= UInt64(UInt16.max) {
            data.append(prefix | 25)
            data.append(UInt8(value >> 8))
            data.append(UInt8(value & 0xFF))
        } else if value <= UInt64(UInt32.max) {
            data.append(prefix | 26)
            for shift in stride(from: 24, through: 0, by: -8) {
                data.append(UInt8((value >> shift) & 0xFF))
            }
        } else {
            data.append(prefix | 27)
            for shift in stride(from: 56, through: 0, by: -8) {
                data.append(UInt8((value >> shift) & 0xFF))
            }
        }
    }
}

private enum CBORValue {
    case uint(UInt64)
    case bytes(Data)
    case text(String)
    case array([CBORValue])
    case map([(key: String, value: CBORValue)])
}

private struct CBORReader {
    private let bytes: [UInt8]
    private var offset = 0

    init(_ data: Data) {
        bytes = [UInt8](data)
    }

    mutating func read() throws -> CBORValue {
        guard offset < bytes.count else { throw CashuCodecError.invalidToken }
        let initial = bytes[offset]
        offset += 1
        let major = initial >> 5
        let argument = try argument(initial & 0x1F)
        switch major {
        case 0:
            return .uint(argument)
        case 2:
            return .bytes(try take(argument))
        case 3:
            let data = try take(argument)
            guard let text = String(data: data, encoding: .utf8) else { throw CashuCodecError.invalidToken }
            return .text(text)
        case 4:
            guard argument <= 256 else { throw CashuCodecError.invalidToken }
            var values: [CBORValue] = []
            for _ in 0..<argument {
                values.append(try read())
            }
            return .array(values)
        case 5:
            guard argument <= 256 else { throw CashuCodecError.invalidToken }
            var pairs: [(key: String, value: CBORValue)] = []
            for _ in 0..<argument {
                let key = try read()
                let value = try read()
                if case .text(let name) = key {
                    pairs.append((name, value))
                }
            }
            return .map(pairs)
        default:
            throw CashuCodecError.invalidToken
        }
    }

    private mutating func argument(_ additional: UInt8) throws -> UInt64 {
        if additional < 24 { return UInt64(additional) }
        switch additional {
        case 24:
            return UInt64(try one())
        case 25:
            let data = try take(2)
            return UInt64(data[0]) << 8 | UInt64(data[1])
        case 26:
            let data = try take(4)
            var value: UInt64 = 0
            for byte in data { value = (value << 8) | UInt64(byte) }
            return value
        case 27:
            let data = try take(8)
            var value: UInt64 = 0
            for byte in data { value = (value << 8) | UInt64(byte) }
            return value
        default:
            throw CashuCodecError.invalidToken
        }
    }

    private mutating func one() throws -> UInt8 {
        guard offset < bytes.count else { throw CashuCodecError.invalidToken }
        let byte = bytes[offset]
        offset += 1
        return byte
    }

    private mutating func take(_ count: UInt64) throws -> Data {
        guard let count = Int(exactly: count), offset + count <= bytes.count else { throw CashuCodecError.invalidToken }
        let data = Data(bytes[offset..<(offset + count)])
        offset += count
        return data
    }
}
