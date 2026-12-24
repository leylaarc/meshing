import Foundation

/// A key comparison code. The camera only offers to open a link that has a host.
public enum KeyLink {
    public static func url(for fingerprint: String) -> String {
        "meshing://key/\(fingerprint.lowercased())"
    }

    /// The 32-byte key inside a `meshing` link, or nil when the link has no key.
    public static func fingerprint(in url: URL) -> String? {
        guard url.scheme?.lowercased() == "meshing" else { return nil }
        let raw = url.host?.lowercased() == "key" ? url.path : (url.host ?? url.path)
        let hex = raw.lowercased().filter(\.isHexDigit)
        guard hex.count == 64, Hex.decode(hex)?.count == 32 else { return nil }
        return hex
    }
}
