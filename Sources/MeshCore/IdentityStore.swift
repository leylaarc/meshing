import CryptoKit
import Foundation
import Security

public enum IdentityStore {
    private static let service = "meshing.identity"
    private static let noiseAccount = "noise"
    private static let signingAccount = "signing"

    public static func loadOrCreate(nickname: String) -> DeviceIdentity {
        if let noise = read(noiseAccount),
           let signing = read(signingAccount),
           let noiseKey = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: noise),
           let signingKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: signing) {
            var identity = DeviceIdentity(nickname: nickname, noisePrivate: noiseKey, signingPrivate: signingKey)
            identity.nickname = nickname
            return identity
        }
        let created = DeviceIdentity.generate(nickname: nickname)
        save(created.noisePrivate.rawRepresentation, account: noiseAccount)
        save(created.signingPrivate.rawRepresentation, account: signingAccount)
        return created
    }

    private static func save(_ data: Data, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    private static func read(_ account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }
}
