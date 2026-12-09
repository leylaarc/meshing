import Foundation
import Security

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

enum CashuBlind {
    static func outputs(amount: Int, keyset: MintKeyset) -> [BlindedOutput]? {
        guard let parts = split(amount, denominations: Array(keyset.amounts.keys)) else { return nil }
        var blinded: [BlindedOutput] = []
        for value in parts {
            guard let point = blind(keysetID: keyset.id, amount: value) else { return nil }
            blinded.append(point)
        }
        return blinded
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
    public static func swap(mintURL: String, unit: String, inputs: [CashuProof], session: URLSession = .shared) async throws -> [CashuProof] {
        let mint = CashuCodec.canonicalMint(mintURL)
        let keyset = try await activeKeyset(mintURL: mint, unit: unit, session: session)
        guard let outputs = CashuBlind.outputs(amount: inputs.reduce(0) { $0 + $1.amount }, keyset: keyset) else {
            throw CashuMintError.invalidResponse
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

    static func activeKeyset(mintURL: String, unit: String, session: URLSession = .shared) async throws -> MintKeyset {
        let mint = CashuCodec.canonicalMint(mintURL)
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

private func jsonAmount(_ value: Any?) -> Int? {
    if let number = value as? Int, number > 0 { return number }
    if let number = value as? NSNumber, number.intValue > 0 { return number.intValue }
    return nil
}
