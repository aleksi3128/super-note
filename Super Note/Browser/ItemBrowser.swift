import Observation
import SwiftUI

enum BrowserViewMode: String, CaseIterable {
    case icons, list
}

enum BrowserContext: Equatable {
    case folder(URL)
    case search
    case recents
    case trash
}

struct MoveRequest: Identifiable {
    let id = UUID()
    let urls: [URL]
}

/// Pile de navigation d'une colonne de détail.
@Observable
final class BrowserNavigation {
    var path: [URL] = []
    var rootTitle = ""
}

/// Affiche une collection d'éléments en icônes ou en liste, avec sélection
/// multiple, menus contextuels, glisser-déposer, renommage et déplacement.
struct ItemBrowser: View {
    let items: [FileItem]
    let context: BrowserContext
    var keepsOrder = false
    var emptyTitle: String
    var emptySymbol: String
    var emptyMessage: String?
    /// Export PDF d'éléments (notes ou dossiers).
    var onExport: (([FileItem]) -> Void)?
    /// Actions de l'écran (nouvelle note, import, recherche…), publiées pour
    /// les raccourcis clavier ; la sélection et la suppression sont ajoutées ici.
    var commands = LibraryCommandActions()
    /// Seul l'écran au premier plan publie ses raccourcis.
    var isFrontmost = true

    @Environment(LibraryStore.self) private var store
    @Environment(BrowserNavigation.self) private var navigation
    /// Facultatif : tirer la liste vers le bas lance la synchronisation.
    @Environment(SyncEngine.self) private var sync: SyncEngine?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @AppStorage("browser.viewMode") private var viewMode: BrowserViewMode = .icons
    @AppStorage("browser.sortField") private var sortField: SortField = .name
    @AppStorage("browser.sortAscending") private var ascending = true
    @AppStorage("browser.iconSize") private var iconSize: BrowserIconSize = .medium

    @State private var isSelecting = false
    @State private var selection: Set<URL> = []
    @State private var renameTarget: FileItem?
    @State private var renameText = ""
    @State private var moveRequest: MoveRequest?
    @State private var pendingDeletion: [URL] = []
    /// Élément de la corbeille touché : « Récupérer » ou « Supprimer définitivement ».
    @State private var trashPrompt: URL?

    private var isTrash: Bool { context == .trash }

    private var showsEnclosingFolder: Bool {
        switch context {
        case .folder, .trash: false
        case .search, .recents: true
        }
    }

    private var displayedItems: [FileItem] {
        keepsOrder ? items : items.sorted(by: sortField, ascending: ascending)
    }

    private var selectedURLs: [URL] {
        displayedItems.map(\.url).filter(selection.contains)
    }

    private var allSelected: Bool {
        !items.isEmpty && selection.count == items.count
    }

    /// « 1 élément sélectionné », « 3 éléments sélectionnés ».
    private var selectionText: String {
        switch selection.count {
        case 0: "Aucune sélection"
        case 1: "1 élément sélectionné"
        default: "\(selection.count) éléments sélectionnés"
        }
    }

    /// Raccourcis publiés (rien quand l'éditeur plein écran est ouvert : il publie les siens).
    private var publishedCommands: LibraryCommandActions? {
        guard isFrontmost, store.openedNote == nil else { return nil }
        var actions = commands
        actions.selectAll = items.isEmpty ? nil : { selectAll() }
        actions.deleteSelection = isSelecting && !selection.isEmpty ? { deleteSelection() } : nil
        return actions
    }

