import MeshCore
import SwiftUI

struct GroupStartView: View {
    @ObservedObject var model: AppModel
    var onClose: () -> Void
    @State private var title = ""
    @State private var selected: Set<String> = []

    private var people: [NearbyPeer] {
        model.nearby.filter { !$0.isRelay && !model.store.isBlocked($0.id) }
    }

    private var trimmed: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Text("Each person gets their own encrypted copy. A phone in the middle only passes it on.")
                    .font(.subheadline)
                    .foregroundStyle(MeshingTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Group name")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MeshingTheme.accent)
                    TextField("Ski patrol", text: $title)
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                        .padding(14)
                        .background(MeshingTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12).stroke(MeshingTheme.accent.opacity(0.35), lineWidth: 1)
                        }
                }

                if people.isEmpty {
                    Text(model.radioOn ? "Looking for phones nearby." : "Turn Bluetooth on.")
                        .font(.subheadline)
                        .foregroundStyle(MeshingTheme.muted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(people) { person in
                                Button {
                                    toggle(person.id)
                                } label: {
                                    HStack(spacing: 14) {
                                        Avatar(title: person.nickname, size: MeshingTheme.avatar)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(person.nickname)
                                                .font(.body.weight(.semibold))
                                                .foregroundStyle(MeshingTheme.text)
                                            Text("A few Bluetooth hops away")
                                                .font(.subheadline)
                                                .foregroundStyle(MeshingTheme.muted)
                                        }
                                        Spacer(minLength: 8)
                                        Image(systemName: selected.contains(person.id) ? "checkmark.circle.fill" : "circle")
                                            .font(.title3)
                                            .foregroundStyle(selected.contains(person.id) ? MeshingTheme.accent : MeshingTheme.muted)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 14)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .background(MeshingTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                        .overlay {
                            RoundedRectangle(cornerRadius: 16).stroke(MeshingTheme.line, lineWidth: 1)
                        }
                    }
                }

                Button(action: start) {
                    Text("Start the group")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                }
                .buttonStyle(.borderedProminent)
                .tint(MeshingTheme.accent)
                .foregroundStyle(MeshingTheme.outgoingText)
                .disabled(trimmed.isEmpty || selected.isEmpty)
            }
            .padding(MeshingTheme.screenInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(MeshingTheme.background)
            .navigationTitle("New group")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(MeshingTheme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", action: onClose)
                }
            }
        }
        .foregroundStyle(MeshingTheme.text)
    }

    private func toggle(_ id: String) {
        if selected.contains(id) {
            selected.remove(id)
        } else if selected.count < 7 {
            selected.insert(id)
        }
    }

    private func start() {
        let chosen = people.filter { selected.contains($0.id) }
        guard model.createGroup(title: trimmed, people: chosen) != nil else { return }
        onClose()
    }
}
