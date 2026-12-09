import Foundation

/// A signed payment the mesh already delivered. The mesh does not know how to settle it.
public struct HeldPayment: Equatable, Sendable {
    public var messageID: String
    public var asset: String
    public var note: String
    public var signedPayload: Data

    public init(messageID: String, asset: String, note: String, signedPayload: Data) {
        self.messageID = messageID
        self.asset = asset
        self.note = note
        self.signedPayload = signedPayload
    }
}

public enum PaymentReceipt {
    private static let outboxPrefix = "receipt:"

    public static func outboxID(for messageID: String) -> String {
        outboxPrefix + messageID
    }

    public static func messageID(fromOutboxID id: String) -> String? {
        guard id.hasPrefix(outboxPrefix) else { return nil }
        let messageID = String(id.dropFirst(outboxPrefix.count))
        return messageID.isEmpty ? nil : messageID
    }
}

public enum PaymentHandoff {
    /// Asks `submit` only when this phone has internet.
    /// A `false` result leaves that payment for a later try. The caller drops accepted ids.
    public static func attempt(
        _ payments: [HeldPayment],
        online: Bool,
        submit: (HeldPayment) -> Bool
    ) -> [String] {
        guard online else { return [] }
        var accepted: [String] = []
        for payment in payments where submit(payment) {
            accepted.append(payment.messageID)
        }
        return accepted
    }
}
