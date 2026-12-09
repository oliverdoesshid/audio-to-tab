import SwiftUI

@main
struct AudioToTabApp: App {
    @State private var model = AppModel()
    @State private var community = CommunityModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(community)
                .tint(Color("AccentColor"))
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            if let document = model.document {
                ResultView(document: document)
            } else {
                HomeView()
                    .toolbar(.hidden, for: .navigationBar)
            }
        }
        // Files opened from the iOS document share sheet arrive as a file URL;
        // import them directly, including the security-scoped access. The model
        // arbitrates each URL against the App Group inbox, so an import command
        // wins over an older share in both arrival orders and a failing import
        // URL cannot let the share take over afterwards.
        .onOpenURL { url in
            model.openExternalURL(url)
        }
        .onAppear {
            model.syncScreenAwake()
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            model.syncScreenAwake()
            if phase == .active {
                // Keep the signature reminders fresh even when this launch opens a
                // saved tab instead of Home. The scheduler gates on the sideload build.
                Task { await SignatureReminderScheduler.shared.refresh() }
            }
            guard let activationPhase = ExternalImportCoordinator.Phase(phase) else { return }
            // The coordinator owns the fallback, so it runs at most once and
            // never behind a URL that already claimed the activation. A URL
            // that arrives after this point withdraws the import through the
            // coordinator instead of racing this call.
            model.scenePhaseChanged(activationPhase)
        }
        .alert("Tab library", isPresented: Binding(
            get: { model.libraryError != nil },
            set: { if !$0 { model.dismissLibraryError() } }
        )) {
            Button("OK") { model.dismissLibraryError() }
        } message: {
            Text(model.libraryError ?? "")
        }
    }
}

private extension ExternalImportCoordinator.Phase {
    /// ScenePhase is SwiftUI's; the activation state stays Foundation-only so
    /// the audio link test can compile it without the UI.
    init?(_ phase: ScenePhase) {
        switch phase {
        case .active: self = .active
        case .inactive: self = .inactive
        case .background: self = .background
        @unknown default: return nil
        }
    }
}
