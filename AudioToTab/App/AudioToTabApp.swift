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
        // A track shared from another app waits in the App Group inbox. The URL is
        // only a wake-up signal — the file itself is read from the shared container.
        .onOpenURL { _ in model.importPendingShare() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.importPendingShare() }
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
