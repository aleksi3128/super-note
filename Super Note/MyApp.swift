import SwiftUI
import TipKit

@main struct MyApp: App {
    @State private var store: LibraryStore
    @State private var palette = ToolPalette()
    @State private var sync: SyncEngine
    @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.system

    init() {
        let store = LibraryStore()
        _store = State(initialValue: store)
        _sync = State(initialValue: SyncEngine(store: store))
        // Astuces de l'éditeur (gestes cachés) : au plus une nouvelle par jour.
        try? Tips.configure([.displayFrequency(.daily)])
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(store)
                .environment(palette)
                .environment(sync)
                .onChange(of: appearance, initial: true) { _, appearance in appearance.apply() }
                // Nouvelle fenêtre (Stage Manager) : elle prend aussi le thème choisi.
                .onAppear { appearance.apply() }
                // PDF ou image ouvert avec Super Note depuis Fichiers, le partage…
                .onOpenURL { url in
                    guard url.isFileURL else { return }
                    store.openExternalFile(url)
                }
        }
        .commands { AppCommands() }
    }
}