    var body: some View {
        content
            .toolbar { browserToolbar }
            .toolbar { selectionToolbar }
            .alert("Renommer", isPresented: Binding(
                get: { renameTarget != nil },
                set: { if !$0 { renameTarget = nil } }
            )) {
                TextField("Nom", text: $renameText)
                Button("Annuler", role: .cancel) {}
                Button("Renommer") {
                    // Champ vidé : on garde le nom actuel.
                    if let target = renameTarget, !renameText.trimmingCharacters(in: .whitespaces).isEmpty {
                        store.rename(target.url, to: renameText)
                    }
                }
            }
            .sheet(item: $moveRequest) { request in
                FolderPickerView(urls: request.urls) {
                    selection.removeAll()
                    isSelecting = false
                }
                .environment(store)
            }
            .confirmationDialog(
                pendingDeletion.count > 1 ? "Supprimer \(pendingDeletion.count) éléments ?" : "Supprimer définitivement ?",
                isPresented: Binding(get: { !pendingDeletion.isEmpty }, set: { if !$0 { pendingDeletion = [] } }),
                titleVisibility: .visible
            ) {
                Button("Supprimer", role: .destructive) {
                    store.deletePermanently(pendingDeletion)
                    selection.subtract(pendingDeletion)
                }
            } message: {
                Text("Cette action est irréversible.")
            }
            .onChange(of: items) {
                selection.formIntersection(items.map(\.url))
            }
            .focusedSceneValue(\.libraryActions, publishedCommands)
    }

    // MARK: - Contenu

    @ViewBuilder private var content: some View {
        if items.isEmpty {
            ContentUnavailableView {
                Label(emptyTitle, systemImage: emptySymbol)
            } description: {
                if let emptyMessage { Text(emptyMessage) }
            } actions: {
                if context != .search && context != .trash {
                    if let newNote = commands.newNote {
                        Button("Nouvelle note", systemImage: "square.and.pencil", action: newNote)
                            .buttonStyle(.borderedProminent)
                    }
                    if let importFile = commands.importFile {
                        Button("Importer un PDF ou une image", systemImage: "square.and.arrow.down", action: importFile)
                    }
                }
            }
        } else if viewMode == .icons {
            iconGrid
        } else {
            listView
        }
    }

