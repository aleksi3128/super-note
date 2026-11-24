import Foundation
import Observation
import UIKit

struct OpenedNote: Identifiable, Hashable {
    let url: URL
    var id: URL { url }
}

/// Source de vérité de la bibliothèque. Les dossiers sont de vrais dossiers
/// dans « Documents » (visibles aussi dans l'app Fichiers) et chaque note est
/// un fichier `.supernote`. Favoris et infos de corbeille sont stockés en
/// attributs étendus sur les fichiers eux-mêmes.
@Observable
final class LibraryStore {
    let rootURL: URL
    let trashURL: URL

    /// Incrémenté à chaque modification : les vues rechargent leur contenu.
    private(set) var revision = 0
    var openedNote: OpenedNote?
    /// Notes ouvertes dans l'éditeur (la synchronisation les laisse de côté).
    var editingURLs: [URL] = []
    /// Erreur à afficher (titre selon l'action + message compréhensible).
    var error: LibraryError?
    /// Éléments tout juste mis à la corbeille, qu'on peut encore remettre en place.
    var trashUndo: TrashUndo?

    /// Compatibilité : « Titre.\nDétail » devient une `LibraryError`.
    var errorMessage: String? {
        get { error.map { $0.message.isEmpty ? $0.title : "\($0.title)\n\($0.message)" } }
        set { error = newValue.map { LibraryError(legacyMessage: $0) } }
    }

    struct TrashUndo: Identifiable, Equatable {
        let id = UUID()
        /// Adresses des éléments dans la corbeille.
        let trashedURLs: [URL]

        var message: String {
            trashedURLs.count == 1
                ? "Déplacé dans Récemment supprimés"
                : "\(trashedURLs.count) éléments déplacés dans Récemment supprimés"
        }
    }

    private static let trashRetention: TimeInterval = 30 * 24 * 3600
    private let resourceKeys: [URLResourceKey] = [
        .isDirectoryKey, .contentModificationDateKey, .creationDateKey, .fileSizeKey,
    ]

    convenience init() {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.init(
            rootURL: fm.urls(for: .documentDirectory, in: .userDomainMask)[0],
            trashURL: support.appending(path: "Trash", directoryHint: .isDirectory)
        )
    }

