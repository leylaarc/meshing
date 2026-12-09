import SwiftUI

struct OnboardingView: View {
    @ObservedObject var model: AppModel
    var review = false
    var onClose: () -> Void = {}
    @State private var page = 0
    @State private var name = ""

    var body: some View {
        VStack(spacing: 0) {
            if review {
                HStack {
                    Text("How it works")
                        .font(.headline)
                    Spacer()
                    Button("Close", action: onClose)
                        .font(.subheadline)
                }
                .padding(.horizontal, 24)
                .padding(.top, 16)
            }

            TabView(selection: $page) {
                intro.tag(0)
                range.tag(1)
                if !review {
                    nameStep.tag(2)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            HStack(spacing: 8) {
                ForEach(0..<pageCount, id: \.self) { index in
                    Capsule()
                        .fill(index == page ? MeshingTheme.accent : MeshingTheme.line)
                        .frame(width: index == page ? 22 : 8, height: 8)
                }
            }
            .padding(.bottom, 8)

            Button(action: advance) {
                Text(page == pageCount - 1 ? (review ? "Done" : "Start meshing") : "Continue")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            }
            .buttonStyle(.borderedProminent)
            .tint(MeshingTheme.accent)
            .foregroundStyle(.black)
            .disabled(!review && page == pageCount - 1 && trimmedName.isEmpty)
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
        }
        .background(MeshingTheme.background.ignoresSafeArea())
        .foregroundStyle(MeshingTheme.text)
    }

    private var intro: some View {
        pageScroll {
            Text("Messages with no network")
                .font(.system(size: 34, weight: .bold, design: .rounded))
            Text("Meshing carries a chat from phone to phone over Bluetooth. Wi-Fi and mobile data can both be off.")
                .font(.body)
                .foregroundStyle(MeshingTheme.muted)
            factGroup {
                fact("No account", detail: "A name and a key on this phone. Nothing to sign up for.", symbol: "person.crop.circle")
                fact("Private by default", detail: "The person you write can read it. Phones in the middle only pass it on.", symbol: "lock")
                fact("You help the mesh", detail: "Your phone relays other people’s encrypted messages. You cannot open them.", symbol: "arrow.triangle.branch")
                fact("Short notes", detail: "One message holds \(PrivateMessageLimit.bytes) bytes, about a sentence. A longer note arrives as several messages.", symbol: "text.alignleft")
            }
        }
    }

    private var range: some View {
        pageScroll {
            Text("How far a message goes")
                .font(.system(size: 34, weight: .bold, design: .rounded))
            Text("Each hop is one phone passing the message along. More phones nearby means a longer reach.")
                .font(.body)
                .foregroundStyle(MeshingTheme.muted)
            HopDiagram()
            factGroup {
                fact("Same room", detail: "Direct Bluetooth, usually a few steps to across a room.", symbol: "person.2")
                fact("Down the hall", detail: "One phone in between is enough to reach the next room.", symbol: "door.left.hand.open")
                fact("Through a building", detail: "Up to 7 hops when people are spread between you and them.", symbol: "building.2")
                fact("Locking is fine", detail: "A locked phone keeps people it has already reached and notifies you when a message arrives. Finding someone new needs one phone open. Force-quitting Meshing stops it.", symbol: "iphone")
            }
        }
    }

    private var nameStep: some View {
        pageScroll {
            Text("What nearby phones see")
                .font(.system(size: 34, weight: .bold, design: .rounded))
            Text("This is a label, not an ID. Anyone nearby can pick any name. Compare keys in person only if the chat is sensitive. From far away, the name stays just a name.")
                .font(.body)
                .foregroundStyle(MeshingTheme.muted)
            VStack(alignment: .leading, spacing: 8) {
                Text("Your name")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MeshingTheme.accent)
                TextField("Ada", text: $name)
                    .textInputAutocapitalization(.words)
                    .submitLabel(.done)
                    .padding(14)
                    .background(MeshingTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12).stroke(MeshingTheme.accent.opacity(0.35), lineWidth: 1)
                    }
            }
            Label("Leave Bluetooth on. Meshing needs it to find people and to pass messages along.", systemImage: "dot.radiowaves.left.and.right")
                .font(.subheadline)
                .foregroundStyle(MeshingTheme.muted)
        }
    }

    private func pageScroll<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func factGroup<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeshingTheme.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16).stroke(MeshingTheme.line, lineWidth: 1)
        }
    }

    private func fact(_ title: String, detail: String, symbol: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(MeshingTheme.accent)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(MeshingTheme.muted)
            }
        }
    }

    private var pageCount: Int { review ? 2 : 3 }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func advance() {
        if page < pageCount - 1 {
            withAnimation { page += 1 }
        } else if review {
            onClose()
        } else {
            model.finishOnboarding(name: trimmedName)
        }
    }
}

struct NameTagSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("Nearby phones see this name. It is a label, not an ID. Anyone nearby can choose any name.")
                    .font(.subheadline)
                    .foregroundStyle(MeshingTheme.muted)
                TextField("Ada", text: $name)
                    .textInputAutocapitalization(.words)
                    .submitLabel(.done)
                    .padding(14)
                    .background(MeshingTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12).stroke(MeshingTheme.accent.opacity(0.35), lineWidth: 1)
                    }
                    .onSubmit(save)
                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(MeshingTheme.background)
            .navigationTitle("Your name")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(MeshingTheme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(trimmed.isEmpty)
                }
            }
        }
        .foregroundStyle(MeshingTheme.text)
        .onAppear {
            if name.isEmpty { name = model.store.nickname }
        }
    }

    private var trimmed: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save() {
        guard !trimmed.isEmpty else { return }
        model.updateName(trimmed)
        dismiss()
    }
}

private struct HopDiagram: View {
    var body: some View {
        HStack(spacing: 0) {
            node("You")
            link
            node("Phone")
            link
            node("Them")
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .background(MeshingTheme.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16).stroke(MeshingTheme.line, lineWidth: 1)
        }
    }

    private func node(_ title: String) -> some View {
        VStack(spacing: 6) {
            Circle()
                .fill(MeshingTheme.accent.opacity(0.18))
                .frame(width: 28, height: 28)
                .overlay {
                    Circle().stroke(MeshingTheme.accent, lineWidth: 1.5)
                }
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(MeshingTheme.muted)
        }
    }

    private var link: some View {
        Rectangle()
            .fill(MeshingTheme.accent.opacity(0.7))
            .frame(height: 1)
            .padding(.bottom, 16)
    }
}
