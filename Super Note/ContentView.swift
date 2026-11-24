import SwiftUI
import UIKit

enum SidebarItem: Hashable {
    case recents
    case onDevice
    case trash
    case folder(URL)
}

/// Double hiérarchie : la barre latérale montre l'arbre des dossiers ;
/// choisir un dossier affiche son contenu dans la colonne de droite, où l'on
/// peut continuer à descendre dans les sous-dossiers.
struct ContentView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(ToolPalette.self) private var palette
    @Environment(SyncEngine.self) private var sync
    @Environment(\.scenePhase) private var scenePhase

    @State private var selection: SidebarItem? = .onDevice
    @State private var folderTree: [LibraryStore.FolderNode] = []
    @State private var favorites: [FileItem] = []
    @State private var isShowingSyncSettings = false
    @State private var nameRequest: FolderNameRequest?
    @State private var nameText = ""
    /// L'invitation à configurer Nextcloud n'est proposée qu'une fois.
    @AppStorage("sync.setupPromptDismissed") private var isSyncPromptDismissed = false

    var body: some View {
        @Bindable var store = store

        NavigationSplitView {
            sidebar
        } detail: {
            if let selection {
                LibraryDetailView(selection: selection)
                    .id(selection)
            } else {
                ContentUnavailableView("Choisissez un dossier", systemImage: "folder")
            }
        }
        .fullScreenCover(item: $store.openedNote) { note in
            NoteEditorView(url: note.url, store: store, palette: palette)
                .environment(store)
                .environment(palette)
                .environment(sync)
        }
        .sheet(isPresented: $isShowingSyncSettings) {
            SettingsView()
                .environment(sync)
                // Feuille plus grande : la section Synchronisation n'est plus coupée.
                .presentationSizing(.page)
        }
        .alert(store.error?.title ?? "", isPresented: Binding(
            get: { store.error != nil },
            set: { if !$0 { store.error = nil } }
        ), presenting: store.error) { _ in
            Button("OK", role: .cancel) {}
        } message: { error in
            Text(error.message)
        }
        .alert(nameRequest?.title ?? "", isPresented: Binding(
            get: { nameRequest != nil },
            set: { if !$0 { nameRequest = nil } }
        )) {
            TextField(nameRequest?.placeholder ?? "Nom", text: $nameText)
            Button("Annuler", role: .cancel) {}
            Button(nameRequest?.confirmTitle ?? "OK") { applyNameRequest() }
        }
        .modifier(TrashUndoTimer())
        .task { sync.startPeriodicSync() }
        .onChange(of: store.revision) { sync.scheduleSync() }
        // Pendant l'écriture, la note ouverte n'est de toute façon pas
        // envoyée : pas de passages réseau réguliers. À la fermeture, on
        // reprend avec un passage immédiat.
        .onChange(of: store.openedNote == nil) { _, isLibraryVisible in
            if isLibraryVisible { sync.startPeriodicSync() } else { sync.stopPeriodicSync() }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                store.refresh()
                if store.openedNote == nil { sync.startPeriodicSync() }
            case .background:
                sync.stopPeriodicSync()
                syncInBackground()
            default:
                break
            }
        }
    }

    // MARK: - Barre latérale

    private var sidebar: some View {
        List(selection: $selection) {
            Section {
                NavigationLink(value: SidebarItem.recents) {
                    Label("Récents", systemImage: "clock")
                }
                NavigationLink(value: SidebarItem.onDevice) {
                    Label(store.rootName, systemImage: store.rootSymbol)
                        .modifier(FolderDropTarget(folder: store.rootURL, cornerRadius: 8))
                }
                NavigationLink(value: SidebarItem.trash) {
                    Label("Récemment supprimés", systemImage: "trash")
                        .dropDestination(for: URL.self) { urls, _ in
                            store.moveToTrash(urls, offeringUndo: true)
                            return true
                        }
                }
            }

            Section {
                if folderTree.isEmpty {
                    Button {
                        requestName(.create(parent: store.rootURL))
                    } label: {
                        Label("Créer un dossier", systemImage: "folder.badge.plus")
                    }
                }
                OutlineGroup(folderTree, children: \.children) { node in
                    NavigationLink(value: SidebarItem.folder(node.url)) {
                        Label {
                            Text(node.name)
                        } icon: {
                            Image(systemName: "folder.fill").foregroundStyle(node.color.color)
                        }
                        .modifier(FolderDropTarget(folder: node.url, cornerRadius: 8))
                    }
                    .contextMenu { folderMenu(for: node) }
                }
            } header: {
                HStack {
                    Text("Dossiers")
                    Spacer()
                    Button {
                        requestName(.create(parent: store.rootURL))
                    } label: {
                        Image(systemName: "plus")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Nouveau dossier")
                }
            }

            if !favorites.isEmpty {
                Section("Favoris") {
                    ForEach(favorites) { folder in
                        NavigationLink(value: SidebarItem.folder(folder.url)) {
                            Label(folder.name, systemImage: "star")
                                .modifier(FolderDropTarget(folder: folder.url, cornerRadius: 8))
                        }
                        .contextMenu {
                            Button { store.setFavorite(false, for: folder.url) } label: {
                                Label("Retirer des favoris", systemImage: "star.slash")
                            }
                        }
                    }
                }
            }

        }
        .navigationTitle("Super Note")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isShowingSyncSettings = true
                } label: {
                    Label("Réglages", systemImage: "gearshape")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            // Le bandeau n'apparaît que si Nextcloud est configuré ; sinon on
            // propose une seule fois de le configurer (l'engrenage reste là).
            if sync.isConfigured {
                SyncStatusBar { isShowingSyncSettings = true }
            } else if !isSyncPromptDismissed {
                SyncSetupPrompt {
                    isSyncPromptDismissed = true
                    isShowingSyncSettings = true
                } onDismiss: {
                    withAnimation { isSyncPromptDismissed = true }
                }
            }
        }
        .task(id: store.revision) { reloadSidebar() }
    }

    @ViewBuilder private func folderMenu(for node: LibraryStore.FolderNode) -> some View {
        Button { requestName(.create(parent: node.url)) } label: {
            Label("Nouveau sous-dossier", systemImage: "folder.badge.plus")
        }
        FolderColorPicker(current: node.color) { store.setFolderColor($0, for: node.url) }
        Button {
            if let url = store.createNote(in: node.url) {
                store.openedNote = OpenedNote(url: url)
            }
        } label: {
            Label("Nouvelle note", systemImage: "square.and.pencil")
        }
        Divider()
        Button { requestName(.rename(node.url), initial: node.name) } label: {
            Label("Renommer", systemImage: "pencil")
        }
        Button { store.setFavorite(true, for: node.url) } label: {
            Label("Ajouter aux favoris", systemImage: "star")
        }
        Divider()
        Button(role: .destructive) { store.moveToTrash([node.url], offeringUndo: true) } label: {
            Label("Supprimer", systemImage: "trash")
        }
    }

    private func reloadSidebar() {
        folderTree = store.folderNodes()
        favorites = store.favoriteFolders()
        if case .folder(let url) = selection, !store.exists(url) {
            selection = .onDevice
        }
    }

    // MARK: - Création / renommage de dossiers

    /// Création : champ vide avec « Nouveau dossier » en indication ;
    /// renommage : le nom actuel.
    private func requestName(_ request: FolderNameRequest, initial: String = "") {
        nameText = initial
        nameRequest = request
    }

    private func applyNameRequest() {
        guard let request = nameRequest else { return }
        let name = nameText.trimmingCharacters(in: .whitespaces)
        switch request {
        case .create(let parent):
            if let url = store.createFolder(in: parent, named: name.isEmpty ? request.placeholder : name) {
                selection = .folder(url)
            }
        case .rename(let url):
            // Champ vidé : le nom ne change pas.
            guard !name.isEmpty else { return }
            let wasSelected = selection == .folder(url)
            if let newURL = store.rename(url, to: name), wasSelected {
                selection = .folder(newURL)
            }
        }
    }

    /// Termine la synchronisation quand l'app passe en arrière-plan.
    private func syncInBackground() {
        guard sync.isConfigured, sync.isAutoSyncEnabled else { return }
        let backgroundTask = BackgroundTask()
        backgroundTask.begin()
        Task {
            await sync.syncNow()
            backgroundTask.end()
        }
    }
}