    private var iconGrid: some View {
        ScrollView {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: iconSize.cellWidth, maximum: iconSize.cellWidth + 42), spacing: 12, alignment: .top)],
                spacing: 20
            ) {
                ForEach(displayedItems) { item in
                    decorated(item) {
                        ItemGridCell(item: item, isSelecting: isSelecting, isSelected: selection.contains(item.url), iconSize: iconSize.icon)
                    }
                }
            }
            .padding(20)
        }
        .refreshable { await sync?.syncNow() }
    }

    private var listView: some View {
        List {
            Section {
                ForEach(displayedItems) { item in
                    decorated(item, cornerRadius: 8) {
                        ItemListRow(
                            item: item,
                            isSelecting: isSelecting,
                            isSelected: selection.contains(item.url),
                            showsColumns: horizontalSizeClass == .regular
                        )
                    }
                    .listRowBackground(selection.contains(item.url) ? Color.accentColor.opacity(0.12) : nil)
                    .swipeActions(edge: .trailing) {
                        if isTrash {
                            Button(role: .destructive) { pendingDeletion = [item.url] } label: {
                                Label("Supprimer", systemImage: "trash")
                            }
                            Button { store.restore([item.url]) } label: {
                                Label("Récupérer", systemImage: "arrow.uturn.backward")
                            }
                            .tint(.blue)
                        } else {
                            Button(role: .destructive) { store.moveToTrash([item.url], offeringUndo: true) } label: {
                                Label("Supprimer", systemImage: "trash")
                            }
                        }
                    }
                }
            } header: {
                if horizontalSizeClass == .regular {
                    listHeader
                }
            }
        }
        .listStyle(.plain)
        .refreshable { await sync?.syncNow() }
    }

    private var listHeader: some View {
        HStack(spacing: 12) {
            Color.clear.frame(width: isSelecting ? 76 : 40, height: 1)
            headerButton(.name).frame(maxWidth: .infinity, alignment: .leading)
            headerButton(.date).frame(width: ListColumns.date, alignment: .leading)
            headerButton(.kind).frame(width: ListColumns.kind, alignment: .leading)
            Text("Contenu")
                .foregroundStyle(.secondary)
                .frame(width: ListColumns.content, alignment: .leading)
        }
        .font(.footnote.weight(.semibold))
    }

    private func headerButton(_ field: SortField) -> some View {
        Button {
            sort(by: field)
        } label: {
            HStack(spacing: 4) {
                Text(field.title)
                if !keepsOrder && sortField == field {
                    Image(systemName: ascending ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.bold))
                }
            }
            .foregroundStyle(!keepsOrder && sortField == field ? .primary : .secondary)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .disabled(keepsOrder)
    }

    private func decorated<Content: View>(
        _ item: FileItem,
        cornerRadius: CGFloat = 14,
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        content()
            .contentShape(Rectangle())
            .onTapGesture { activate(item) }
            .accessibilityAction { activate(item) }
            .contextMenu { menu(for: item) }
            .modifier(TrashPrompt(item: item, isEnabled: isTrash, prompt: $trashPrompt))
            .modifier(DraggableItem(item: item, isEnabled: !isTrash && !isSelecting))
            .modifier(FolderDropTarget(folder: item.url, isEnabled: item.isFolder && !isTrash, cornerRadius: cornerRadius))
    }

    // MARK: - Actions

    private func activate(_ item: FileItem) {
        if isSelecting {
            if selection.contains(item.url) {
                selection.remove(item.url)
            } else {
                selection.insert(item.url)
            }
        } else if isTrash {
            // Un élément supprimé ne s'ouvre pas : on propose de le récupérer.
            trashPrompt = item.url
        } else if item.isFolder {
            navigation.path.append(item.url)
        } else {
            store.openedNote = OpenedNote(url: item.url)
        }
    }

    private func selectAll() {
        withAnimation(.snappy) {
            isSelecting = true
            selection = Set(items.map(\.url))
        }
    }

    private func deleteSelection() {
        if isTrash {
            pendingDeletion = selectedURLs
        } else {
            store.moveToTrash(selectedURLs, offeringUndo: true)
            selection.removeAll()
        }
    }

    private func sort(by field: SortField) {
        if sortField == field {
            ascending.toggle()
        } else {
            sortField = field
            ascending = field.defaultAscending
        }
    }

    @ViewBuilder private func menu(for item: FileItem) -> some View {
        if isTrash {
            Button { store.restore([item.url]) } label: {
                Label("Récupérer", systemImage: "arrow.uturn.backward")
            }
            Button(role: .destructive) { pendingDeletion = [item.url] } label: {
                Label("Supprimer définitivement", systemImage: "trash")
            }
        } else {
            Button { activate(item) } label: {
                Label("Ouvrir", systemImage: item.isFolder ? "folder" : "doc.text")
            }
            if showsEnclosingFolder {
                Button { navigation.path.append(item.url.deletingLastPathComponent()) } label: {
                    Label("Afficher dans le dossier", systemImage: "folder.badge.questionmark")
                }
            }
            Divider()
            Button {
                renameText = item.name
                renameTarget = item
            } label: {
                Label("Renommer", systemImage: "pencil")
            }
            Button { store.duplicate([item.url]) } label: {
                Label("Dupliquer", systemImage: "plus.square.on.square")
            }
            Button { moveRequest = MoveRequest(urls: [item.url]) } label: {
                Label("Déplacer", systemImage: "folder")
            }
            if item.isFolder {
                FolderColorPicker(current: item.folderColor) { store.setFolderColor($0, for: item.url) }
                Button { store.setFavorite(!item.isFavorite, for: item.url) } label: {
                    Label(
                        item.isFavorite ? "Retirer des favoris" : "Ajouter aux favoris",
                        systemImage: item.isFavorite ? "star.slash" : "star"
                    )
                }
            }
            Button { onExport?([item]) } label: {
                Label("Exporter en PDF", systemImage: "square.and.arrow.up")
            }
            Divider()
            Button(role: .destructive) { store.moveToTrash([item.url], offeringUndo: true) } label: {
                Label("Supprimer", systemImage: "trash")
            }
        }
    }

    // MARK: - Barres d'outils

    @ToolbarContentBuilder private var browserToolbar: some ToolbarContent {
        if isSelecting {
            ToolbarItem(placement: .topBarTrailing) {
                Button(allSelected ? "Tout désélectionner" : "Tout sélectionner") {
                    withAnimation(.snappy) {
                        if allSelected { selection.removeAll() } else { selection = Set(items.map(\.url)) }
                    }
                }
                .disabled(items.isEmpty)
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                presentationMenu
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button(isSelecting ? "OK" : "Sélectionner") {
                withAnimation(.snappy) {
                    isSelecting.toggle()
                    if !isSelecting { selection.removeAll() }
                }
            }
            .fontWeight(isSelecting ? .semibold : nil)
            .disabled(items.isEmpty && !isSelecting)
        }
    }

    private var presentationMenu: some View {
        Menu {
            Picker("Présentation", selection: $viewMode) {
                Label("Icônes", systemImage: "square.grid.2x2").tag(BrowserViewMode.icons)
                Label("Liste", systemImage: "list.bullet").tag(BrowserViewMode.list)
            }
            .pickerStyle(.inline)
            if viewMode == .icons {
                Picker("Taille des icônes", selection: $iconSize) {
                    ForEach(BrowserIconSize.allCases) { size in
                        Text(size.title).tag(size)
                    }
                }
                .pickerStyle(.menu)
            }
            if !keepsOrder {
                Section("Trier par") {
                    ForEach(SortField.allCases) { field in
                        Button {
                            sort(by: field)
                        } label: {
                            if sortField == field {
                                Label(field.title, systemImage: ascending ? "chevron.up" : "chevron.down")
                            } else {
                                Text(field.title)
                            }
                        }
                    }
                }
            }
        } label: {
            Label("Présentation", systemImage: viewMode == .icons ? "square.grid.2x2" : "list.bullet")
        }
    }

    @ToolbarContentBuilder private var selectionToolbar: some ToolbarContent {
        if isSelecting {
            if isTrash {
                ToolbarItem(placement: .bottomBar) {
                    Button("Récupérer") {
                        store.restore(selectedURLs)
                        selection.removeAll()
                    }
                    .disabled(selection.isEmpty)
                }
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) {
                    selectionCount
                }
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) {
                    Button("Supprimer", role: .destructive) { pendingDeletion = selectedURLs }
                        .disabled(selection.isEmpty)
                }
            } else {
                ToolbarItem(placement: .bottomBar) {
                    Button { store.duplicate(selectedURLs) } label: {
                        Label("Dupliquer", systemImage: "plus.square.on.square")
                    }
                    .disabled(selection.isEmpty)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button { moveRequest = MoveRequest(urls: selectedURLs) } label: {
                        Label("Déplacer", systemImage: "folder")
                    }
                    .disabled(selection.isEmpty)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button {
                        onExport?(displayedItems.filter { selection.contains($0.url) })
                    } label: {
                        Label("Exporter en PDF", systemImage: "square.and.arrow.up")
                    }
                    .disabled(selection.isEmpty)
                }
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) {
                    selectionCount
                }
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) {
                    Button(role: .destructive) {
                        deleteSelection()
                    } label: {
                        Label("Supprimer", systemImage: "trash")
                    }
                    .disabled(selection.isEmpty)
                }
            }
        }
    }

    private var selectionCount: some View {
        Text(selectionText)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .fixedSize()
    }
}

/// Toucher un élément de « Récemment supprimés » : le récupérer ou l'effacer.
private struct TrashPrompt: ViewModifier {
    let item: FileItem
    let isEnabled: Bool
    @Binding var prompt: URL?

    @Environment(LibraryStore.self) private var store

    func body(content: Content) -> some View {
        if isEnabled {
            content.confirmationDialog(
                item.name,
                isPresented: Binding(get: { prompt == item.url }, set: { if !$0 { prompt = nil } }),
                titleVisibility: .visible
            ) {
                Button("Récupérer") { store.restore([item.url]) }
                Button("Supprimer définitivement", role: .destructive) { store.deletePermanently([item.url]) }
            } message: {
                Text(item.isFolder
                     ? "Ce dossier a été supprimé. Récupérez-le pour l'ouvrir à nouveau. La suppression définitive est irréversible."
                     : "Cette note a été supprimée. Récupérez-la pour l'ouvrir à nouveau. La suppression définitive est irréversible.")
            }
        } else {
            content
        }
    }
}
