import MeshCore
import SwiftUI

struct ConversationView: View {
    @ObservedObject var model: AppModel
    let peerHex: String
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var showingRetention = false
    @State private var confirmingDelete = false
    @State private var confirmingBlock = false
    @State private var showingPay = false

    private var thread: StoredThread? {
        model.store.thread(for: peerHex)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(grouped, id: \.day) { group in
                            Text(group.day)
                                .font(.caption2)
                                .foregroundStyle(MeshingTheme.muted)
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
                    Button("Block", role: .destructive) { confirmingBlock = true }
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
        .confirmationDialog("Block \(thread?.title ?? "this phone")?", isPresented: $confirmingBlock, titleVisibility: .visible) {
            Button("Block", role: .destructive) {
                model.store.block(peerHex: peerHex, name: thread?.title ?? "Phone")
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This chat is removed. Later messages from this phone stay hidden, and they are not told.")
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
        .sheet(isPresented: $showingPay) {
            PaySheet(balance: model.wallet.spendable()) { amount, memo in
                do {
                    try model.sendCashu(amount: amount, memo: memo, to: peerHex)
                    showingPay = false
                } catch {
                    return error.localizedDescription
                }
                return nil
            }
            .presentationDetents([.medium])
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
                .accessibilityLabel("Send Cashu")
                TextField("Message", text: $draft, axis: .vertical)
                    .font(.subheadline)
                    .lineLimit(1...4)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(MeshingTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 16))
                    .foregroundStyle(MeshingTheme.text)
                Button {
                    model.send(text: draft, to: peerHex)
                    draft = ""
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(canSend ? MeshingTheme.outgoingText : MeshingTheme.muted)
                        .frame(width: 32, height: 32)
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
            Rectangle().fill(MeshingTheme.line).frame(height: 1)
        }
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
        let links = message.kind == "text" ? PaymentLinks.chips(in: message.text) : []
        return HStack(alignment: .bottom) {
            if message.outgoing { Spacer(minLength: 48) }
            VStack(alignment: message.outgoing ? .trailing : .leading, spacing: 4) {
                VStack(alignment: .leading, spacing: 2) {
                    if message.kind == "payment" {
                        Label(message.asset ?? "Payment", systemImage: "arrow.left.arrow.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(message.outgoing ? MeshingTheme.outgoingText : MeshingTheme.accent)
                        Text(message.text)
                            .font(.subheadline)
                        Text("On the way until a phone with internet can submit it.")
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
        let saved = link.kind == .cashu && model.wallet.contains(link.value)
        let label = chipLabel(link, saved: saved)
        if link.kind == .lightning, let url = url(for: link) {
            Button { openURL(url) } label: { label }
                .buttonStyle(.plain)
                .accessibilityLabel("Lightning payment. Opens in a wallet.")
        } else if link.kind == .cashu, !outgoing, !saved {
            Button {
                claimError = model.saveCashu(link.value)
            } label: {
                label
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cashu payment. Saves it on this phone.")
        } else {
            label
                .accessibilityLabel(saved ? "Cashu payment saved on this phone." : "Cashu payment you sent.")
        }
    }

    private func url(for link: PaymentLinks.Link) -> URL? {
        URL(string: link.value)
    }

    private func chipLabel(_ link: PaymentLinks.Link, saved: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: link.kind == .lightning ? "bolt.fill" : (saved ? "checkmark.circle.fill" : "circle.hexagongrid.fill"))
            Text(link.kind == .lightning ? "Lightning" : (saved ? "Saved" : "Cashu"))
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(MeshingTheme.accent)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(MeshingTheme.surfaceRaised, in: Capsule())
    }
}

private struct PaySheet: View {
    let balance: Int
    var onSend: (Int, String) -> String?
    @State private var amount = ""
    @State private var memo = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Send Cashu")
                    .font(.headline)
                Text("This phone holds \(balance) sats. A send uses exact notes, with no change from the mint.")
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
                error = onSend(value, memo)
            } label: {
                Text("Send")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(MeshingTheme.accent, in: RoundedRectangle(cornerRadius: 12))
                    .foregroundStyle(MeshingTheme.outgoingText)
            }
            .buttonStyle(.plain)
            Spacer(minLength: 0)
        }
        .padding(MeshingTheme.screenInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MeshingTheme.background)
        .foregroundStyle(MeshingTheme.text)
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
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(MeshingTheme.text)
                                Text(option.detail)
                                    .font(.caption)
                                    .foregroundStyle(MeshingTheme.muted)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: option == current ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(option == current ? MeshingTheme.accent : MeshingTheme.line)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if index < Retention.allCases.count - 1 {
                        Divider().overlay(MeshingTheme.line).padding(.leading, 14)
                    }
                }
            }
            .background(MeshingTheme.surface, in: RoundedRectangle(cornerRadius: 16))
            Spacer(minLength: 0)
        }
        .padding(MeshingTheme.screenInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MeshingTheme.background)
        .foregroundStyle(MeshingTheme.text)
    }
}
