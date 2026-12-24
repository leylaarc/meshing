import Foundation
import Security
import TorMint

struct BlindedOutput {
    var amount: Int
    var keysetID: String
    var secret: String
    var blinding: Secp256k1.Scalar
    var blinded: String
}

struct MintKeyset {
    var id: String
    var unit: String
    var amounts: [Int: String]
}

public enum CashuMintError: Error, Equatable {
    case unreachable
    case rejected
    case invalidResponse
}

extension CashuMintError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unreachable: "The mint did not answer."
        case .rejected: "The mint refused."
        case .invalidResponse: "The mint sent something this phone could not use."
        }
    }
}

public struct MintQuote: Codable, Equatable, Sendable {
    public var mintURL: String
    public var unit: String
    public var amount: Int
    public var quoteID: String
    public var request: String
    public var expiry: Int?

    public init(mintURL: String, unit: String, amount: Int, quoteID: String, request: String, expiry: Int?) {
        self.mintURL = mintURL
        self.unit = unit
        self.amount = amount
        self.quoteID = quoteID
        self.request = request
        self.expiry = expiry
    }
}

public enum MintQuoteState: Equatable {
    case unpaid
    case paid
    case issued
}

public struct MeltQuote: Equatable, Sendable {
    public var mintURL: String
    public var unit: String
    public var quoteID: String
    public var amount: Int
    public var feeReserve: Int
    public var request: String

    public init(mintURL: String, unit: String, quoteID: String, amount: Int, feeReserve: Int, request: String) {
        self.mintURL = mintURL
        self.unit = unit
        self.quoteID = quoteID
        self.amount = amount
        self.feeReserve = feeReserve
        self.request = request
    }
}

enum CashuBlind {
    static func outputs(amount: Int, keyset: MintKeyset) -> [BlindedOutput]? {
        outputs(amounts: split(amount, denominations: Array(keyset.amounts.keys)), keyset: keyset)
    }

    static func outputs(amounts: [Int]?, keyset: MintKeyset) -> [BlindedOutput]? {
        guard let amounts, !amounts.isEmpty else { return nil }
        var blinded: [BlindedOutput] = []
        for value in amounts {
            guard keyset.amounts[value] != nil, let point = blind(keysetID: keyset.id, amount: value) else { return nil }
            blinded.append(point)
        }
        return blinded
    }

    /// Splits `send` and `change` apart so the send amount stays an exact set of notes.
    static func sendSplit(amount: Int, change: Int, denominations: [Int]) -> [Int]? {
        var parts: [Int] = []
        if amount > 0 {
            guard let send = split(amount, denominations: denominations) else { return nil }
            parts.append(contentsOf: send)
        }
        if change > 0 {
            guard let rest = split(change, denominations: denominations) else { return nil }
            parts.append(contentsOf: rest)
        }
        return parts.isEmpty ? nil : parts
    }

    /// Guaranteed change, then a split of the fee reserve the mint may return.
    static func meltOutputs(change: Int, feeReserve: Int, denominations: [Int]) -> [Int]? {
        var amounts: [Int] = []
        if change > 0 {
            guard let parts = split(change, denominations: denominations) else { return nil }
            amounts.append(contentsOf: parts)
        }
        if feeReserve > 0 {
            guard let extra = split(feeReserve, denominations: denominations) else { return nil }
            amounts.append(contentsOf: extra)
        }
        return amounts
    }

    static func unblind(_ outputs: [BlindedOutput], signatures: [[String: Any]], keyset: MintKeyset) -> [CashuProof]? {
        guard signatures.count == outputs.count else { return nil }
        var proofs: [CashuProof] = []
        for (index, output) in outputs.enumerated() {
            let signature = signatures[index]
            let amount = jsonAmount(signature["amount"]) ?? output.amount
            guard amount == output.amount,
                  let blinded = (signature["C_"] as? String)?.lowercased(),
                  let key = keyset.amounts[amount],
                  let proof = unblindOne(output: output, blinded: blinded, publicKey: key) else { return nil }
            proofs.append(proof)
        }
        return proofs
    }

