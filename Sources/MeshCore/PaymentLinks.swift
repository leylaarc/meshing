import Foundation

/// Cashu tokens and Lightning links carried as ordinary chat text, the way BitChat does.
/// The mesh still sends them with `sendText`. A token that fits in 255 bytes is one message.
/// A longer one travels as several `mshc` parts.
public enum PaymentLinks {
    public struct Link: Equatable, Identifiable {
        public enum Kind: Equatable {
            case cashu
            case lightning
        }

        public var kind: Kind
        /// Bare `cashuA…` / `cashuB…` token, or a `lightning:` URI.
        public var value: String

        public var id: String {
            switch kind {
            case .cashu: "cashu:\(value)"
            case .lightning: value
            }
        }
    }

    /// Distinct payment chips in the order they appear, at most `max`.
    public static func chips(in text: String, max: Int = 3) -> [Link] {
        var seen = Set<String>()
        var links: [Link] = []
        for span in spans(in: text) {
            let link = Link(kind: span.kind, value: span.value)
            guard seen.insert(link.id).inserted else { continue }
            links.append(link)
            if links.count == max { break }
        }
        return links
    }

    /// Short chat-list title when the message is only payment links.
    public static func listTitle(for text: String) -> String? {
        let found = spans(in: text)
        guard !found.isEmpty else { return nil }
        var kept = ""
        var index = text.startIndex
        var spanIndex = 0
        while index < text.endIndex {
            if spanIndex < found.count, found[spanIndex].range.lowerBound == index {
                index = found[spanIndex].range.upperBound
                spanIndex += 1
                continue
            }
            kept.append(text[index])
            index = text.index(after: index)
        }
        guard kept.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let kinds = found.reduce(into: [Link.Kind]()) { partial, span in
            if !partial.contains(span.kind) { partial.append(span.kind) }
        }
        if kinds == [.cashu] { return "Cashu" }
        if kinds == [.lightning] { return "Lightning" }
        return "Payment"
    }