    init(rootURL: URL, trashURL: URL) {
        self.rootURL = rootURL
        self.trashURL = trashURL
        try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: trashURL, withIntermediateDirectories: true)
    }

    func refresh() { revision += 1 }

    // MARK: - Noms et chemins

    var rootName: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "Sur mon iPad" : "Sur mon iPhone"
    }

    var rootSymbol: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
    }

    func displayName(of url: URL) -> String {
        if isRoot(url) { return rootName }
        if url.pathExtension.lowercased() == NoteFile.fileExtension {
            return url.deletingPathExtension().lastPathComponent
        }
        return url.lastPathComponent
    }

    func isRoot(_ url: URL) -> Bool { key(url) == key(rootURL) }

    /// Chemin normalisé (sans `/private`, sans `/` final) pour comparer des URL.
    private func key(_ url: URL) -> String {
        var path = url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }

    private func isInside(_ url: URL, of folder: URL) -> Bool {
        key(url).hasPrefix(key(folder) + "/")
    }

    private func isInLibrary(_ url: URL) -> Bool {
        isInside(url, of: rootURL) || isInside(url, of: trashURL)
    }

    private func relativePath(of url: URL) -> String {
        let root = key(rootURL)
        let path = key(url)
        guard path.hasPrefix(root) else { return "" }
        return String(path.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDir) && isDir.boolValue
    }

    private func baseName(of url: URL) -> String {
        isDirectory(url) ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
    }

    private func isListable(_ url: URL) -> Bool {
        isDirectory(url) || url.pathExtension.lowercased() == NoteFile.fileExtension
    }

    // MARK: - Lecture

    func item(at url: URL) -> FileItem? {
        guard let values = try? url.resourceValues(forKeys: Set(resourceKeys)) else { return nil }
        let isFolder = values.isDirectory ?? false
        guard isFolder || url.pathExtension.lowercased() == NoteFile.fileExtension else { return nil }

        var trashInfo: TrashInfo?
        if let data = url.extendedAttribute(FileAttributes.trash) {
            trashInfo = try? JSONDecoder().decode(TrashInfo.self, from: data)
        }

        return FileItem(
            url: url,
            isFolder: isFolder,
            name: isFolder ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent,
            modificationDate: values.contentModificationDate ?? .distantPast,
            creationDate: values.creationDate ?? .distantPast,
            size: Int64(values.fileSize ?? 0),
            childCount: isFolder ? visibleChildCount(of: url) : 0,
            isFavorite: url.extendedAttribute(FileAttributes.favorite) != nil,
            trashInfo: trashInfo,
            folderColor: isFolder
                ? url.extendedAttribute(FileAttributes.folderColor)
                    .flatMap { String(data: $0, encoding: .utf8) }
                    .flatMap(FolderColor.init(rawValue:)) ?? .blue
                : .blue
        )
    }

    func items(in folder: URL) -> [FileItem] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: resourceKeys, options: [.skipsHiddenFiles]
        )) ?? []
        return urls.compactMap { item(at: $0) }
    }

    /// Tous les éléments sous un dossier, récursivement.
    func allItems(under folder: URL) -> [FileItem] {
        guard let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: resourceKeys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }
        var result: [FileItem] = []
        for case let url as URL in enumerator {
            if let item = item(at: url) { result.append(item) }
        }
        return result
    }

    private func visibleChildCount(of folder: URL) -> Int {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []
        return urls.filter(isListable).count
    }

    func recentNotes(limit: Int = 40) -> [FileItem] {
        Array(
            allItems(under: rootURL)
                .filter { !$0.isFolder }
                .sorted { $0.modificationDate > $1.modificationDate }
                .prefix(limit)
        )
    }

    /// Cherche dans les noms, l'écriture manuscrite reconnue et le texte des PDF.
    func search(_ query: String, under folder: URL) async -> [FileItem] {
        let items = allItems(under: folder)
        let notes = items.filter { !$0.isFolder }.map { ($0.url, $0.modificationDate) }
        let snippets = await SearchIndex.shared.snippets(matching: query, in: notes)
        return items.compactMap { item in
            var item = item
            item.snippet = snippets[item.url]
            return item.name.localizedStandardContains(query) || item.snippet != nil ? item : nil
        }
    }

    func favoriteFolders() -> [FileItem] {
        allItems(under: rootURL)
            .filter { $0.isFolder && $0.isFavorite }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Éléments de la corbeille ; purge au passage ceux de plus de 30 jours.
    func trashedItems() -> [FileItem] {
        let items = items(in: trashURL)
        let expired = items.filter {
            guard let date = $0.trashInfo?.date else { return false }
            return Date.now.timeIntervalSince(date) > Self.trashRetention
        }
        for item in expired { try? FileManager.default.removeItem(at: item.url) }
        return items.filter { !expired.contains($0) }
    }

    struct FolderRow: Identifiable, Hashable {
        let url: URL
        let name: String
        let depth: Int
        var color: FolderColor = .blue
        var id: URL { url }
    }

    struct FolderNode: Identifiable, Hashable {
        let url: URL
        let name: String
        var color: FolderColor = .blue
        var children: [FolderNode]?
        var id: URL { url }
    }

    /// Arbre des dossiers pour la barre latérale (`children` nil = pas de flèche).
    func folderNodes(in folder: URL? = nil, depth: Int = 0) -> [FolderNode] {
        items(in: folder ?? rootURL)
            .filter(\.isFolder)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { item in
                let children = depth < 8 ? folderNodes(in: item.url, depth: depth + 1) : []
                return FolderNode(url: item.url, name: item.name, color: item.folderColor, children: children.isEmpty ? nil : children)
            }
    }

    func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    /// Arborescence aplatie des dossiers, pour la feuille « Déplacer ».
    func folderTree(excluding excluded: [URL]) -> [FolderRow] {
        let excludedKeys = Set(excluded.map(key))
        var rows: [FolderRow] = [FolderRow(url: rootURL, name: rootName, depth: 0)]
        func visit(_ folder: URL, depth: Int) {
            let children = items(in: folder)
                .filter(\.isFolder)
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            for child in children where !excludedKeys.contains(key(child.url)) {
                rows.append(FolderRow(url: child.url, name: child.name, depth: depth, color: child.folderColor))
                visit(child.url, depth: depth + 1)
            }
        }
        visit(rootURL, depth: 1)
        return rows
    }

    // MARK: - Création

    private func sanitized(_ name: String) -> String? {
        let cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !cleaned.hasPrefix(".") else { return nil }
        return cleaned
    }

    private func uniqueURL(in folder: URL, baseName: String, isFolder: Bool, startingAt first: Int = 1) -> URL {
        var index = first
        while true {
            let name = index == 1 ? baseName : "\(baseName) \(index)"
            let candidate = isFolder
                ? folder.appending(path: name, directoryHint: .isDirectory)
                : folder.appending(path: "\(name).\(NoteFile.fileExtension)", directoryHint: .notDirectory)
            if !FileManager.default.fileExists(atPath: candidate.path(percentEncoded: false)) {
                return candidate
            }
            index += 1
        }
    }

    @discardableResult
    private func attempt(_ title: String, _ body: () throws -> Void) -> Bool {
        do {
            try body()
            return true
        } catch {
            self.error = LibraryError(title: title, error: error)
            return false
        }
    }

    /// Affiche une erreur dont on connaît déjà l'explication.
    func report(_ title: String, _ message: String = "") {
        error = LibraryError(title: title, message: message)
    }

    /// Affiche une erreur système avec un titre selon l'action.
    func report(_ title: String, error: Error) {
        self.error = LibraryError(title: title, error: error)
    }

    @discardableResult
    func createFolder(in folder: URL, named name: String = "Nouveau dossier") -> URL? {
        let url = uniqueURL(in: folder, baseName: sanitized(name) ?? "Nouveau dossier", isFolder: true)
        let ok = attempt("Impossible de créer le dossier") {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        }
        refresh()
        return ok ? url : nil
    }

    /// Crée une note vide, nommée par défaut d'après la date et l'heure.
    @discardableResult
    func createNote(in folder: URL, named name: String? = nil) -> URL? {
        let url = uniqueURL(in: folder, baseName: name.flatMap(sanitized) ?? Self.defaultNoteTitle(), isFolder: false)
        let ok = attempt("Impossible de créer la note") {
            try NoteFile().write(to: url)
        }
        refresh()
        return ok ? url : nil
    }

    // MARK: - Titres par défaut

    private static let french = Locale(identifier: "fr_FR")

    /// « 16 nov. 2026 à 14h32 » (sans « : » ni « / », interdits dans un nom de fichier).
    static func dateTitle(for date: Date = .now) -> String {
        let day = date.formatted(Date.FormatStyle().day().month(.abbreviated).year().locale(french))
        let time = date.formatted(Date.FormatStyle().hour(.defaultDigits(amPM: .omitted)).minute(.twoDigits).locale(french))
        let text = "\(day) à \(time.replacingOccurrences(of: ":", with: "h"))"
        // Espaces insécables de l'ICU → espaces simples.
        return text.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    /// « Note du 16 nov. 2026 à 14h32 ».
    static func defaultNoteTitle(for date: Date = .now) -> String {
        "Note du \(dateTitle(for: date))"
    }

    /// Vrai pour un titre donné automatiquement, que l'utilisateur n'a pas
    /// choisi : « Note sans titre », « Note sans titre 2 », « Note sans titre (2) »
    /// (ancien format) ou « Note du 16 nov. 2026 à 14h32 » (éventuellement suivi
    /// d'un numéro, « … 14h32 2 »).
    nonisolated static func isDefaultNoteTitle(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.wholeMatch(of: #/Note sans titre(?: (?:\d+|\(\d+\)))?/#) != nil
            || trimmed.wholeMatch(of: #/Note du \d{1,2}(?:er)? \S+ \d{4} à \d{1,2}h\d{2}(?: (?:\d+|\(\d+\)))?/#) != nil
    }

    // MARK: - Modification

    /// Renomme un élément et renvoie sa nouvelle URL (nil en cas d'échec).
    @discardableResult
    func rename(_ url: URL, to newName: String) -> URL? {
        guard let name = sanitized(newName) else {
            report("Impossible de renommer", "Ce nom n'est pas valide. Il ne peut pas être vide ni commencer par un point.")
            return nil
        }
        let isFolder = isDirectory(url)
        let parent = url.deletingLastPathComponent()
        let target = isFolder
            ? parent.appending(path: name, directoryHint: .isDirectory)
            : parent.appending(path: "\(name).\(NoteFile.fileExtension)", directoryHint: .notDirectory)

        if key(target) == key(url) { return url }
        let caseOnlyChange = key(target).lowercased() == key(url).lowercased()
        if !caseOnlyChange && FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) {
            report("Impossible de renommer", "Un élément nommé « \(name) » existe déjà à cet emplacement.")
            return nil
        }

        let ok = attempt("Impossible de renommer « \(baseName(of: url)) »") {
            if caseOnlyChange {
                let temp = parent.appending(path: ".rename-\(UUID().uuidString)")
                try FileManager.default.moveItem(at: url, to: temp)
                try FileManager.default.moveItem(at: temp, to: target)
            } else {
                try FileManager.default.moveItem(at: url, to: target)
            }
        }
        refresh()
        return ok ? target : nil
    }

    func duplicate(_ urls: [URL]) {
        for url in urls where isInside(url, of: rootURL) {
            let target = uniqueURL(
                in: url.deletingLastPathComponent(), baseName: baseName(of: url),
                isFolder: isDirectory(url), startingAt: 2
            )
            attempt("Impossible de dupliquer « \(baseName(of: url)) »") {
                try FileManager.default.copyItem(at: url, to: target)
            }
        }
        refresh()
    }

    func move(_ urls: [URL], to folder: URL) {
        for url in urls where isInside(url, of: rootURL) {
            if key(url.deletingLastPathComponent()) == key(folder) { continue }
            if key(folder) == key(url) || isInside(folder, of: url) {
                report("Impossible de déplacer « \(baseName(of: url)) »", "Un dossier ne peut pas être déplacé à l'intérieur de lui-même.")
                continue
            }
            let target = uniqueURL(in: folder, baseName: baseName(of: url), isFolder: isDirectory(url))
            attempt("Impossible de déplacer « \(baseName(of: url)) »") {
                try FileManager.default.moveItem(at: url, to: target)
            }
        }
        refresh()
    }

    // MARK: - Corbeille

    /// Place des éléments dans « Récemment supprimés » et renvoie leurs
    /// adresses dans la corbeille. `offeringUndo` affiche le message
    /// « Déplacé dans Récemment supprimés » avec un bouton « Annuler »
    /// (suppression faite par l'utilisateur, pas par la synchronisation).
    @discardableResult
    func moveToTrash(_ urls: [URL], offeringUndo: Bool = false) -> [URL] {
        var trashed: [URL] = []
        // Un élément dont le dossier est aussi supprimé part avec lui.
        let topLevel = urls.filter { url in
            !urls.contains { other in key(other) != key(url) && isInside(url, of: other) }
        }
        for url in topLevel where isInside(url, of: rootURL) {
            let info = TrashInfo(originalParent: relativePath(of: url.deletingLastPathComponent()), date: .now, originalName: baseName(of: url))
            let isFolder = isDirectory(url)
            let target = uniqueURL(in: trashURL, baseName: baseName(of: url), isFolder: isFolder)
            let ok = attempt(isFolder ? "Impossible de supprimer le dossier « \(baseName(of: url)) »" : "Impossible de supprimer « \(baseName(of: url)) »") {
                try FileManager.default.moveItem(at: url, to: target)
            }
            if ok {
                target.setExtendedAttribute(FileAttributes.trash, data: try? JSONEncoder().encode(info))
                trashed.append(target)
            }
        }
        if offeringUndo && !trashed.isEmpty {
            trashUndo = TrashUndo(trashedURLs: trashed)
        }
        refresh()
        return trashed
    }

    /// Annule la dernière mise à la corbeille : les éléments retournent à
    /// leur emplacement d'origine.
    func undoTrash() {
        guard let undo = trashUndo else { return }
        trashUndo = nil
        restore(undo.trashedURLs.filter(exists))
    }

    /// Remet des éléments de la corbeille à leur emplacement d'origine
    /// (recréé au besoin) et renvoie leurs nouvelles adresses.
    @discardableResult
    func restore(_ urls: [URL]) -> [URL] {
        var restored: [URL] = []
        // Les dossiers parents d'abord : un élément supprimé avant son dossier
        // retourne ensuite dans ce même dossier (et non dans une copie).
        let ordered = urls
            .filter { isInside($0, of: trashURL) }
            .map { ($0, item(at: $0)?.trashInfo?.originalParent ?? "") }
            .sorted { $0.1.split(separator: "/").count < $1.1.split(separator: "/").count }
            .map(\.0)
        for url in ordered {
            let info = item(at: url)?.trashInfo
            var parent = rootURL
            if let relative = info?.originalParent, !relative.isEmpty {
                parent = rootURL.appending(path: relative, directoryHint: .isDirectory)
            }
            try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            // Nom d'origine (et non « Maths 2 » choisi par la corbeille) ;
            // suffixe ajouté seulement s'il est pris à destination.
            let name = info?.originalName.flatMap(sanitized) ?? baseName(of: url)
            let target = uniqueURL(in: parent, baseName: name, isFolder: isDirectory(url))
            let ok = attempt("Impossible de récupérer « \(baseName(of: url)) »") {
                try FileManager.default.moveItem(at: url, to: target)
            }
            if ok {
                target.setExtendedAttribute(FileAttributes.trash, data: nil)
                restored.append(target)
            }
        }
        refresh()
        return restored
    }

    func deletePermanently(_ urls: [URL]) {
        for url in urls where isInside(url, of: trashURL) {
            attempt("Impossible de supprimer définitivement « \(baseName(of: url)) »") {
                try FileManager.default.removeItem(at: url)
            }
        }
        refresh()
    }

    func emptyTrash() {
        deletePermanently(items(in: trashURL).map(\.url))
    }

    // MARK: - Couleurs des dossiers

    func setFolderColor(_ color: FolderColor, for url: URL) {
        url.setExtendedAttribute(FileAttributes.folderColor, data: color == .blue ? nil : Data(color.rawValue.utf8))
        refresh()
    }

    // MARK: - Favoris

    func setFavorite(_ isFavorite: Bool, for url: URL) {
        url.setExtendedAttribute(FileAttributes.favorite, data: isFavorite ? Data([1]) : nil)
        refresh()
    }

    /// Chemins (relatifs à la bibliothèque) des éléments en favori.
    func favoritePaths() -> Set<String> {
        Set(allItems(under: rootURL).filter(\.isFavorite).map { relativePath(of: $0.url).precomposedStringWithCanonicalMapping })
    }

    /// Applique une liste de favoris venue de la synchronisation.
    func applyFavoritePaths(_ paths: Set<String>) {
        var changed = false
        for item in allItems(under: rootURL) {
            let shouldBeFavorite = paths.contains(relativePath(of: item.url).precomposedStringWithCanonicalMapping)
            if shouldBeFavorite != item.isFavorite {
                item.url.setExtendedAttribute(FileAttributes.favorite, data: shouldBeFavorite ? Data([1]) : nil)
                changed = true
            }
        }
        if changed { refresh() }
    }

    // MARK: - Import

    /// Crée une note à partir d'un PDF (une page de note par page du PDF).
    @discardableResult
    func importPDF(_ data: Data, named name: String, in folder: URL) -> URL? {
        guard let file = Self.noteFile(fromPDF: data) else {
            report("Impossible d'importer « \(name) »", "Ce fichier n'est pas un PDF lisible. Il est peut-être endommagé ou protégé par un mot de passe.")
            return nil
        }
        let url = uniqueURL(in: folder, baseName: sanitized(name) ?? "PDF importé", isFolder: false)
        let ok = attempt("Impossible d'importer « \(name) »") {
            try file.write(to: url)
        }
        refresh()
        return ok ? url : nil
    }

    // MARK: - Fichiers venus d'ailleurs (PDF, images)

    /// Importe un PDF ou une image comme note annotable.
    func importFile(_ data: Data, fileExtension: String, named name: String, in folder: URL) -> URL? {
        if fileExtension.lowercased() == "pdf" { return importPDF(data, named: name, in: folder) }
        guard let file = Self.noteFile(fromImage: data) else {
            report("Impossible d'importer « \(name) »", "Ce fichier n'est pas une image lisible.")
            return nil
        }
        let url = uniqueURL(in: folder, baseName: sanitized(name) ?? "Image importée", isFolder: false)
        let ok = attempt("Impossible d'importer « \(name) »") {
            try file.write(to: url)
        }
        refresh()
        return ok ? url : nil
    }

    /// Fichier ouvert depuis une autre app (Fichiers, partage…) : il devient une
    /// note dans la bibliothèque, qu'on ouvre aussitôt.
    func openExternalFile(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            report("Impossible d'ouvrir « \(url.lastPathComponent) »", "Le fichier n'a pas pu être lu. Il est peut-être encore en cours de téléchargement.")
            return
        }
        // Si une note est déjà ouverte, la nouvelle attend dans la bibliothèque.
        if let note = importFile(data, fileExtension: url.pathExtension, named: url.deletingPathExtension().lastPathComponent, in: rootURL),
           openedNote == nil {
            openedNote = OpenedNote(url: note)
        }
    }

    /// Extensions des fichiers qu'on transforme en notes.
    static let importableExtensions: Set<String> = ["pdf", "png", "jpg", "jpeg", "heic", "heif"]

    /// Une note faite des pages d'un PDF.
    static func noteFile(fromPDF data: Data) -> NoteFile? {
        guard let result = PDFImport.pages(for: data, documentIndex: 0) else { return nil }
        var file = NoteFile()
        file.pages = result.pages
        file.documents = [data]
        file.documentText = result.text
        return file
    }

    /// Une note d'une page avec l'image en haut, à la largeur de la page.
    static func noteFile(fromImage data: Data) -> NoteFile? {
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let margin: CGFloat = 40
        let maxWidth = NoteLayout.pageWidth - 2 * margin
        let maxHeight = NoteLayout.a4Height - 2 * margin
        let factor = min(maxWidth / image.size.width, maxHeight / image.size.height, 1)
        let size = CGSize(width: image.size.width * factor, height: image.size.height * factor)
        // Format courant pour l'affichage et l'export (le HEIC devient du JPEG).
        let stored = image.jpegData(compressionQuality: 0.9) ?? data
        var file = NoteFile()
        file.pages = [.paper]
        file.images = [NoteImage(data: stored, frame: CGRect(x: (NoteLayout.pageWidth - size.width) / 2, y: margin, width: size.width, height: size.height))]
        return file
    }

    /// Note correspondant à un fichier importable, selon son extension.
    static func noteFile(importing data: Data, fileExtension: String) -> NoteFile? {
        fileExtension.lowercased() == "pdf" ? noteFile(fromPDF: data) : noteFile(fromImage: data)
    }

    /// Adresse libre pour une nouvelle note dans ce dossier.
    func uniqueNoteURL(in folder: URL, baseName: String) -> URL {
        uniqueURL(in: folder, baseName: sanitized(baseName) ?? "Note importée", isFolder: false)
    }

    /// Notes d'un ensemble d'éléments (les dossiers sont parcourus), dans l'ordre d'affichage.
    func notes(in items: [FileItem]) -> [URL] {
        items.flatMap { item -> [URL] in
            guard item.isFolder else { return [item.url] }
            return allItems(under: item.url)
                .filter { !$0.isFolder }
                .sorted { relativePath(of: $0.url).localizedStandardCompare(relativePath(of: $1.url)) == .orderedAscending }
                .map(\.url)
        }
    }
}
