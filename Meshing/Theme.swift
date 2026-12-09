import SwiftUI

enum MeshingTheme {
    static let background = Color.black
    static let surface = Color(white: 0.08)
    static let surfaceRaised = Color(white: 0.13)
    static let accent = Color(red: 0.62, green: 0.82, blue: 1.0)
    static let outgoing = Color(red: 0.55, green: 0.76, blue: 0.98)
    static let outgoingText = Color(red: 0.06, green: 0.12, blue: 0.22)
    static let incoming = Color(white: 0.14)
    static let text = Color.white
    static let muted = Color(white: 0.62)
    static let line = Color.white.opacity(0.08)
    static let unread = Color(red: 0.17, green: 0.42, blue: 0.93)
    static let screenInset: CGFloat = 20
}

struct UnreadBadge: View {
    let count: Int

    var body: some View {
        Text(count > 99 ? "99+" : "\(count)")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, count > 9 ? 5 : 0)
            .frame(minWidth: 20, minHeight: 20)
            .background(MeshingTheme.unread, in: Capsule())
            .accessibilityLabel(count == 1 ? "1 new message" : "\(count) new messages")
    }
}

struct Avatar: View {
    let title: String
    var size: CGFloat = 48

    var body: some View {
        let letter = title.first.map { String($0).uppercased() } ?? "?"
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .overlay {
                Text(letter)
                    .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            }
            .overlay {
                Circle().stroke(Color.white.opacity(0.12), lineWidth: 1)
            }
    }

    private var color: Color {
        let palette: [Color] = [
            Color(red: 0.25, green: 0.45, blue: 0.72),
            Color(red: 0.20, green: 0.38, blue: 0.58),
            Color(red: 0.32, green: 0.48, blue: 0.62),
            Color(red: 0.28, green: 0.36, blue: 0.55),
            Color(red: 0.22, green: 0.42, blue: 0.66)
        ]
        let index = abs(title.hashValue) % palette.count
        return palette[index]
    }
}