    /// Splits chat text the way a private message must travel.
    /// Returns nil when a Cashu token or Lightning link is longer than `limit`, because splitting it would destroy it.
    public static func chunks(_ text: String, limit: Int) -> [String]? {
        guard limit > 0 else { return nil }
        if text.isEmpty { return [] }
        let found = spans(in: text)
        if found.contains(where: { text[$0.range].utf8.count > limit }) {
            return nil
        }
        var parts: [String] = []
        var current = ""
        var index = text.startIndex
        var spanIndex = 0
        while index < text.endIndex {
            if spanIndex < found.count, found[spanIndex].range.lowerBound == index {
                let token = String(text[found[spanIndex].range])
                if current.utf8.count + token.utf8.count > limit, !current.isEmpty {
                    parts.append(current)
                    current = ""
                }
                current += token
                index = found[spanIndex].range.upperBound
                spanIndex += 1
                continue
            }
            let character = String(text[index])
            if current.utf8.count + character.utf8.count > limit {
                if current.isEmpty { return nil }
                parts.append(current)
                current = ""
            }
            current += character
            index = text.index(after: index)
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    private struct Span {
        var kind: Link.Kind
        var range: Range<String.Index>
        var value: String
    }

    private static func spans(in text: String) -> [Span] {
        var found: [Span] = []
        var index = text.startIndex
        while index < text.endIndex {
            if isBoundary(text, at: index), let span = matchCashu(text, at: index) ?? matchLightning(text, at: index) {
                found.append(span)
                index = span.range.upperBound
                continue
            }
            index = text.index(after: index)
        }
        return found
    }

    private static func matchCashu(_ text: String, at index: String.Index) -> Span? {
        if let afterScheme = prefixEnd(text, at: index, "cashu://", caseInsensitive: true)
            ?? prefixEnd(text, at: index, "cashu:", caseInsensitive: true) {
            let tokenEnd = runEnd(text, from: afterScheme) { isCashuChar($0) || $0 == "%" }
            guard tokenEnd > afterScheme,
                  let value = bareCashu(String(text[afterScheme..<tokenEnd])) else { return nil }
            return Span(kind: .cashu, range: index..<tokenEnd, value: value)
        }
        guard prefixEnd(text, at: index, "cashuA", caseInsensitive: false) != nil
                || prefixEnd(text, at: index, "cashuB", caseInsensitive: false) != nil else { return nil }
        let tokenEnd = runEnd(text, from: index) { isCashuChar($0) }
        let raw = String(text[index..<tokenEnd])
        guard raw.count >= 12 else { return nil }
        return Span(kind: .cashu, range: index..<tokenEnd, value: raw)
    }

    private static func matchLightning(_ text: String, at index: String.Index) -> Span? {
        if let afterScheme = prefixEnd(text, at: index, "lightning:", caseInsensitive: true) {
            var end = afterScheme
            while end < text.endIndex, !text[end].isWhitespace, !text[end].isNewline {
                end = text.index(after: end)
            }
            var payload = text[afterScheme..<end]
            while let last = payload.last, trailingDelimiters.contains(last) {
                payload = payload.dropLast()
            }
            guard !payload.isEmpty else { return nil }
            let keptEnd = text.index(afterScheme, offsetBy: payload.count)
            return Span(
                kind: .lightning,
                range: index..<keptEnd,
                value: "lightning:\(normalizeLightning(String(payload)))"
            )
        }
        for hrp in ["lnbcrt", "lntbs", "lnurl", "lnbc", "lntb", "lnsb"] {
            guard let after = prefixEnd(text, at: index, hrp, caseInsensitive: true) else { continue }
            if hrp != "lnurl" {
                guard after < text.endIndex, isASCIIDigit(text[after]) else { return nil }
            }
            var end = after
            while end < text.endIndex, isBech32(text[end]) {
                end = text.index(after: end)
            }
            let raw = String(text[index..<end])
            guard raw.count >= 20 else { return nil }
            if hrp == "lnurl", !raw.lowercased().contains("1") { return nil }
            return Span(kind: .lightning, range: index..<end, value: "lightning:\(raw.lowercased())")
        }
        return nil
    }

    private static func bareCashu(_ raw: String) -> String? {
        var token = raw
        if token.contains("%"), let decoded = token.removingPercentEncoding {
            token = decoded
        }
        token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = token.last, trailingDelimiters.contains(last) {
            token.removeLast()
        }
        guard token.count >= 12 else { return nil }
        guard token.hasPrefix("cashuA") || token.hasPrefix("cashuB") else { return nil }
        guard token.allSatisfy(isCashuChar) else { return nil }
        return token
    }

    private static func runEnd(_ text: String, from index: String.Index, while include: (Character) -> Bool) -> String.Index {
        var end = index
        while end < text.endIndex, include(text[end]) {
            end = text.index(after: end)
        }
        return end
    }

    private static func normalizeLightning(_ payload: String) -> String {
        if payload.contains("@") { return payload }
        let lower = payload.lowercased()
        if lower.contains("://") { return payload }
        for hrp in ["lnbcrt", "lntbs", "lnurl", "lnbc", "lntb", "lnsb"] where lower.hasPrefix(hrp) {
            return lower
        }
        return payload
    }

    private static func isBoundary(_ text: String, at index: String.Index) -> Bool {
        guard index > text.startIndex else { return true }
        let previous = text[text.index(before: index)]
        return !previous.isLetter && !previous.isNumber
    }

    private static func prefixEnd(_ text: String, at index: String.Index, _ prefix: String, caseInsensitive: Bool) -> String.Index? {
        var cursor = index
        for character in prefix {
            guard cursor < text.endIndex else { return nil }
            let found = text[cursor]
            if caseInsensitive {
                guard String(found).lowercased() == String(character).lowercased() else { return nil }
            } else {
                guard found == character else { return nil }
            }
            cursor = text.index(after: cursor)
        }
        return cursor
    }

    private static func isCashuChar(_ character: Character) -> Bool {
        guard let value = character.asciiValue else { return false }
        return (value >= 65 && value <= 90) || (value >= 97 && value <= 122) || (value >= 48 && value <= 57)
            || value == 45 || value == 95 || value == 43 || value == 47 || value == 61 || value == 46
    }

    private static func isBech32(_ character: Character) -> Bool {
        guard let value = character.asciiValue else { return false }
        return (value >= 65 && value <= 90) || (value >= 97 && value <= 122) || (value >= 48 && value <= 57)
    }

    private static func isASCIIDigit(_ character: Character) -> Bool {
        guard let value = character.asciiValue else { return false }
        return value >= 48 && value <= 57
    }

    private static let trailingDelimiters = Set<Character>(".,;:!?\"'`>)]}”’“‘")
}

/// A Cashu token that does not fit in one private message travels as several `mshc` parts.
/// A token that already fits is sent as itself, so BitChat can still read it.
public enum CashuParts {
    public static let marker = "mshc"
    public static let maxParts = 8
    public static let headerBytes = 16

    public static func maxTokenBytes(limit: Int = 255) -> Int {
        let payload = limit - headerBytes
        // A part can give back up to 3 bytes so the cut stays on a character.
        guard payload > 3 else { return 0 }
        return maxParts * (payload - 3)
    }

    /// Messages to put on the mesh. One ordinary token, or numbered parts.
    public static func wire(_ token: String, limit: Int = 255) -> [String]? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > headerBytes else { return nil }
        if trimmed.utf8.count <= limit { return [trimmed] }
        let payload = limit - headerBytes
        guard payload > 3 else { return nil }
        let bytes = Array(trimmed.utf8)
        var bodies: [String] = []
        var offset = 0
        while offset < bytes.count {
            var end = min(offset + payload, bytes.count)
            if end < bytes.count {
                while end > offset && isContinuation(bytes[end]) { end -= 1 }
            }
            guard end > offset, let body = String(bytes: bytes[offset..<end], encoding: .utf8) else { return nil }
            bodies.append(body)
            offset = end
            if bodies.count > maxParts { return nil }
        }
        guard bodies.count >= 2 else { return nil }
        let id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
        return bodies.enumerated().map { index, body in
            marker + id + hex2(bodies.count) + hex2(index) + body
        }
    }

    public static func parse(_ text: String) -> (id: String, count: Int, index: Int, body: String)? {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.hasPrefix(marker) else { return nil }
        let bytes = Array(raw.utf8)
        guard bytes.count >= headerBytes else { return nil }
        let header = String(bytes: bytes[0..<headerBytes], encoding: .utf8) ?? ""
        guard header.count == headerBytes else { return nil }
        let idStart = header.index(header.startIndex, offsetBy: marker.count)
        let idEnd = header.index(idStart, offsetBy: 8)
        let countEnd = header.index(idEnd, offsetBy: 2)
        let indexEnd = header.index(countEnd, offsetBy: 2)
        let id = String(header[idStart..<idEnd]).lowercased()
        guard let count = Int(header[idEnd..<countEnd], radix: 16),
              let index = Int(header[countEnd..<indexEnd], radix: 16),
              count >= 2, count <= maxParts, index >= 0, index < count,
              id.count == 8, id.allSatisfy(\.isHexDigit) else { return nil }
        let body = String(bytes: bytes[headerBytes...], encoding: .utf8) ?? ""
        return (id, count, index, body)
    }

    public static func join(_ parts: [(index: Int, body: String)], count: Int) -> String? {
        guard count >= 2, parts.count == count else { return nil }
        let byIndex = Dictionary(uniqueKeysWithValues: parts.map { ($0.index, $0.body) })
        guard byIndex.count == count else { return nil }
        var token = ""
        for index in 0..<count {
            guard let piece = byIndex[index] else { return nil }
            token += piece
        }
        guard token.hasPrefix("cashuA") || token.hasPrefix("cashuB") else { return nil }
        return token
    }

    private static func hex2(_ value: Int) -> String {
        String(format: "%02x", value)
    }

    /// True when this byte continues a character that started earlier.
    private static func isContinuation(_ byte: UInt8) -> Bool {
        byte & 0xC0 == 0x80
    }
}

public struct CashuPartBox {
    private var bodies: [String: [Int: String]] = [:]
    private var counts: [String: Int] = [:]

    public init() {}

    public mutating func add(_ text: String) -> String? {
        guard let part = CashuParts.parse(text) else { return nil }
        if let known = counts[part.id], known != part.count { return nil }
        counts[part.id] = part.count
        bodies[part.id, default: [:]][part.index] = part.body
        let pieces = bodies[part.id] ?? [:]
        guard pieces.count == part.count else { return nil }
        let token = CashuParts.join(pieces.map { (index: $0.key, body: $0.value) }, count: part.count)
        bodies[part.id] = nil
        counts[part.id] = nil
        return token
    }
}
