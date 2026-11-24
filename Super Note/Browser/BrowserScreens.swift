import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Contenu d'un dossier : création, recherche récursive, menu du titre
/// pour remonter dans la hiérarchie.
struct FolderBrowserView: View {
    let folder: URL

    @Environment(LibraryStore.self) private var store
    @Environment(BrowserNavigation.self) private var navigation
    @State private var items: [FileItem] = []
    @State private var query = ""
    @FocusState private var isSearchFocused: Bool
    @State private var isCreatingFolder = false
    @State private var newFolderName = ""
    @State private var isImporting = false
    @State private var isPickingPhotos = false
    @State private var photoSelection: [PhotosPickerItem] = []
    @State private var isScanning = false
    /// Note à ouvrir une fois le scanner refermé.
    @State private var scannedNote: URL?
    @State private var exportRequest: [FileItem]?

    private static let newFolderPlaceholder = "Nouveau dossier"

    /// Dans la pile, seul l'écran du dessus publie ses raccourcis.
    private var isFrontmost: Bool {
        navigation.path.last.map { $0 == folder } ?? true
    }

    private var commands: LibraryCommandActions {
        LibraryCommandActions(
            newNote: newNote,
            newFolder: requestNewFolder,
            importFile: { isImporting = true },
            scanDocument: DocumentScannerView.isSupported ? { isScanning = true } : nil,
            search: { isSearchFocused = true }
        )
    }

