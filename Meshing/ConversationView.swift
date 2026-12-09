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
    @State private var showingPayment = false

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
        .sheet(isPresented: $showingPayment) {
            PaymentSheet { asset, note, payload in
                model.sendPayment(asset: asset, note: note, signedPayload: payload, to: peerHex)
                showingPayment = false
            }
            .presentationDetents([.medium, .large])
            .presentationBackground(MeshingTheme.background)
        }
        .sheet(isPresented: $showingRetention) {
            RetentionSheet(current: thread?.retentionRule ?? .keep) { choice in
                model.store.setRetention(peerHex: peerHex, choice)
                showingRetention = false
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
            if parts.count > 1 {
                Text("This arrives as \(parts.count) messages. Each one holds up to \(PrivateMessageLimit.bytes) bytes.")
                    .font(.caption2)
                    .foregroundStyle(MeshingTheme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(alignment: .bottom, spacing: 8) {
                Button { showingPayment = true } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(MeshingTheme.accent)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(MeshingTheme.surfaceRaised))
                }
                .accessibilityLabel("Send a signed payment")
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
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var parts: [String] {
        AppModel.chunks(draft.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func bubble(_ message: StoredMessage) -> some View {
        HStack {
            if message.outgoing { Spacer(minLength: 48) }
            VStack(alignment: .leading, spacing: 2) {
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
            if !message.outgoing { Spacer(minLength: 48) }
        }
    }

    @ViewBuilder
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

private struct PaymentSheet: View {
    var onSend: (String, String, Data) -> Void
    @State private var asset = "lightning"
    @State private var note = ""
    @State private var payload = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Signed payment")
                    .font(.headline)
                Text("Paste the payload your wallet already signed. This phone only carries those bytes.")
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
