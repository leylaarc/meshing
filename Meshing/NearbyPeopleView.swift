import CoreImage.CIFilterBuiltins
import MeshCore
import SwiftUI
import UIKit

struct NearbyPeopleView: View {
    @ObservedObject var model: AppModel
    var onPick: () -> Void
    @State private var selected: NearbyPeer?

    private var reachable: [NearbyPeer] {
        model.nearby.filter { !model.store.isBlocked($0.id) }
    }

    var body: some View {
        Group {
            if reachable.isEmpty && model.store.blocked.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.title2)
                        .foregroundStyle(MeshingTheme.accent)
                    Text(model.radioOn ? "Looking for phones nearby" : "Turn Bluetooth on")
                        .font(.headline)
                    Text("Someone has to be nearby. A locked phone can still reach people it already found. Finding someone new needs one of you to have Meshing open.")
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(MeshingTheme.muted)
                    Spacer()
                }
                .padding(.horizontal, 36)
            } else {
                ScrollView {
                    if reachable.isEmpty {
                        Text(model.radioOn ? "Looking for phones nearby" : "Turn Bluetooth on")
                            .font(.subheadline)
                            .foregroundStyle(MeshingTheme.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, MeshingTheme.screenInset)
                            .padding(.top, 18)
                    } else {
                        peopleList(reachable)
                    }
                    if !model.store.blocked.isEmpty {
                        blockedList
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MeshingTheme.background)
        .foregroundStyle(MeshingTheme.text)
        .sheet(item: $selected) { peer in
            PeerConfirmSheet(model: model, peer: peer) {
                model.open(peer)
                selected = nil
                onPick()
            }
        }
    }

    private func peopleList(_ people: [NearbyPeer]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(people.enumerated()), id: \.element.id) { index, peer in
                Button {
                    selected = peer
                } label: {
                    HStack(spacing: 12) {
                        Avatar(title: peer.nickname, size: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(peer.nickname)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(MeshingTheme.text)
                            Text("A few Bluetooth hops away")
                                .font(.caption)
                                .foregroundStyle(MeshingTheme.muted)
                        }
                        Spacer(minLength: 8)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if index < people.count - 1 {
                    Divider().overlay(MeshingTheme.line).padding(.leading, 56)
                }
            }
        }
        .background(MeshingTheme.surface, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, MeshingTheme.screenInset)
        .padding(.top, 12)
    }

    private var blockedList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Blocked")
                .font(.caption)
                .foregroundStyle(MeshingTheme.muted)
                .padding(.horizontal, 4)
            VStack(spacing: 0) {
                ForEach(Array(model.store.blocked.enumerated()), id: \.element.id) { index, person in
                    HStack(spacing: 12) {
                        Avatar(title: person.name, size: 32)
                        Text(person.name)
                            .font(.subheadline.weight(.semibold))
                        Spacer(minLength: 8)
                        Button("Unblock") { model.store.unblock(person.id) }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MeshingTheme.accent)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)
                    if index < model.store.blocked.count - 1 {
                        Divider().overlay(MeshingTheme.line).padding(.leading, 56)
                    }
                }
            }
            .background(MeshingTheme.surface, in: RoundedRectangle(cornerRadius: 16))
        }
        .padding(.horizontal, MeshingTheme.screenInset)
        .padding(.top, 22)
    }
}

struct PeerConfirmSheet: View {
    @ObservedObject var model: AppModel
    let peer: NearbyPeer
    var onMessage: () -> Void
    @State private var showingKey = false

    var body: some View {
        VStack(spacing: 18) {
            Avatar(title: peer.nickname, size: 64)
            VStack(spacing: 8) {
                Text(peer.nickname)
                    .font(.title3.weight(.semibold))
                Text("This is only the name they chose. It does not prove who is holding the phone.")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(MeshingTheme.muted)
                Text("You can message them either way. If you are sharing something sensitive, compare the key while you are together. Matching keys mean this chat is with that phone. From far away that check is not possible, so the name stays just a name.")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(MeshingTheme.muted)
            }
            DisclosureGroup(isExpanded: $showingKey) {
                VStack(spacing: 14) {
                    if let image = QRCode.image(for: model.fingerprintQR(for: peer.fingerprint)) {
                        Image(uiImage: image)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 168, height: 168)
                            .padding(12)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                    }
                    Text(peer.fingerprint)
                        .font(.caption.monospaced())
                        .foregroundStyle(MeshingTheme.text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.top, 8)
            } label: {
                Text("Compare keys")
                    .font(.subheadline.weight(.semibold))
            }
            .padding(14)
            .background(MeshingTheme.surface, in: RoundedRectangle(cornerRadius: 16))
            Spacer(minLength: 0)
            Button("Message \(peer.nickname)", action: onMessage)
                .buttonStyle(.borderedProminent)
                .tint(MeshingTheme.accent)
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
        }
        .padding(MeshingTheme.screenInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MeshingTheme.background)
        .foregroundStyle(MeshingTheme.text)
        .presentationDetents([.medium, .large])
        .presentationBackground(MeshingTheme.background)
    }
}

enum QRCode {
    static func image(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let context = CIContext()
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