    var body: some View {
        ItemBrowser(
            items: items,
            context: query.isEmpty ? .folder(folder) : .search,
            emptyTitle: query.isEmpty ? "Dossier vide" : "Aucun résultat",
            emptySymbol: query.isEmpty ? "folder" : "magnifyingglass",
            emptyMessage: query.isEmpty
                ? "Créez une note ou un dossier, importez un PDF ou une image, ou glissez des éléments ici."
                : "Aucune note ne contient « \(query) », ni dans son nom ni dans son écriture.",
            onExport: { exportRequest = $0 },
            commands: commands,
            isFrontmost: isFrontmost
        )
        .modifier(PDFExportModifier(request: $exportRequest))
        .navigationTitle(store.displayName(of: folder))
        .searchable(text: $query, prompt: SearchPrompt.text)
        .searchFocused($isSearchFocused)
        .toolbarTitleMenu { hierarchyMenu }
        .toolbar {
            // Bouton « + » séparé des autres et en couleur d'accent.
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) {
                newItemMenu
            }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.pdf, .image], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            var imported: URL?
            for url in urls {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else {
                    store.report("Impossible d'importer « \(url.lastPathComponent) »", "Le fichier n'a pas pu être lu. S'il est stocké en ligne, attendez la fin de son téléchargement.")
                    continue
                }
                imported = store.importFile(data, fileExtension: url.pathExtension, named: url.deletingPathExtension().lastPathComponent, in: folder) ?? imported
            }
            if urls.count == 1, let imported { store.openedNote = OpenedNote(url: imported) }
        }
        .photosPicker(isPresented: $isPickingPhotos, selection: $photoSelection, maxSelectionCount: 20, matching: .images)
        .onChange(of: photoSelection) {
            guard !photoSelection.isEmpty else { return }
            let selection = photoSelection
            photoSelection = []
            Task { await importPhotos(selection) }
        }
        .fullScreenCover(isPresented: $isScanning, onDismiss: {
            if let scannedNote {
                store.openedNote = OpenedNote(url: scannedNote)
                self.scannedNote = nil
            }
        }) {
            DocumentScannerView { result in
                handleScan(result)
                isScanning = false
            }
            .ignoresSafeArea()
        }
        .alert("Nouveau dossier", isPresented: $isCreatingFolder) {
            TextField(Self.newFolderPlaceholder, text: $newFolderName)
            Button("Annuler", role: .cancel) {}
            Button("Créer") {
                let name = newFolderName.trimmingCharacters(in: .whitespaces)
                store.createFolder(in: folder, named: name.isEmpty ? Self.newFolderPlaceholder : name)
            }
        }
        .task(id: "\(store.revision)|\(query)") {
            if query.isEmpty {
                items = store.items(in: folder)
            } else {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                items = await store.search(query, under: folder)
            }
        }
        .refreshable { store.refresh() }
    }

    /// Un seul bouton « + » : un toucher crée une note, un appui prolongé
    /// propose les autres choix.
    private var newItemMenu: some View {
        Menu {
            Button(action: newNote) {
                Label("Note", systemImage: "square.and.pencil")
            }
            Button(action: requestNewFolder) {
                Label("Dossier", systemImage: "folder.badge.plus")
            }
            Divider()
            Button { isImporting = true } label: {
                Label("Importer un PDF ou une image", systemImage: "square.and.arrow.down")
            }
            Button { isPickingPhotos = true } label: {
                Label("Photo", systemImage: "photo.on.rectangle")
            }
            if DocumentScannerView.isSupported {
                Button { isScanning = true } label: {
                    Label("Scanner un document", systemImage: "doc.viewfinder")
                }
            }
        } label: {
            Label("Nouvelle note", systemImage: "plus")
        } primaryAction: {
            newNote()
        }
        .menuStyle(.button)
        .buttonStyle(.glassProminent)
        .tint(.accentColor)
        .accessibilityHint("Maintenez pour créer un dossier, importer ou scanner un document.")
        .accessibilityAction(named: "Nouveau dossier", requestNewFolder)
        .accessibilityAction(named: "Importer un PDF ou une image") { isImporting = true }
        .accessibilityAction(named: "Photo") { isPickingPhotos = true }
    }

    private func newNote() {
        if let url = store.createNote(in: folder) {
            store.openedNote = OpenedNote(url: url)
        }
    }

    private func requestNewFolder() {
        newFolderName = ""
        isCreatingFolder = true
    }

    private func importPhotos(_ selection: [PhotosPickerItem]) async {
        var imported: URL?
        let title = "Photo du \(LibraryStore.dateTitle())"
        for item in selection {
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else { continue }
                imported = store.importFile(data, fileExtension: "jpg", named: title, in: folder) ?? imported
            } catch {
                store.report("Impossible d'importer la photo", error: error)
            }
        }
        if selection.count == 1, let imported { store.openedNote = OpenedNote(url: imported) }
    }

    private func handleScan(_ result: Result<Data, Error>?) {
        switch result {
        case .success(let data):
            scannedNote = store.importPDF(data, named: "Numérisation du \(LibraryStore.dateTitle())", in: folder)
        case .failure(let error):
            store.report("Impossible de scanner le document", error: error)
        case nil:
            break
        }
    }

    /// Comme dans Fichiers : toucher le titre affiche les dossiers parents.
    @ViewBuilder private var hierarchyMenu: some View {
        if let index = navigation.path.lastIndex(of: folder) {
            ForEach((0..<index).reversed(), id: \.self) { i in
                Button {
                    navigation.path = Array(navigation.path.prefix(i + 1))
                } label: {
                    Label(store.displayName(of: navigation.path[i]), systemImage: "folder")
                }
            }
            Button {
                navigation.path.removeAll()
            } label: {
                Label(navigation.rootTitle, systemImage: "arrow.up.to.line")
            }
        }
    }
}

/// Même invite partout : la recherche porte sur les noms et le contenu.
enum SearchPrompt {
    static let text = "Rechercher (noms, écriture, PDF)"
}

struct RecentsView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(BrowserNavigation.self) private var navigation
    @State private var items: [FileItem] = []
    @State private var query = ""
    @FocusState private var isSearchFocused: Bool
    @State private var exportRequest: [FileItem]?

    var body: some View {
        ItemBrowser(
            items: items,
            context: query.isEmpty ? .recents : .search,
            keepsOrder: true,
            emptyTitle: query.isEmpty ? "Aucune note récente" : "Aucun résultat",
            emptySymbol: query.isEmpty ? "clock" : "magnifyingglass",
            emptyMessage: query.isEmpty
                ? "Les notes que vous modifiez apparaîtront ici."
                : "Aucune note ne contient « \(query) », ni dans son nom ni dans son écriture.",
            onExport: { exportRequest = $0 },
            commands: LibraryCommandActions(
                newNote: {
                    if let url = store.createNote(in: store.rootURL) {
                        store.openedNote = OpenedNote(url: url)
                    }
                },
                search: { isSearchFocused = true }
            ),
            isFrontmost: navigation.path.isEmpty
        )
        .modifier(PDFExportModifier(request: $exportRequest))
        .navigationTitle("Récents")
        .searchable(text: $query, prompt: SearchPrompt.text)
        .searchFocused($isSearchFocused)
        .task(id: "\(store.revision)|\(query)") {
            if query.isEmpty {
                items = store.recentNotes()
            } else {
                // Comme dans les dossiers : noms et contenu de toutes les notes.
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                items = await store.search(query, under: store.rootURL)
                    .filter { !$0.isFolder }
                    .sorted { $0.modificationDate > $1.modificationDate }
            }
        }
    }
}

