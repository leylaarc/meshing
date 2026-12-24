import SwiftUI

@main
struct MeshingApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            Group {
                if model.store.hasNickname {
                    ChatListView(model: model)
                } else {
                    OnboardingView(model: model)
                }
            }
            .tint(MeshingTheme.accent)
            .preferredColorScheme(.dark)
            .onAppear {
                model.startIfNeeded()
                model.setScenePhase(scenePhase)
            }
            .onChange(of: scenePhase) { _, phase in
                model.setScenePhase(phase)
            }
            .onOpenURL { model.openKeyLink($0) }
            .alert(
                "Compare keys",
                isPresented: Binding(
                    get: { model.keyCheck != nil },
                    set: { if !$0 { model.keyCheck = nil } }
                )
            ) {
                Button("OK", role: .cancel) { model.keyCheck = nil }
            } message: {
                Text(model.keyCheck ?? "")
            }
        }
    }
}
