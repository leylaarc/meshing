import SwiftUI

enum MeshingTheme {
    static let background = Color.black
    static let surface = Color(red: 0.11, green: 0.15, blue: 0.20)
    static let surfaceRaised = Color(red: 0.15, green: 0.20, blue: 0.27)
    static let accent = Color(red: 0.62, green: 0.82, blue: 1.0)
    static let outgoing = Color(red: 0.62, green: 0.82, blue: 1.0)
    static let outgoingText = Color(red: 0.07, green: 0.12, blue: 0.20)
    static let incoming = Color(red: 0.16, green: 0.22, blue: 0.30)
    static let text = Color.white
    static let muted = Color(red: 0.68, green: 0.76, blue: 0.84)
    static let line = Color(red: 0.62, green: 0.82, blue: 1.0).opacity(0.18)
    static let unread = Color(red: 0.62, green: 0.82, blue: 1.0)
    static let screenInset: CGFloat = 20
    static let avatar: CGFloat = 48
    static let bubbleRadius: CGFloat = 18
}

struct UnreadBadge: View {
    let count: Int

    var body: some View {
        Text(count > 99 ? "99+" : "\(count)")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(MeshingTheme.outgoingText)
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
                    .foregroundStyle(MeshingTheme.outgoingText)
            }
            .overlay {
                Circle().stroke(MeshingTheme.accent.opacity(0.45), lineWidth: 1)
            }
    }

    private var color: Color {
        let palette: [Color] = [
            Color(red: 0.62, green: 0.80, blue: 0.98),
            Color(red: 0.74, green: 0.87, blue: 1.0),
            Color(red: 0.55, green: 0.75, blue: 0.95),
            Color(red: 0.80, green: 0.89, blue: 0.98),
            Color(red: 0.66, green: 0.84, blue: 0.93)
        ]
        let index = abs(title.hashValue) % palette.count
        return palette[index]
    }
}
