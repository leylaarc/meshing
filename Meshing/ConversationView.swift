import MeshCore
import SwiftUI
import UIKit

struct ConversationView: View {
    @ObservedObject var model: AppModel
    let peerHex: String
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var showingRetention = false
    @State private var confirmingDelete = false
    @State private var confirmingBlock = false
    @State private var showingPay = false
    @State private var showingPeople = false

    private var thread: StoredThread? {
        model.store.thread(for: peerHex)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        if thread?.isGroup == true {
                            Text(memberLine)
                                .font(.caption)
                                .foregroundStyle(MeshingTheme.muted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.bottom, 4)
                        }
                        ForEach(grouped, id: \.day) { group in
                            Text(group.day)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(MeshingTheme.accent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(MeshingTheme.accent.opacity(0.14), in: Capsule())
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                            ForEach(group.messages) { message in
                                bubble(message)
                                    .id(message.id)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .onChange(of: thread?.messages.count) { _, _ in
                    if let last = thread?.messages.last?.id {
                        withAnimation { proxy.scrollTo(last, anchor: .bottom) }
                    }
                }
            }
            composer
        }
        .background(MeshingTheme.background)
        .navigationTitle(thread?.title ?? "Chat")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(MeshingTheme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Disappearing messages") { showingRetention = true }
                    Button("Archive") {
                        model.store.archiveThread(peerHex)
                        dismiss()
                    }
                    Button("Delete chat", role: .destructive) { confirmingDelete = true }
                    if thread?.isGroup == true {
                        Button("People") { showingPeople = true }
                        Button("Leave group", role: .destructive) { confirmingBlock = true }
                    } else {
                        Button("Block", role: .destructive) { confirmingBlock = true }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("Chat options")
            }
        }
        .confirmationDialog("Delete this chat?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete chat", role: .destructive) {
                model.store.deleteThread(peerHex)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Messages in this chat are removed from this phone. \(thread?.title ?? "They") can still reach you.")
        }
        .confirmationDialog(thread?.isGroup == true ? "Leave this group?" : "Block \(thread?.title ?? "this phone")?", isPresented: $confirmingBlock, titleVisibility: .visible) {
            Button(thread?.isGroup == true ? "Leave group" : "Block", role: .destructive) {
                if thread?.isGroup == true {
                    model.store.deleteThread(peerHex)
                } else {
                    model.store.block(peerHex: peerHex, name: thread?.title ?? "Phone")
                }
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(thread?.isGroup == true
                 ? "This group is removed from this phone. The others are not told."
                 : "This chat is removed. Later messages from this phone stay hidden, and they are not told.")
        }
        .foregroundStyle(MeshingTheme.text)
        .onAppear { model.beginViewing(peerHex) }
        .onDisappear { model.endViewing(peerHex) }
        .sheet(isPresented: $showingRetention) {
            RetentionSheet(current: thread?.retentionRule ?? .keep) { choice in
                model.store.setRetention(peerHex: peerHex, choice)
                showingRetention = false
            }
            .presentationDetents([.medium])
            .presentationBackground(MeshingTheme.background)
        }
        .sheet(isPresented: $showingPeople) {
            GroupPeopleSheet(members: thread?.members ?? [], isThisPhone: model.isThisPhone) { member in
                model.stopSending(to: member.id, in: peerHex)
            }
            .presentationDetents([.medium])
            .presentationBackground(MeshingTheme.background)
        }
        .sheet(isPresented: $showingPay) {
            PaySheet(model: model) { amount, memo in
                if let error = await model.sendCashu(amount: amount, memo: memo, to: peerHex) {
                    return error
                }
                showingPay = false
                return nil
            }
            .presentationDetents([.medium, .large])
            .presentationBackground(MeshingTheme.background)
        }
    }

    private var composer: some View {
        VStack(spacing: 6) {
            if let rule = thread?.retentionRule, rule != .keep {
                Text(rule.detail)
                    .font(.caption2)
                    .foregroundStyle(MeshingTheme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if parts == nil {
                Text("A Cashu token or Lightning link has to fit in one message (\(PrivateMessageLimit.bytes) bytes).")
                    .font(.caption2)
                    .foregroundStyle(MeshingTheme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let parts, parts.count > 1 {
                Text("This arrives as \(parts.count) messages. Each one holds up to \(PrivateMessageLimit.bytes) bytes.")
                    .font(.caption2)
                    .foregroundStyle(MeshingTheme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(alignment: .bottom, spacing: 8) {
                Button { showingPay = true } label: {
                    Image(systemName: "bolt.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(MeshingTheme.accent)
                        .frame(width: 32, height: 32)
                        .background(MeshingTheme.surfaceRaised, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Sats")
                TextField("Message", text: $draft, axis: .vertical)
                    .font(.body)
                    .lineLimit(1...4)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(MeshingTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 22))
                    .overlay {
                        RoundedRectangle(cornerRadius: 22)
                            .stroke(MeshingTheme.accent.opacity(0.35), lineWidth: 1)
                    }
                    .foregroundStyle(MeshingTheme.text)
                Button {
                    model.send(text: draft, to: peerHex)
                    draft = ""
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.body.weight(.bold))
                        .foregroundStyle(canSend ? MeshingTheme.outgoingText : MeshingTheme.muted)
                        .frame(width: 38, height: 38)
                        .background(Circle().fill(canSend ? MeshingTheme.accent : MeshingTheme.surfaceRaised))
                }
                .disabled(!canSend)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(MeshingTheme.background)
        .overlay(alignment: .top) {
            Rectangle().fill(MeshingTheme.accent.opacity(0.22)).frame(height: 1)
        }
    }

    private var memberLine: String {
        let names = thread?.members.map(\.name).filter { !$0.isEmpty } ?? []
        return names.joined(separator: ", ")
    }

    private var canSend: Bool {
        guard let parts else { return false }
        return !parts.isEmpty
    }

    private var parts: [String]? {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        return AppModel.chunks(text)
    }

    private func bubble(_ message: StoredMessage) -> some View {
        let links = message.kind == "text" || message.kind == "group"
            ? PaymentLinks.chips(in: message.text)
            : []
        return HStack(alignment: .bottom) {
            if message.outgoing { Spacer(minLength: 48) }
            VStack(alignment: message.outgoing ? .trailing : .leading, spacing: 4) {
                VStack(alignment: .leading, spacing: 2) {
                    if let sender = message.sender, !message.outgoing {
                        Text(sender)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(message.outgoing ? MeshingTheme.outgoingText : MeshingTheme.accent)
                    }
                    if message.kind == "payment" {
                        Label(message.asset ?? "Payment", systemImage: "arrow.left.arrow.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(message.outgoing ? MeshingTheme.outgoingText : MeshingTheme.accent)
                        Text(message.text.isEmpty ? "Signed payment" : message.text)
                            .font(.subheadline)
                        Text("This phone does not keep signed payments.")
                            .font(.caption2)
                            .foregroundStyle(message.outgoing ? MeshingTheme.outgoingText.opacity(0.7) : MeshingTheme.muted)
                    } else {
                        Text(message.text)
                            .font(.subheadline)
                            .textSelection(.enabled)
                    }
                    HStack(spacing: 3) {
                        Text(message.sentAt, format: .dateTime.hour().minute())
                        if message.outgoing {
                            statusIcon(message.status)
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(message.outgoing ? MeshingTheme.outgoingText.opacity(0.65) : MeshingTheme.muted)
                }
                .foregroundStyle(message.outgoing ? MeshingTheme.outgoingText : MeshingTheme.text)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    message.outgoing ? MeshingTheme.outgoing : MeshingTheme.incoming,
                    in: RoundedRectangle(cornerRadius: 10)
                )
                if !links.isEmpty {
                    PaymentChipRow(model: model, links: links, outgoing: message.outgoing)
                }
            }
            if !message.outgoing { Spacer(minLength: 48) }
        }
    }

    @ViewBuilder
    private func statusIcon(_ status: String) -> some View {
        switch status {
        case DeliveryStatus.delivered.rawValue:
            Image(systemName: "checkmark.circle.fill")
                .accessibilityLabel("Delivered")
        case DeliveryStatus.sent.rawValue:
            Image(systemName: "checkmark")
                .accessibilityLabel("Sent onto the mesh")
        default:
            Image(systemName: "clock")
                .accessibilityLabel("Waiting for a nearby phone")
        }
    }

    private var grouped: [(day: String, messages: [StoredMessage])] {
        let messages = thread?.messages.sorted { $0.sentAt < $1.sentAt } ?? []
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        var groups: [(day: String, messages: [StoredMessage])] = []
        for message in messages {
            let day = formatter.string(from: message.sentAt)
            if groups.last?.day == day {
                groups[groups.count - 1].messages.append(message)
            } else {
                groups.append((day, [message]))
            }
        }
        return groups
    }
}

private struct PaymentChipRow: View {
    @ObservedObject var model: AppModel
    let links: [PaymentLinks.Link]
    let outgoing: Bool
    @Environment(\.openURL) private var openURL
    @State private var claimError: String?

    var body: some View {
        VStack(alignment: outgoing ? .trailing : .leading, spacing: 4) {
            HStack(spacing: 6) {
                ForEach(links) { link in
                    chip(link)
                }
            }
            if let claimError {
                Text(claimError)
                    .font(.caption2)
                    .foregroundStyle(MeshingTheme.muted)
            }
        }
    }

    @ViewBuilder
    private func chip(_ link: PaymentLinks.Link) -> some View {
        let hold = link.kind == .cashu ? model.wallet.hold(link.value) : .absent
        let label = chipLabel(link, hold: hold)
        if link.kind == .lightning, let url = url(for: link) {
            Button { openURL(url) } label: { label }
                .buttonStyle(.plain)
                .accessibilityLabel("Lightning payment. Opens in a wallet.")
        } else if link.kind == .cashu, !outgoing, hold == .absent {
            Button {
                claimError = model.saveCashu(link.value)
            } label: {
                label
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cashu payment. Saves it on this phone.")
        } else {
            label
                .accessibilityLabel(cashuLabel(hold, outgoing: outgoing))
        }
    }

    private func cashuLabel(_ hold: CashuHold, outgoing: Bool) -> String {
        if outgoing { return "Cashu payment you sent." }
        switch hold {
        case .saved: return "Cashu payment saved on this phone."
        case .pending: return "Cashu payment on the way until the mint swaps it."
        case .absent: return "Cashu payment."
        }
    }

    private func url(for link: PaymentLinks.Link) -> URL? {
        URL(string: link.value)
    }

    private func chipLabel(_ link: PaymentLinks.Link, hold: CashuHold) -> some View {
        let title: String
        let symbol: String
        if link.kind == .lightning {
            title = "Lightning"
            symbol = "bolt.fill"
        } else {
            switch hold {
            case .saved:
                title = "Saved"
                symbol = "checkmark.circle.fill"
            case .pending:
                title = "On the way"
                symbol = "clock"
            case .absent:
                title = "Cashu"
                symbol = "circle.hexagongrid.fill"
            }
        }
        return HStack(spacing: 4) {
            Image(systemName: symbol)
            Text(title)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(MeshingTheme.accent)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(MeshingTheme.surfaceRaised, in: Capsule())
    }
}

private struct PaySheet: View {
    @ObservedObject var model: AppModel
    var onSend: (Int, String) async -> String?
    @AppStorage("meshing.mintURL") private var mintURL = ""
    @State private var amount = ""
    @State private var memo = ""
    @State private var addAmount = ""
    @State private var invoice = ""
    @State private var error: String?
    @State private var addError: String?
    @State private var payError: String?
    @State private var paidNote: String?
    @State private var adding = false
    @State private var sending = false
    @State private var paying = false
    @State private var pricing = false
    @State private var cashOutSats: Int?
    @State private var priceToken = 0
    @State private var action = PayAction.send
    @State private var choosingPlace = false
    @State private var warningOpen = false

    private enum PayAction: String, CaseIterable {
        case add = "Add"
        case send = "Send"
        case cashOut = "Cash out"
    }

    /// The address this app used to fill in. A typed address is kept. This one is cleared.
    private static let retiredMint = "https://mint.minibits.cash/bitcoin"

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 10) {
                    VStack(spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(model.wallet.spendable())")
                                .font(.system(size: 52, weight: .bold, design: .rounded))
                                .contentTransition(.numericText())
                            Text("sats")
                                .font(.title3.weight(.medium))
                                .foregroundStyle(MeshingTheme.muted)
                        }
                        Text("Tiny pieces of bitcoin. 1,000 is 45 cents when bitcoin is $45,000.")
                            .font(.caption)
                            .foregroundStyle(MeshingTheme.muted)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .combine)

                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { warningOpen.toggle() }
                    } label: {
                        VStack(spacing: 8) {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle")
                                Text("Warning")
                                Image(systemName: warningOpen ? "chevron.up" : "chevron.down")
                                    .font(.caption2.weight(.semibold))
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MeshingTheme.accent)
                            if warningOpen {
                                Text("The bitcoin sits with the place that issued these notes. This phone only holds the notes. Deleting this app, erasing this phone, or moving to a new phone removes the notes. They cannot be brought back.")
                                    .font(.caption)
                                    .foregroundStyle(MeshingTheme.muted)
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Warning")
                    .accessibilityHint(warningOpen ? "Hides the details." : "Shows the details.")
                }

                HStack(spacing: 0) {
                    ForEach(PayAction.allCases, id: \.self) { item in
                        Button { action = item } label: {
                            VStack(spacing: 8) {
                                Text(item.rawValue)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(action == item ? MeshingTheme.text : MeshingTheme.muted)
                                Capsule()
                                    .fill(action == item ? MeshingTheme.accent : Color.clear)
                                    .frame(width: 22, height: 3)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                    }
                }

                VStack(spacing: 18) {
                    switch action {
                    case .add: addSection
                    case .send: sendSection
                    case .cashOut: cashOutSection
                    }
                }
                .padding(22)
                .frame(maxWidth: .infinity)
                .background(MeshingTheme.surface, in: RoundedRectangle(cornerRadius: 28))
            }
            .padding(.horizontal, 24)
            .padding(.top, 28)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MeshingTheme.background)
        .foregroundStyle(MeshingTheme.text)
        .onAppear(perform: clearRetiredMint)
        .onChange(of: model.mintQuote?.quoteID) { _, quoteID in
            if quoteID != nil { action = .add }
        }
    }

    private func clearRetiredMint() {
        var trimmed = mintURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.lowercased() == Self.retiredMint {
            mintURL = ""
        }
    }

    @ViewBuilder
    private var addSection: some View {
        if let quote = model.mintQuote {
            VStack(spacing: 18) {
                VStack(spacing: 6) {
                    Text("\(quote.amount)")
                        .font(.system(size: 34, weight: .semibold, design: .rounded))
                    Text("sats to add")
                        .font(.subheadline)
                        .foregroundStyle(MeshingTheme.muted)
                }
                Text(model.mintStatus ?? "Pay this invoice in a Lightning wallet. The mint holds the bitcoin until the notes are on this phone.")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(MeshingTheme.text)
                Text(quote.request)
                    .font(.caption2.monospaced())
                    .foregroundStyle(MeshingTheme.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                primaryButton(title: "Copy invoice") {
                    UIPasteboard.general.string = quote.request
                }
                HStack(spacing: 22) {
                    textButton("Open") {
                        let invoice = quote.request.lowercased().hasPrefix("lightning:") ? quote.request : "lightning:\(quote.request)"
                        if let url = URL(string: invoice) { UIApplication.shared.open(url) }
                    }
                    textButton("Check") { model.refreshMint() }
                    textButton("Discard") { model.cancelMint() }
                }
            }
        } else {
            VStack(spacing: 18) {
                amountField("0", text: $addAmount)
                if let place = knownPlace, !choosingPlace {
                    Text(mintURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                         ? "New bitcoin goes to \(placeName(place)), the same place that already holds it on this phone."
                         : "New bitcoin goes to \(placeName(place)).")
                        .font(.caption)
                        .foregroundStyle(MeshingTheme.muted)
                        .multilineTextAlignment(.center)
                    textButton("Use a different place") {
                        if mintURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            mintURL = place
                        }
                        choosingPlace = true
                    }
                } else {
                    TextField("https://", text: $mintURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(MeshingTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 14))
                    Text("Paste the link of the place that will hold the bitcoin. You get that link from them.")
                        .font(.caption)
                        .foregroundStyle(MeshingTheme.muted)
                        .multilineTextAlignment(.center)
                }
                if let addError {
                    note(addError)
                } else if let mintStatus = model.mintStatus {
                    note(mintStatus)
                }
                primaryButton(title: adding ? "Asking" : "Get invoice") {
                    guard let value = Int(addAmount.trimmingCharacters(in: .whitespaces)), value > 0 else {
                        addError = "Enter an amount."
                        return
                    }
                    adding = true
                    addError = nil
                    let mint = addMintAddress
                    Task {
                        addError = await model.requestMint(amount: value, mintURL: mint)
                        adding = false
                    }
                }
                .disabled(adding)
            }
        }
    }

    private var sendSection: some View {
        VStack(spacing: 18) {
            amountField("0", text: $amount)
            TextField("Note", text: $memo)
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .padding(.vertical, 4)
            if let error { note(error) }
            primaryButton(title: sending ? "Sending" : "Send") {
                guard let value = Int(amount.trimmingCharacters(in: .whitespaces)), value > 0 else {
                    error = "Enter an amount."
                    return
                }
                sending = true
                error = nil
                Task {
                    error = await onSend(value, memo)
                    sending = false
                }
            }
            .disabled(sending)
        }
    }

    private var cashOutSection: some View {
        VStack(spacing: 18) {
            TextField("Paste invoice", text: $invoice, axis: .vertical)
                .lineLimit(2...3)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .background(MeshingTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 14))
            Text("Pays this invoice from the bitcoin already on this phone.")
                .font(.caption)
                .foregroundStyle(MeshingTheme.muted)
                .multilineTextAlignment(.center)
            if let payError {
                note(payError)
            } else if let paidNote {
                note(paidNote)
            } else if pricing {
                note("Checking the amount.")
            } else if let cashOutSats {
                note("Takes \(cashOutSats) sats.")
            }
            primaryButton(title: paying ? "Cashing out" : cashOutTitle) {
                paying = true
                payError = nil
                paidNote = nil
                let request = invoice
                let before = model.wallet.spendable()
                Task {
                    if let failure = await model.payLightning(request) {
                        payError = failure
                    } else {
                        let taken = before - model.wallet.spendable()
                        invoice = ""
                        cashOutSats = nil
                        paidNote = "Took \(taken) sats."
                    }
                    paying = false
                }
            }
            .disabled(paying || pricing || invoice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .onChange(of: invoice) { _, newValue in
            priceCashOut(newValue)
        }
    }

    private var cashOutTitle: String {
        if let cashOutSats { return "Cash out \(cashOutSats) sats" }
        return "Cash out"
    }

    private func priceCashOut(_ newValue: String) {
        paidNote = nil
        payError = nil
        cashOutSats = nil
        priceToken += 1
        let token = priceToken
        let request = newValue
        guard CashuMint.bolt11(request) != nil else {
            pricing = false
            return
        }
        pricing = true
        Task {
            let result = await model.cashOutTaken(request)
            guard token == priceToken else { return }
            pricing = false
            if let taken = result.taken {
                cashOutSats = taken
            } else {
                payError = result.message
            }
        }
    }

    /// A link the person already saved, or the place named on the notes already here.
    private var knownPlace: String? {
        let typed = mintURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { return typed }
        return model.wallet.largestMint()?.mintURL
    }

    private var addMintAddress: String {
        if choosingPlace {
            return mintURL.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return knownPlace ?? ""
    }

    private func placeName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let host = URL(string: trimmed)?.host, !host.isEmpty { return host }
        return trimmed
    }

    private func amountField(_ title: String, text: Binding<String>) -> some View {
        VStack(spacing: 4) {
            TextField(title, text: text)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.center)
                .font(.system(size: 40, weight: .semibold, design: .rounded))
                .padding(.vertical, 4)
            Text("sats")
                .font(.caption.weight(.semibold))
                .foregroundStyle(MeshingTheme.muted)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(MeshingTheme.muted)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func primaryButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .foregroundStyle(MeshingTheme.outgoingText)
                .background(MeshingTheme.accent, in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }

    private func textButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(MeshingTheme.accent)
            .buttonStyle(.plain)
    }
}

private struct GroupPeopleSheet: View {
    let members: [GroupMember]
    var isThisPhone: (String) -> Bool
    var onStop: (GroupMember) -> Void
    @State private var memberToStop: GroupMember?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("People")
                    .font(.headline)
                Text("Stop sending to someone. Notes already in this chat stay. They are not told.")
                    .font(.subheadline)
                    .foregroundStyle(MeshingTheme.muted)
            }
            VStack(spacing: 0) {
                ForEach(Array(members.enumerated()), id: \.element.id) { index, member in
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(member.name.isEmpty ? "Phone \(member.id.prefix(4))" : member.name)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(MeshingTheme.text)
                            if isThisPhone(member.id) {
                                Text("This phone")
                                    .font(.subheadline)
                                    .foregroundStyle(MeshingTheme.muted)
                            }
                        }
                        Spacer(minLength: 8)
                        if !isThisPhone(member.id) {
                            Button("Stop sending") { memberToStop = member }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(MeshingTheme.accent)
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    if index < members.count - 1 {
                        Divider().overlay(MeshingTheme.line).padding(.leading, 14)
                    }
                }
            }
            .background(MeshingTheme.surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16).stroke(MeshingTheme.line, lineWidth: 1)
            }
            Spacer(minLength: 0)
        }
        .padding(MeshingTheme.screenInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MeshingTheme.background)
        .foregroundStyle(MeshingTheme.text)
        .confirmationDialog(
            "Stop sending to \(memberToStop?.name.isEmpty == false ? memberToStop!.name : "this phone")?",
            isPresented: Binding(
                get: { memberToStop != nil },
                set: { if !$0 { memberToStop = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Stop sending", role: .destructive) {
                if let member = memberToStop {
                    onStop(member)
                }
                memberToStop = nil
            }
            Button("Cancel", role: .cancel) { memberToStop = nil }
        } message: {
            Text("Notes already in this chat stay. They are not told. New notes from this phone do not go to them. Once the others receive one, they stop as well.")
        }
    }
}

private struct RetentionSheet: View {
    let current: Retention
    var onPick: (Retention) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Disappearing messages")
                    .font(.headline)
                Text("This only clears the chat on your phone.")
                    .font(.subheadline)
                    .foregroundStyle(MeshingTheme.muted)
            }
            VStack(spacing: 0) {
                ForEach(Array(Retention.allCases.enumerated()), id: \.element.id) { index, option in
                    Button { onPick(option) } label: {
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(option.title)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(MeshingTheme.text)
                                Text(option.detail)
                                    .font(.subheadline)
                                    .foregroundStyle(MeshingTheme.muted)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: option == current ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(option == current ? MeshingTheme.accent : MeshingTheme.line)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if index < Retention.allCases.count - 1 {
                        Divider().overlay(MeshingTheme.line).padding(.leading, 14)
                    }
                }
            }
            .background(MeshingTheme.surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16).stroke(MeshingTheme.line, lineWidth: 1)
            }
            Spacer(minLength: 0)
        }
        .padding(MeshingTheme.screenInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MeshingTheme.background)
        .foregroundStyle(MeshingTheme.text)
    }
}
