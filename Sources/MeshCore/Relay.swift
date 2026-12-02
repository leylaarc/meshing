import Foundation

struct RelayDecision: Equatable {
    var shouldRelay: Bool
    var newTTL: UInt8
}

/// Flood control aligned with BitChat's relay rules for the packet types Meshing uses.
enum RelayPolicy {
    static let defaultTTL: UInt8 = 7
    static let highDegreeThreshold = 6

    static func decide(
        ttl: UInt8,
        senderIsSelf: Bool,
        recipientIsSelf: Bool,
        isHandshake: Bool,
        isDirectedEncrypted: Bool,
        isFragment: Bool,
        isDirectedFragment: Bool,
        isAnnounce: Bool,
        isRequestSync: Bool,
        degree: Int
    ) -> RelayDecision {
        let ttlCap = min(ttl, defaultTTL)
        if isRequestSync || ttlCap <= 1 || senderIsSelf || recipientIsSelf {
            return RelayDecision(shouldRelay: false, newTTL: ttlCap)
        }
        if isHandshake || isDirectedFragment || isDirectedEncrypted {
            return RelayDecision(shouldRelay: true, newTTL: ttlCap &- 1)
        }
        if isFragment {
            let cap: UInt8 = degree >= highDegreeThreshold ? 5 : defaultTTL
            let limited = min(ttlCap, cap)
            guard limited > 1 else { return RelayDecision(shouldRelay: false, newTTL: limited) }
            return RelayDecision(shouldRelay: true, newTTL: limited &- 1)
        }
        let limit: UInt8
        if degree >= highDegreeThreshold {
            limit = max(2, min(ttlCap, 5))
        } else if degree <= 2 {
            limit = ttlCap
        } else {
            let preferred: UInt8 = isAnnounce ? 7 : 6
            limit = max(2, min(ttlCap, preferred))
        }
        return RelayDecision(shouldRelay: true, newTTL: limit &- 1)
    }
}