    /// The mint signs only the outputs it used, in the same order, and leaves the rest out.
    static func unblindUsed(_ outputs: [BlindedOutput], signatures: [[String: Any]], keyset: MintKeyset) -> [CashuProof]? {
        if signatures.count == outputs.count {
            return unblind(outputs, signatures: signatures, keyset: keyset)
        }
        var proofs: [CashuProof] = []
        var cursor = outputs.startIndex
        for signature in signatures {
            guard let amount = jsonAmount(signature["amount"]) else { return nil }
            while cursor < outputs.endIndex, outputs[cursor].amount != amount {
                cursor += 1
            }
            guard cursor < outputs.endIndex else { return nil }
            let output = outputs[cursor]
            guard let blinded = (signature["C_"] as? String)?.lowercased(),
                  let key = keyset.amounts[amount],
                  let proof = unblindOne(output: output, blinded: blinded, publicKey: key) else { return nil }
            proofs.append(proof)
            cursor += 1
        }
        return proofs
    }

    static func split(_ amount: Int, denominations: [Int]) -> [Int]? {
        let coins = denominations.filter { $0 > 0 && $0 <= amount }.sorted()
        guard amount > 0, !coins.isEmpty else { return nil }
        var best = [Int?](repeating: nil, count: amount + 1)
        var choice = [Int](repeating: 0, count: amount + 1)
        best[0] = 0
        for coin in coins {
            for sum in coin...amount {
                guard let have = best[sum - coin] else { continue }
                let count = have + 1
                if best[sum] == nil || count < best[sum]! {
                    best[sum] = count
                    choice[sum] = coin
                }
            }
        }
        guard best[amount] != nil else { return nil }
        var parts: [Int] = []
        var cursor = amount
        while cursor > 0 {
            let coin = choice[cursor]
            guard coin > 0 else { return nil }
            parts.append(coin)
            cursor -= coin
        }
        return parts
    }

    private static func blind(keysetID: String, amount: Int) -> BlindedOutput? {
        var secretBytes = Data(count: 32)
        let ok = secretBytes.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            return SecRandomCopyBytes(kSecRandomDefault, 32, base) == errSecSuccess
        }
        guard ok else { return nil }
        let secret = Hex.encode(secretBytes)
        let blinding = Secp256k1.randomScalar()
        guard let y = Secp256k1.hashToCurve(secret) else { return nil }
        let blinded = y + (Secp256k1.Point.generator * blinding)
        guard !blinded.infinity else { return nil }
        return BlindedOutput(
            amount: amount,
            keysetID: keysetID,
            secret: secret,
            blinding: blinding,
            blinded: Hex.encode(blinded.compressed)
        )
    }

    private static func unblindOne(output: BlindedOutput, blinded: String, publicKey: String) -> CashuProof? {
        guard let cBlinded = Secp256k1.Point.decompress(Hex.decode(blinded) ?? Data()),
              let key = Secp256k1.Point.decompress(Hex.decode(publicKey) ?? Data()) else { return nil }
        let signature = cBlinded - (key * output.blinding)
        guard !signature.infinity else { return nil }
        return CashuProof(id: output.keysetID, amount: output.amount, secret: output.secret, c: Hex.encode(signature.compressed))
    }
}

public enum CashuMint {
    /// A passed-in session is for tests. With none, the request goes through Tor or does not go.
    private static func link(_ session: URLSession?) async throws -> URLSession {
        if let session { return session }
        do {
            return try await TorMint.session()
        } catch {
            throw CashuMintError.unreachable
        }
    }

    private static func mintAddress(_ raw: String) -> String? {
        let mint = CashuCodec.canonicalMint(raw)
        guard mint.hasPrefix("https://") || mint.hasPrefix("http://") else { return nil }
        return mint
    }

    public static func swap(
        mintURL: String,
        unit: String,
        inputs: [CashuProof],
        sendAmount: Int? = nil,
        session: URLSession? = nil
    ) async throws -> [CashuProof] {
        let session = try await link(session)
        guard let mint = mintAddress(mintURL) else { throw CashuMintError.invalidResponse }
        let keyset = try await activeKeyset(mintURL: mint, unit: unit, session: session)
        let total = inputs.reduce(0) { $0 + $1.amount }
        let fee = proofFee(inputs, fees: await inputFees(mintURL: mint, unit: unit, session: session))
        let net = total - fee
        let outputs: [BlindedOutput]
        if let sendAmount {
            guard sendAmount > 0, sendAmount <= net,
                  let amounts = CashuBlind.sendSplit(
                    amount: sendAmount,
                    change: net - sendAmount,
                    denominations: Array(keyset.amounts.keys)
                  ),
                  let blinded = CashuBlind.outputs(amounts: amounts, keyset: keyset) else {
                throw CashuMintError.invalidResponse
            }
            outputs = blinded
        } else {
            guard net > 0, let blinded = CashuBlind.outputs(amount: net, keyset: keyset) else {
                throw CashuMintError.invalidResponse
            }
            outputs = blinded
        }
        let body: [String: Any] = [
            "inputs": inputs.map { proof -> [String: Any] in
                ["id": proof.id, "amount": proof.amount, "secret": proof.secret, "C": proof.c]
            },
            "outputs": outputs.map { output -> [String: Any] in
                ["amount": output.amount, "id": output.keysetID, "B_": output.blinded]
            }
        ]
        let response = try await post(mint: mint, path: "v1/swap", body: body, session: session)
        guard let signatures = response["signatures"] as? [[String: Any]],
              let proofs = CashuBlind.unblind(outputs, signatures: signatures, keyset: keyset) else {
            throw CashuMintError.invalidResponse
        }
        return proofs
    }