/// Garde l'app active quelques secondes en arrière-plan pour finir l'envoi.
final class BackgroundTask {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    func begin() {
        identifier = UIApplication.shared.beginBackgroundTask(withName: "Nextcloud") { [weak self] in
            self?.end()
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}

enum FolderNameRequest: Equatable {
    case create(parent: URL)
    case rename(URL)

    var title: String {
        switch self {
        case .create: "Nouveau dossier"
        case .rename: "Renommer le dossier"
        }
    }

    var confirmTitle: String {
        switch self {
        case .create: "Créer"
        case .rename: "Renommer"
        }
    }

    /// Indication du champ, reprise si on valide un champ vide.
    var placeholder: String {
        switch self {
        case .create: "Nouveau dossier"
        case .rename: "Nom"
        }
    }
}

/// Colonne de détail : une pile de navigation par élément de la barre latérale.
struct LibraryDetailView: View {
    let selection: SidebarItem

    @Environment(LibraryStore.self) private var store
    @State private var navigation = BrowserNavigation()

    var body: some View {
        // Sur iOS 26, une vue poussée dans la pile n'hérite pas toujours de
        // l'environnement posé autour de la NavigationStack au moment de la
        // transition : on l'injecte donc explicitement sur chaque écran.
        NavigationStack(path: $navigation.path) {
            root
                .modifier(TrashUndoToast())
                .environment(store)
                .environment(navigation)
                .navigationDestination(for: URL.self) { folder in
                    FolderBrowserView(folder: folder)
                        .modifier(TrashUndoToast())
                        .environment(store)
                        .environment(navigation)
                }
        }
        .environment(navigation)
        .onAppear { navigation.rootTitle = rootTitle }
    }

    @ViewBuilder private var root: some View {
        switch selection {
        case .recents:
            RecentsView()
        case .onDevice:
            FolderBrowserView(folder: store.rootURL)
        case .folder(let url):
            FolderBrowserView(folder: url)
        case .trash:
            TrashView()
        }
    }

    private var rootTitle: String {
        switch selection {
        case .recents: "Récents"
        case .onDevice: store.rootName
        case .folder(let url): store.displayName(of: url)
        case .trash: "Récemment supprimés"
        }
    }
}

#Preview {
    let store = LibraryStore()
    ContentView()
        .environment(store)
        .environment(ToolPalette())
        .environment(SyncEngine(store: store))
}