struct TrashView: View {
    @Environment(LibraryStore.self) private var store
    @State private var items: [FileItem] = []
    @State private var isConfirmingEmpty = false

    var body: some View {
        ItemBrowser(
            items: items,
            context: .trash,
            emptyTitle: "Aucun élément",
            emptySymbol: "trash",
            emptyMessage: "Les éléments supprimés restent ici 30 jours avant d'être effacés."
        )
        .navigationTitle("Récemment supprimés")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Tout supprimer", role: .destructive) { isConfirmingEmpty = true }
                    .disabled(items.isEmpty)
            }
        }
        .confirmationDialog("Vider « Récemment supprimés » ?", isPresented: $isConfirmingEmpty, titleVisibility: .visible) {
            Button("Tout supprimer", role: .destructive) { store.emptyTrash() }
        } message: {
            Text("Cette action est irréversible.")
        }
        .task(id: store.revision) { items = store.trashedItems() }
    }
}

/// Feuille « Déplacer » : arborescence de tous les dossiers.
struct FolderPickerView: View {
    let urls: [URL]
    var onMoved: () -> Void = {}

    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [LibraryStore.FolderRow] = []
    @State private var destination: URL?

    var body: some View {
        NavigationStack {
            List(rows) { row in
                Button {
                    destination = row.url
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: row.depth == 0 ? store.rootSymbol : "folder.fill")
                            .foregroundStyle(row.depth == 0 ? Color.secondary : row.color.color)
                            .frame(width: 24)
                        Text(row.name)
                        Spacer()
                        if destination == row.url {
                            Image(systemName: "checkmark")
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .padding(.leading, CGFloat(row.depth) * 20)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityAddTraits(destination == row.url ? .isSelected : [])
            }
            .navigationTitle(urls.count == 1 ? "Déplacer 1 élément" : "Déplacer \(urls.count) éléments")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Déplacer") {
                        if let destination {
                            store.move(urls, to: destination)
                            onMoved()
                        }
                        dismiss()
                    }
                    .disabled(destination == nil)
                }
            }
            .task { rows = store.folderTree(excluding: urls) }
        }
    }
}

/// Exporte des notes (ou des dossiers entiers) en un seul PDF, puis ouvre la
/// feuille de partage (Enregistrer dans Fichiers, AirDrop, Mail…).
struct PDFExportModifier: ViewModifier {
    @Binding var request: [FileItem]?

    @Environment(LibraryStore.self) private var store
    @State private var shareItem: ShareItem?

    func body(content: Content) -> some View {
        content
            .overlay {
                if request != nil {
                    ProgressView("Création du PDF…")
                        .padding(24)
                        .glassEffect(.regular, in: .rect(cornerRadius: 18))
                }
            }
            .task(id: request?.map(\.url)) {
                guard let items = request else { return }
                defer { request = nil }
                let urls = store.notes(in: items)
                guard !urls.isEmpty else {
                    store.report("Rien à exporter", "Ces dossiers ne contiennent aucune note.")
                    return
                }
                let title = items.count == 1 ? items[0].name : "Notes Super Note"
                do {
                    shareItem = ShareItem(url: try await NoteExporter.exportPDF(of: urls, title: title))
                } catch {
                    store.report("Impossible d'exporter en PDF", error: error)
                }
            }
            .sheet(item: $shareItem) { item in
                ShareSheet(items: [item.url])
            }
    }
}