    /// Asks the mint the user named for a Lightning invoice. An empty address is refused.
    public static func requestQuote(mintURL: String, amount: Int, unit: String = "sat", session: URLSession? = nil) async throws -> MintQuote {
        guard amount > 0, let mint = mintAddress(mintURL) else { throw CashuMintError.invalidResponse }
        let session = try await link(session)
        let keyset = try await activeKeyset(mintURL: mint, unit: unit, session: session)
        guard CashuBlind.split(amount, denominations: Array(keyset.amounts.keys)) != nil else {
            throw CashuMintError.invalidResponse
        }
        let response = try await post(mint: mint, path: "v1/mint/quote/bolt11", body: ["amount": amount, "unit": unit], session: session)
        guard let quote = parseQuote(mintURL: mint, amount: amount, unit: unit, json: response) else {
            throw CashuMintError.invalidResponse
        }
        return quote
    }

    public static func quoteState(mintURL: String, quoteID: String, session: URLSession? = nil) async throws -> MintQuoteState {
        let session = try await link(session)
        guard let mint = mintAddress(mintURL) else { throw CashuMintError.invalidResponse }
        guard let escaped = quoteID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: mint + "/v1/mint/quote/bolt11/" + escaped) else {
            throw CashuMintError.invalidResponse
        }
        let (data, http) = try await data(from: url, session: session)
        guard http.statusCode == 200 else { throw CashuMintError.rejected }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let state = parseState(json) else {
            throw CashuMintError.invalidResponse
        }
        return state
    }

    /// Turns an invoice this phone already asked for into notes, once the mint says it is paid.
    public static func redeem(_ quote: MintQuote, session: URLSession? = nil) async throws -> [CashuProof] {
        let session = try await link(session)
        guard let mint = mintAddress(quote.mintURL) else { throw CashuMintError.invalidResponse }
        let keyset = try await activeKeyset(mintURL: mint, unit: quote.unit, session: session)
        guard let outputs = CashuBlind.outputs(amount: quote.amount, keyset: keyset) else {
            throw CashuMintError.invalidResponse
        }
        let body: [String: Any] = [
            "quote": quote.quoteID,
            "outputs": outputs.map { output -> [String: Any] in
                ["amount": output.amount, "id": output.keysetID, "B_": output.blinded]
            }
        ]
        let response = try await post(
            mint: mint,
            path: "v1/mint/bolt11",
            body: body,
            session: session
        )
        guard let signatures = response["signatures"] as? [[String: Any]],
              let proofs = CashuBlind.unblind(outputs, signatures: signatures, keyset: keyset),
              proofs.reduce(0, { $0 + $1.amount }) == quote.amount else {
            throw CashuMintError.invalidResponse
        }
        return proofs
    }

    /// A BOLT11 invoice, with a `lightning:` prefix removed. LNURL stays out: the mint pays an invoice, not a link.
    public static func bolt11(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("lightning:") {
            text = String(text.dropFirst("lightning:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let lower = text.lowercased()
        guard ["lnbc", "lntb", "lntbs", "lnbcrt", "lnsb"].contains(where: { lower.hasPrefix($0) }),
              lower.count >= 20 else { return nil }
        return lower
    }

    /// Asks what the invoice costs, including the fee the mint holds back. The mint is the one that issued the notes.
    public static func meltQuote(mintURL: String, request: String, unit: String = "sat", session: URLSession? = nil) async throws -> MeltQuote {
        guard let invoice = bolt11(request), let mint = mintAddress(mintURL) else { throw CashuMintError.invalidResponse }
        let session = try await link(session)
        let response = try await post(
            mint: mint,
            path: "v1/melt/quote/bolt11",
            body: ["request": invoice, "unit": unit],
            session: session
        )
        guard let quote = parseMeltQuote(mintURL: mint, unit: unit, request: invoice, json: response) else {
            throw CashuMintError.invalidResponse
        }
        return quote
    }

    /// Pays a melt quote. `inputs` must cover the invoice, the fee reserve, and any per-proof fee. Returned proofs are the change.
    public static func melt(quote: MeltQuote, inputs: [CashuProof], session: URLSession? = nil) async throws -> [CashuProof] {
        let session = try await link(session)
        guard let mint = mintAddress(quote.mintURL) else { throw CashuMintError.invalidResponse }
        let keyset = try await activeKeyset(mintURL: mint, unit: quote.unit, session: session)
        let fees = await inputFees(mintURL: mint, unit: quote.unit, session: session)
        let inputFee = proofFee(inputs, fees: fees)
        let total = inputs.reduce(0) { $0 + $1.amount }
        let change = total - quote.amount - quote.feeReserve - inputFee
        guard quote.amount > 0, change >= 0 else { throw CashuMintError.invalidResponse }
        let amounts = CashuBlind.meltOutputs(change: change, feeReserve: quote.feeReserve, denominations: Array(keyset.amounts.keys))
        guard let amounts else { throw CashuMintError.invalidResponse }
        let outputs = amounts.isEmpty ? [] : CashuBlind.outputs(amounts: amounts, keyset: keyset)
        guard let outputs else { throw CashuMintError.invalidResponse }
        var body: [String: Any] = [
            "quote": quote.quoteID,
            "inputs": inputs.map { proof -> [String: Any] in
                ["id": proof.id, "amount": proof.amount, "secret": proof.secret, "C": proof.c]
            }
        ]
        if !outputs.isEmpty {
            body["outputs"] = outputs.map { output -> [String: Any] in
                ["amount": output.amount, "id": output.keysetID, "B_": output.blinded]
            }
        }
        let response = try await post(mint: mint, path: "v1/melt/bolt11", body: body, session: session)
        guard meltPaid(response) else { throw CashuMintError.rejected }
        let signatures = response["change"] as? [[String: Any]] ?? []
        if signatures.isEmpty { return [] }
        guard let proofs = CashuBlind.unblindUsed(outputs, signatures: signatures, keyset: keyset) else {
            throw CashuMintError.invalidResponse
        }
        return proofs
    }

    static func parseMeltQuote(mintURL: String, unit: String, request: String, json: [String: Any]) -> MeltQuote? {
        guard let quoteID = (json["quote"] as? String)?.nonEmpty,
              let amount = jsonAmount(json["amount"]), amount > 0 else { return nil }
        let fee = jsonNonNegative(json["fee_reserve"]) ?? 0
        let invoice = (json["request"] as? String)?.nonEmpty ?? request
        return MeltQuote(
            mintURL: CashuCodec.canonicalMint(mintURL),
            unit: unit,
            quoteID: quoteID,
            amount: amount,
            feeReserve: fee,
            request: invoice
        )
    }

    static func meltPaid(_ json: [String: Any]) -> Bool {
        if let state = (json["state"] as? String)?.uppercased() {
            return state == "PAID"
        }
        if let paid = json["paid"] as? Bool {
            return paid
        }
        return false
    }

    /// Fee in sats for these proofs. `fees` maps a keyset id to its `input_fee_ppk`. Missing ids cost nothing.
    public static func proofFee(_ proofs: [CashuProof], fees: [String: Int]) -> Int {
        let ppk = proofs.reduce(0) { $0 + max(0, fees[$1.id] ?? 0) }
        return (ppk + 999) / 1000
    }

    public static func inputFees(mintURL: String, unit: String, session: URLSession? = nil) async -> [String: Int] {
        guard let session = try? await link(session), let mint = mintAddress(mintURL) else { return [:] }
        guard let url = URL(string: mint + "/v1/keysets") else { return [:] }
        guard let (data, http) = try? await data(from: url, session: session),
              http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return parseFees(json, unit: unit)
    }

    static func parseFees(_ json: [String: Any], unit: String) -> [String: Int] {
        var fees: [String: Int] = [:]
        for entry in json["keysets"] as? [[String: Any]] ?? [] {
            let entryUnit = (entry["unit"] as? String)?.nonEmpty ?? "sat"
            guard entryUnit == unit, let id = (entry["id"] as? String)?.nonEmpty else { continue }
            fees[id] = jsonNonNegative(entry["input_fee_ppk"]) ?? 0
        }
        return fees
    }

    static func parseQuote(mintURL: String, amount: Int, unit: String, json: [String: Any]) -> MintQuote? {
        guard amount > 0,
              let quoteID = (json["quote"] as? String)?.nonEmpty,
              let request = (json["request"] as? String)?.nonEmpty else { return nil }
        return MintQuote(
            mintURL: CashuCodec.canonicalMint(mintURL),
            unit: unit,
            amount: amount,
            quoteID: quoteID,
            request: request,
            expiry: jsonUnix(json["expiry"])
        )
    }

    static func parseState(_ json: [String: Any]) -> MintQuoteState? {
        if let state = (json["state"] as? String)?.uppercased() {
            switch state {
            case "UNPAID", "PENDING": return .unpaid
            case "PAID": return .paid
            case "ISSUED": return .issued
            default: break
            }
        }
        if let paid = json["paid"] as? Bool {
            return paid ? .paid : .unpaid
        }
        return nil
    }

    static func activeKeyset(mintURL: String, unit: String, session: URLSession? = nil) async throws -> MintKeyset {
        let session = try await link(session)
        guard let mint = mintAddress(mintURL) else { throw CashuMintError.invalidResponse }
        guard let url = URL(string: mint + "/v1/keys") else { throw CashuMintError.invalidResponse }
        let (data, http) = try await data(from: url, session: session)
        guard http.statusCode == 200 else { throw CashuMintError.rejected }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CashuMintError.invalidResponse
        }
        guard let keyset = parseKeysets(json, unit: unit) else { throw CashuMintError.invalidResponse }
        return keyset
    }

    static func parseKeysets(_ json: [String: Any], unit: String) -> MintKeyset? {
        let entries = json["keysets"] as? [[String: Any]] ?? []
        for entry in entries {
            let entryUnit = (entry["unit"] as? String)?.nonEmpty ?? "sat"
            guard entryUnit == unit, let id = (entry["id"] as? String)?.nonEmpty,
                  let rawKeys = entry["keys"] as? [String: String] else { continue }
            let amounts = amounts(from: rawKeys)
            if !amounts.isEmpty { return MintKeyset(id: id, unit: entryUnit, amounts: amounts) }
        }
        return nil
    }

    private static func amounts(from keys: [String: String]) -> [Int: String] {
        var amounts: [Int: String] = [:]
        for (amount, key) in keys {
            guard let value = Int(amount), value > 0, Hex.decode(key)?.count == 33 else { continue }
            amounts[value] = key.lowercased()
        }
        return amounts
    }

    private static func post(mint: String, path: String, body: [String: Any], session: URLSession) async throws -> [String: Any] {
        guard let url = URL(string: mint + "/" + path),
              let payload = try? JSONSerialization.data(withJSONObject: body) else {
            throw CashuMintError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = payload
        let (data, http) = try await data(for: request, session: session)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CashuMintError.invalidResponse
        }
        guard http.statusCode == 200 else { throw CashuMintError.rejected }
        return json
    }

    private static func data(from url: URL, session: URLSession) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse else { throw CashuMintError.invalidResponse }
            return (data, http)
        } catch let error as CashuMintError {
            throw error
        } catch {
            throw CashuMintError.unreachable
        }
    }

    private static func data(for request: URLRequest, session: URLSession) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw CashuMintError.invalidResponse }
            return (data, http)
        } catch let error as CashuMintError {
            throw error
        } catch {
            throw CashuMintError.unreachable
        }
    }
}

private func jsonUnix(_ value: Any?) -> Int? {
    let raw: Int?
    if let number = value as? Int {
        raw = number
    } else if let number = value as? NSNumber {
        raw = number.intValue
    } else {
        raw = nil
    }
    guard let raw, raw > 0 else { return nil }
    if raw > 1_000_000_000_000 { return raw / 1000 }
    return raw
}

private func jsonAmount(_ value: Any?) -> Int? {
    guard let number = jsonNonNegative(value), number > 0 else { return nil }
    return number
}

private func jsonNonNegative(_ value: Any?) -> Int? {
    if let number = value as? Int, number >= 0 { return number }
    if let number = value as? NSNumber, number.intValue >= 0 { return number.intValue }
    return nil
}
