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
    @State private var showingSignedPayment = false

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
        .sheet(isPresented: $showingRetention) {
            RetentionSheet(current: thread?.retentionRule ?? .keep) { choice in
                model.store.setRetention(peerHex: peerHex, choice)
                showingRetention = false
            }
            .presentationDetents([.medium])
            .presentationBackground(MeshingTheme.background)
        }
        .sheet(isPresented: $showingSignedPayment) {
            SignedPaymentSheet { asset, note, payload in
                model.sendPayment(asset: asset, note: note, signedPayload: payload, to: peerHex)
                showingSignedPayment = false
            }
            .presentationDetents([.medium, .large])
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
                if thread?.isGroup != true {
                    Button { showingSignedPayment = true } label: {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(MeshingTheme.accent)
                            .frame(width: 32, height: 32)
                            .background(MeshingTheme.surfaceRaised, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Send a signed payment")
                }
                Button { showingPay = true } label: {
                    Image(systemName: "bolt.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(MeshingTheme.accent)
                        .frame(width: 32, height: 32)
                        .background(MeshingTheme.surfaceRaised, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Send Cashu")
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
                        Text(paymentStatus(message))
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

    private func paymentStatus(_ message: StoredMessage) -> String {
        if message.submitted {
            if message.outgoing {
                return "Their phone handed it to a wallet. This phone does not know if it was paid."
            }
            return "Handed to a wallet on this phone. This phone does not know if it was paid."
        }
        if message.outgoing {
            return "On the way until their phone can submit it."
        }
        return "On the way until a phone with internet can submit it."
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

private struct SignedPaymentSheet: View {
    var onSend: (String, String, Data) -> Void
    @State private var asset = "lightning"
    @State private var note = ""
    @State private var payload = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Signed payment")
                    .font(.headline)
                Text("Paste the payload your wallet already signed. This phone keeps those bytes until a wallet accepts them.")
                    .font(.subheadline)
                    .foregroundStyle(MeshingTheme.muted)
            }
            field("Asset", text: $asset)
            field("Note", text: $note)
            field("Signed payload", text: $payload)
            Text("\(payloadBytes.count) of 255 bytes")
                .font(.caption2)
                .foregroundStyle(payloadBytes.count <= 255 ? MeshingTheme.muted : MeshingTheme.accent)
            Button {
                onSend(trimmed(asset), trimmed(note), payloadBytes)
            } label: {
                Text("Send")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .foregroundStyle(canSend ? MeshingTheme.outgoingText : MeshingTheme.muted)
                    .background(canSend ? MeshingTheme.accent : MeshingTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            Spacer(minLength: 0)
        }
        .padding(MeshingTheme.screenInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MeshingTheme.background)
        .foregroundStyle(MeshingTheme.text)
    }

    private var payloadBytes: Data {
        Data(trimmed(payload).utf8)
    }

    private var canSend: Bool {
        let assetCount = Data(trimmed(asset).utf8).count
        let noteCount = Data(trimmed(note).utf8).count
        return assetCount > 0 && assetCount <= 255 && noteCount <= 255 && !payloadBytes.isEmpty && payloadBytes.count <= 255
    }

    private func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(MeshingTheme.muted)
            TextField(title, text: text, axis: .vertical)
                .lineLimit(1...4)
                .font(.subheadline)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(MeshingTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

private struct PaySheet: View {
    @ObservedObject var model: AppModel
    var onSend: (Int, String) async -> String?
    @AppStorage("meshing.mintURL") private var mintURL = CashuMint.defaultMintURL
    @State private var amount = ""
    @State private var memo = ""
    @State private var addAmount = ""
    @State private var error: String?
    @State private var addError: String?
    @State private var adding = false
    @State private var sending = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Send Cashu")
                        .font(.headline)
                    Text("This phone holds \(model.wallet.spendable()) sats. If the notes do not add up, this phone asks the mint for change.")
                        .font(.subheadline)
                        .foregroundStyle(MeshingTheme.muted)
                }
                TextField("Sats", text: $amount)
                    .keyboardType(.numberPad)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(MeshingTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12))
                TextField("Note", text: $memo)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(MeshingTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12))
                if let error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(MeshingTheme.muted)
                }
                Button {
                    guard let value = Int(amount.trimmingCharacters(in: .whitespaces)), value > 0 else {
                        error = "Enter an amount in sats."
                        return
                    }
                    sending = true
                    error = nil
                    Task {
                        error = await onSend(value, memo)
                        sending = false
                    }
                } label: {
                    Text(sending ? "Sending" : "Send")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(MeshingTheme.accent, in: RoundedRectangle(cornerRadius: 12))
                        .foregroundStyle(MeshingTheme.outgoingText)
                }
                .buttonStyle(.plain)
                .disabled(sending)

                Divider().overlay(MeshingTheme.line)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Add sats")
                        .font(.headline)
                    Text("Ask the mint for a Lightning invoice. Minibits is filled in. Change the address to use another mint. When the invoice is paid, the notes land on this phone.")
                        .font(.subheadline)
                        .foregroundStyle(MeshingTheme.muted)
                }
                TextField("Mint address", text: $mintURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(MeshingTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12))
                TextField("Sats to add", text: $addAmount)
                    .keyboardType(.numberPad)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(MeshingTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12))
                if let quote = model.mintQuote {
                    Text(quote.request)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(MeshingTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12))
                    Text("Waiting for the Lightning payment. \(quote.amount) sats.")
                        .font(.caption)
                        .foregroundStyle(MeshingTheme.muted)
                    HStack(spacing: 8) {
                        Button {
                            let invoice = quote.request.lowercased().hasPrefix("lightning:") ? quote.request : "lightning:\(quote.request)"
                            if let url = URL(string: invoice) {
                                UIApplication.shared.open(url)
                            }
                        } label: {
                            sheetButton("Open")
                        }
                        .buttonStyle(.plain)
                        Button {
                            UIPasteboard.general.string = quote.request
                        } label: {
                            sheetButton("Copy")
                        }
                        .buttonStyle(.plain)
                        Button {
                            model.cancelMint()
                        } label: {
                            sheetButton("Discard")
                        }
                        .buttonStyle(.plain)
                    }
                }
                if let addError {
                    Text(addError)
                        .font(.caption)
                        .foregroundStyle(MeshingTheme.muted)
                } else if let mintStatus = model.mintStatus {
                    Text(mintStatus)
                        .font(.caption)
                        .foregroundStyle(MeshingTheme.muted)
                }
                Button {
                    guard let value = Int(addAmount.trimmingCharacters(in: .whitespaces)), value > 0 else {
                        addError = "Enter an amount in sats."
                        return
                    }
                    adding = true
                    addError = nil
                    let mint = mintURL
                    Task {
                        addError = await model.requestMint(amount: value, mintURL: mint)
                        adding = false
                    }
                } label: {
                    Text(adding ? "Asking the mint" : "Invoice")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(MeshingTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12))
                        .foregroundStyle(MeshingTheme.accent)
                }
                .buttonStyle(.plain)
                .disabled(adding)
            }
            .padding(MeshingTheme.screenInset)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MeshingTheme.background)
        .foregroundStyle(MeshingTheme.text)
    }

    private func sheetButton(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(MeshingTheme.surfaceRaised, in: Capsule())
            .foregroundStyle(MeshingTheme.accent)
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
