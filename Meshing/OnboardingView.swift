import SwiftUI

struct OnboardingView: View {
    @ObservedObject var model: AppModel
    @State private var page = 0
    @State private var name = ""

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                intro.tag(0)
                range.tag(1)
                nameStep.tag(2)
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
                Text(page == pageCount - 1 ? "Start meshing" : "Continue")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            }
            .buttonStyle(.borderedProminent)
            .tint(MeshingTheme.accent)
            .foregroundStyle(.black)
            .disabled(page == pageCount - 1 && trimmedName.isEmpty)
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
        }
        .background(MeshingTheme.background.ignoresSafeArea())
        .foregroundStyle(MeshingTheme.text)
    }

    private var intro: some View {
        pageScroll {
            SignalMark()
            Text("Messages with no network")
                .font(.system(size: 34, weight: .bold, design: .rounded))
            Text("Chats go phone to phone over Bluetooth. No account. Wi-Fi and mobile data can be off.")
                .font(.body)
                .foregroundStyle(MeshingTheme.muted)
            Label("You can send payments in a chat.", systemImage: "bolt")
                .font(.body)
                .foregroundStyle(MeshingTheme.muted)
        }
    }

    private var range: some View {
        pageScroll {
            Text("Nearby phones pass it on")
                .font(.system(size: 34, weight: .bold, design: .rounded))
            Text("More phones nearby means a longer reach, up to 7 hops.")
                .font(.body)
                .foregroundStyle(MeshingTheme.muted)
            HopDiagram(signal: true)
            Label("Leave Bluetooth on.", systemImage: "dot.radiowaves.left.and.right")
                .font(.body)
                .foregroundStyle(MeshingTheme.muted)
        }
    }

    private var nameStep: some View {
        pageScroll {
            Text("Your name")
                .font(.system(size: 34, weight: .bold, design: .rounded))
            Text("This is what nearby phones see. Anyone can pick any name.")
                .font(.body)
                .foregroundStyle(MeshingTheme.muted)
            TextField("Ada", text: $name)
                .textInputAutocapitalization(.words)
                .submitLabel(.done)
                .padding(14)
                .background(MeshingTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12).stroke(MeshingTheme.accent.opacity(0.35), lineWidth: 1)
                }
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

    private var pageCount: Int { 3 }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func advance() {
        if page < pageCount - 1 {
            withAnimation { page += 1 }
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
        .foregroundStyle(MeshingTheme.text)
        .navigationTitle("Your name")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(MeshingTheme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save)
                    .disabled(trimmed.isEmpty)
            }
        }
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

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingErase = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    settingsLink {
                        NameTagSheet(model: model)
                    } label: {
                        menuRow("Your name", value: model.store.nickname, symbol: "person.crop.circle")
                    }
                } header: {
                    sectionTitle("This phone")
                }

                Section {
                    settingsLink {
                        MessagesGuide()
                    } label: {
                        menuRow("Messages with no network", symbol: "dot.radiowaves.left.and.right")
                    }
                    settingsLink {
                        RangeGuide()
                    } label: {
                        menuRow("How far a message goes", symbol: "point.3.connected.trianglepath.dotted")
                    }
                    settingsLink {
                        PaymentsGuide(model: model)
                    } label: {
                        menuRow("Bitcoin in a chat", value: satLabel, symbol: "bolt")
                    }
                } header: {
                    sectionTitle("How it works")
                }

                Section {
                    Button(role: .destructive) {
                        confirmingErase = true
                    } label: {
                        menuRow("Delete everything", symbol: "trash", destructive: true)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(MeshingTheme.surface)
                    .listRowSeparatorTint(MeshingTheme.line)
                } footer: {
                    Text("Removes chats, blocked phones, your name, this phone’s keys, and any bitcoin notes. They cannot be brought back.")
                        .font(.caption)
                        .foregroundStyle(MeshingTheme.muted)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(MeshingTheme.background)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(MeshingTheme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .confirmationDialog(eraseTitle, isPresented: $confirmingErase, titleVisibility: .visible) {
                Button("Delete everything", role: .destructive) {
                    model.eraseEverything()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(eraseMessage)
            }
        }
        .foregroundStyle(MeshingTheme.text)
    }

    private var sats: Int { model.wallet.spendable() }

    private var satLabel: String { "\(sats.formatted()) sats" }

    private var eraseTitle: String {
        sats > 0 ? "Delete everything, including \(sats.formatted()) sats?" : "Delete everything on this phone?"
    }

    private var eraseMessage: String {
        if sats > 0 {
            "Chats, blocked phones, your name, and this phone’s keys are removed. The bitcoin notes are removed too. There is no account, and they cannot be brought back. Cash them out or send them on first if you still want them."
        } else {
            "Chats, blocked phones, your name, and this phone’s keys are removed. They cannot be brought back."
        }
    }

    private func settingsLink<Destination: View>(@ViewBuilder destination: () -> Destination, @ViewBuilder label: () -> some View) -> some View {
        NavigationLink(destination: destination, label: label)
            .listRowBackground(MeshingTheme.surface)
            .listRowSeparatorTint(MeshingTheme.line)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(MeshingTheme.muted)
            .textCase(nil)
    }

    private func menuRow(_ title: String, value: String? = nil, symbol: String, destructive: Bool = false) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(destructive ? Color(red: 1, green: 0.38, blue: 0.35) : MeshingTheme.accent)
                .frame(width: 28)
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(destructive ? Color(red: 1, green: 0.38, blue: 0.35) : MeshingTheme.text)
            Spacer(minLength: 8)
            if let value {
                Text(value)
                    .font(.body)
                    .foregroundStyle(MeshingTheme.muted)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

private struct MessagesGuide: View {
    var body: some View {
        GuideScroll {
            Text("Messages with no network")
                .font(.system(size: 34, weight: .bold, design: .rounded))
            Text("Meshing carries a chat from phone to phone over Bluetooth. Wi-Fi and mobile data can both be off.")
                .font(.body)
                .foregroundStyle(MeshingTheme.muted)
            FactGroup {
                FactBlock(title: "No account", detail: "A name and a key on this phone. Nothing to sign up for. Anyone nearby can pick any name. Compare keys in person if the chat is sensitive.", symbol: "person.crop.circle")
                FactBlock(title: "Private by default", detail: "The person you write can read it. Phones in the middle only pass it on.", symbol: "lock")
                FactBlock(title: "You help the mesh", detail: "Your phone relays other people’s encrypted messages. You cannot open them.", symbol: "arrow.triangle.branch")
                FactBlock(title: "Short notes", detail: "One message holds \(PrivateMessageLimit.bytes) bytes, about a sentence. A longer note arrives as several messages.", symbol: "text.alignleft")
            }
        }
        .navigationTitle("Messages")
    }
}

private struct RangeGuide: View {
    var body: some View {
        GuideScroll {
            Text("How far a message goes")
                .font(.system(size: 34, weight: .bold, design: .rounded))
            Text("Each hop is one phone passing the message along. More phones nearby means a longer reach.")
                .font(.body)
                .foregroundStyle(MeshingTheme.muted)
            HopDiagram()
            FactGroup {
                FactBlock(title: "Same room", detail: "Direct Bluetooth, usually a few steps to across a room.", symbol: "person.2")
                FactBlock(title: "Down the hall", detail: "One phone in between is enough to reach the next room.", symbol: "door.left.hand.open")
                FactBlock(title: "Through a building", detail: "Up to 7 hops when people are spread between you and them.", symbol: "building.2")
                FactBlock(title: "Locking is fine", detail: "A locked phone keeps people it has already reached and notifies you when a message arrives. Finding someone new needs one phone open. Force-quitting Meshing stops it.", symbol: "iphone")
            }
        }
        .navigationTitle("Range")
    }
}

private struct PaymentsGuide: View {
    @ObservedObject var model: AppModel

    var body: some View {
        GuideScroll {
            Text("\(model.wallet.spendable().formatted()) sats")
                .font(.system(size: 34, weight: .bold, design: .rounded))
            Text("Bitcoin on this phone. 1,000 sats is 45 cents when bitcoin is $45,000.")
                .font(.body)
                .foregroundStyle(MeshingTheme.muted)
            Text("Bitcoin in a chat")
                .font(.title2.weight(.semibold))
            Text("Tap the bolt in a chat. The number above is what is on this phone. Sending it to someone nearby works with Wi-Fi and mobile data off. Putting bitcoin on the phone, and taking it off, needs the internet.")
                .font(.body)
                .foregroundStyle(MeshingTheme.muted)
            FactGroup {
                FactBlock(title: "What a sat is", detail: "A sat is a tiny piece of a bitcoin. One bitcoin is 100 million sats. At $45,000 a bitcoin, 1,000 sats is about 45 cents and 2,000 sats is about 90 cents. A dollar is a little over 2,000 sats. The dollar amount moves when the bitcoin price moves.", symbol: "dollarsign")
                FactBlock(title: "Notes, not the bitcoin", detail: "This phone holds notes. A separate place holds the bitcoin those notes stand for. Delete everything in Settings, delete this app, erase this phone, or move to a new phone and the notes are gone. There is no account, and they cannot be brought back. Cash them out or send them on first.", symbol: "exclamationmark.triangle")
                FactBlock(title: "The link, the first time", detail: "Add asks for a link only when this phone has no bitcoin yet. You get that link from the place that will hold the bitcoin. A Lightning wallet, such as Wallet of Satoshi, does not have it. This phone does not pick one. After you add some, or after someone sends you some, Add uses the same place.", symbol: "link")
                FactBlock(title: "Add", detail: "Enter an amount and tap Get invoice. Pay that invoice in a Lightning wallet, then come back and tap Check. The number goes up. Pay the invoice already on screen, or tap Discard. A new invoice will not see a payment you already sent.", symbol: "plus")
                FactBlock(title: "Send", detail: "Enter an amount and tap Send. It goes out as a chat message. They tap the chip that says Cashu to keep it. The chip on the message you sent does not do that. If the notes on this phone do not add up to the amount, it asks that same place to make the right amount first. That needs internet, and a small fee can come out.", symbol: "paperplane")
                FactBlock(title: "On their phone", detail: "The sats are on their phone as soon as they tap the chip. Until that phone can reach the internet, the chip says On the way, and they cannot send those sats on.", symbol: "arrow.down.circle")
                FactBlock(title: "Cash out", detail: "In a Lightning wallet, make an invoice and paste it here. This phone pays it from the bitcoin already here. The person who made the invoice does not need this app. This step needs internet, and a small fee can come out.", symbol: "bolt")
            }
        }
        .navigationTitle("Bitcoin")
    }
}

private struct GuideScroll<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(MeshingTheme.background)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(MeshingTheme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
    }
}

private struct FactGroup<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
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
}

private struct FactBlock: View {
    let title: String
    let detail: String
    let symbol: String

    var body: some View {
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
}

private struct SignalMark: View {
    var body: some View {
        HStack(spacing: 10) {
            node
            SignalWaves()
                .frame(maxWidth: .infinity)
                .frame(height: 72)
            node
        }
        .padding(.vertical, 22)
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity)
        .background(MeshingTheme.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16).stroke(MeshingTheme.line, lineWidth: 1)
        }
        .accessibilityHidden(true)
    }

    private var node: some View {
        Circle()
            .fill(MeshingTheme.accent.opacity(0.18))
            .frame(width: 28, height: 28)
            .overlay {
                Circle().stroke(MeshingTheme.accent, lineWidth: 1.5)
            }
    }
}

private struct SignalWaves: View {
    var body: some View {
        ZStack {
            ForEach(0..<3, id: \.self) { index in
                SignalArc(spread: 0.46 + CGFloat(index) * 0.27)
                    .stroke(
                        MeshingTheme.accent.opacity(0.35 + Double(index) * 0.22),
                        style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
                    )
            }
        }
    }
}

private struct SignalArc: Shape {
    var spread: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let radius = max(min(rect.width - 2, rect.height / 2 - 2) * spread, 1)
        path.addArc(
            center: CGPoint(x: rect.minX, y: rect.midY),
            radius: radius,
            startAngle: .degrees(-48),
            endAngle: .degrees(48),
            clockwise: false
        )
        return path
    }
}

private struct HopDiagram: View {
    var signal = false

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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("You, a phone in between, then them.")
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

    @ViewBuilder
    private var link: some View {
        if signal {
            SignalWaves()
                .frame(height: 28)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 16)
        } else {
            Rectangle()
                .fill(MeshingTheme.accent.opacity(0.7))
                .frame(height: 1)
                .padding(.bottom, 16)
        }
    }
}
