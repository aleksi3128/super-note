import Foundation
import UIKit
import Testing
@testable import Super_Note

/// Synchronisation bidirectionnelle contre un faux serveur.
@MainActor
struct SyncEngineTests {
    let directory: URL
    let store: LibraryStore
    let engine: SyncEngine
    let remote = FakeRemote()

    init() {
        directory = FileManager.default.temporaryDirectory.appending(path: "SyncTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        store = LibraryStore(
            rootURL: directory.appending(path: "Library", directoryHint: .isDirectory),
            trashURL: directory.appending(path: "Trash", directoryHint: .isDirectory)
        )
        engine = SyncEngine(
            store: store,
            stateURL: directory.appending(path: "state.json"),
            defaults: UserDefaults(suiteName: "SyncTests-\(UUID().uuidString)")!
        )
    }

    // MARK: - Outils

    private func local(_ path: String) -> URL {
        store.rootURL.appending(path: path)
    }

    private func noteData(_ paper: PaperStyle, pages: Int = 1) throws -> Data {
        var file = NoteFile()
        file.paper = paper
        file.pages = Array(repeating: .paper, count: pages)
        let url = directory.appending(path: "tmp-\(UUID().uuidString).supernote")
        try file.write(to: url)
        return try Data(contentsOf: url)
    }

    private func writeLocal(_ path: String, _ data: Data) throws {
        let url = local(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    /// Données d'une note sur le serveur (fichier caché « .Nom.supernote »).
    private func remoteNote(_ path: String) -> FakeRemote.Item? {
        remote.items[SyncEngine.remoteDataPath(forNote: path)]
    }

    /// Une note modifiée « sur un autre appareil ».
    private func putRemoteNote(_ path: String, _ data: Data) {
        remote.putFile(SyncEngine.remoteDataPath(forNote: path), data)
    }

    private func sync() async {
        await engine.sync(using: remote)
    }

    /// État de départ : un dossier et une note, synchronisés.
    private func syncedLibrary() async throws -> Data {
        let data = try noteData(.grid)
        try writeLocal("Cours/Maths.supernote", data)
        await sync()
        return data
    }

    // MARK: - Tests

    @Test func initialSyncUploadsEverything() async throws {
        let data = try await syncedLibrary()
        #expect(remote.items["Cours"]?.isFolder == true)
        #expect(remoteNote("Cours/Maths.supernote")?.data == data)
        #expect(engine.status == .idle)
    }

    @Test func unchangedLibrarySkipsListing() async throws {
        _ = try await syncedLibrary()
        await sync()   // Premier passage après nos envois : liste complète.
        let lists = remote.listCount
        await sync()
        #expect(engine.lastPassWasSkipped)
        #expect(remote.listCount == lists)
    }

    @Test func remoteChangeIsSeenAfterSkip() async throws {
        _ = try await syncedLibrary()
        await sync()
        await sync()
        #expect(engine.lastPassWasSkipped)

        let data = try noteData(.lined)
        putRemoteNote("Cours/Physique.supernote", data)
        await sync()
        #expect(!engine.lastPassWasSkipped)
        #expect((try? Data(contentsOf: local("Cours/Physique.supernote"))) == data)
    }

    @Test func remoteAdditionsAreDownloaded() async throws {
        _ = try await syncedLibrary()
        let data = try noteData(.dots)
        remote.putFolder("Projets")
        putRemoteNote("Projets/Idées.supernote", data)
        await sync()
        #expect((try? Data(contentsOf: local("Projets/Idées.supernote"))) == data)
    }

    @Test func localEditIsUploaded() async throws {
        _ = try await syncedLibrary()
        let edited = try noteData(.seyes, pages: 3)
        try writeLocal("Cours/Maths.supernote", edited)
        await sync()
        #expect(remoteNote("Cours/Maths.supernote")?.data == edited)
    }

    @Test func remoteEditIsDownloaded() async throws {
        _ = try await syncedLibrary()
        let edited = try noteData(.blank, pages: 2)
        putRemoteNote("Cours/Maths.supernote", edited)
        await sync()
        #expect((try? Data(contentsOf: local("Cours/Maths.supernote"))) == edited)
    }

    @Test func conflictKeepsBothVersions() async throws {
        _ = try await syncedLibrary()
        let mine = try noteData(.lined, pages: 2)
        let theirs = try noteData(.dots, pages: 4)
        try writeLocal("Cours/Maths.supernote", mine)
        putRemoteNote("Cours/Maths.supernote", theirs)
        await sync()

        #expect((try? Data(contentsOf: local("Cours/Maths.supernote"))) == theirs)
        #expect((try? Data(contentsOf: local("Cours/Maths (conflit).supernote"))) == mine)
        #expect(remoteNote("Cours/Maths (conflit).supernote")?.data == mine)
    }

    @Test func localDeletionDeletesRemote() async throws {
        _ = try await syncedLibrary()
        try FileManager.default.removeItem(at: local("Cours"))
        await sync()
        #expect(remote.items["Cours"] == nil)
        #expect(remoteNote("Cours/Maths.supernote") == nil)
    }

    @Test func remoteDeletionGoesToTrash() async throws {
        _ = try await syncedLibrary()
        remote.remove("Cours")
        await sync()
        #expect(!FileManager.default.fileExists(atPath: local("Cours").path(percentEncoded: false)))
        #expect(store.trashedItems().map(\.name) == ["Cours"])
    }

    @Test func openNoteWaitsUntilClosed() async throws {
        let original = try await syncedLibrary()
        let edited = try noteData(.lined, pages: 5)
        try writeLocal("Cours/Maths.supernote", edited)

        store.editingURLs = [local("Cours/Maths.supernote")]
        await sync()
        #expect(remoteNote("Cours/Maths.supernote")?.data == original)

        store.editingURLs = []
        await sync()
        #expect(remoteNote("Cours/Maths.supernote")?.data == edited)
    }

    @Test func favoritesAreMergedBothWays() async throws {
        _ = try await syncedLibrary()
        store.setFavorite(true, for: local("Cours"))
        await sync()
        #expect(remote.favorites == ["Cours"])

        // Ailleurs : on ajoute « Projets » ; ici : on retire « Cours ».
        remote.putFolder("Projets")
        remote.putFile(SyncEngine.favoritesPath, try JSONEncoder().encode(FavoritesFile(paths: ["Cours", "Projets"])))
        store.setFavorite(false, for: local("Cours"))
        await sync()

        #expect(store.favoritePaths() == ["Projets"])
        #expect(remote.favorites == ["Projets"])
    }

    // MARK: - PDF et images déposés sur Nextcloud

    private func pdfData(pages: Int = 2) -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { context in
            for index in 0..<pages {
                context.beginPage()
                ("Page \(index + 1)" as NSString).draw(at: CGPoint(x: 72, y: 72), withAttributes: [.font: UIFont.systemFont(ofSize: 24)])
            }
        }
    }

    private func pngData() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300)).pngData { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        }
    }

    @Test func remotePDFBecomesAnAnnotatableNote() async throws {
        _ = try await syncedLibrary()
        remote.putFile("Cours/Chapitre 1.pdf", pdfData(pages: 3))
        await sync()

        let url = local("Cours/Chapitre 1.supernote")
        let file = try NoteFile.load(from: url)
        #expect(file.pages.count == 3)
        #expect(file.pages.allSatisfy { !$0.isPaper })
        #expect(file.documentText.contains("Page 2"))
        // La note part sur le serveur ; le PDF d'origine reste.
        #expect(remoteNote("Cours/Chapitre 1.supernote") != nil)
        #expect(remote.items["Cours/Chapitre 1.pdf"] != nil)
    }

    @Test func remotePDFIsImportedOnlyOnce() async throws {
        _ = try await syncedLibrary()
        remote.putFile("Doc.pdf", pdfData())
        await sync()
        await sync()
        remote.putFolder("Autre")  // force un passage complet
        await sync()
        let notes = try FileManager.default.contentsOfDirectory(atPath: store.rootURL.path(percentEncoded: false))
            .filter { $0.hasPrefix("Doc") }
        #expect(notes == ["Doc.supernote"])
    }

    @Test func pdfAlreadyImportedElsewhereIsNotDuplicated() async throws {
        // Un autre appareil a déjà fait la note à partir du PDF.
        remote.putFile("Doc.pdf", pdfData())
        putRemoteNote("Doc.supernote", try noteData(.grid))
        await sync()
        let names = try FileManager.default.contentsOfDirectory(atPath: store.rootURL.path(percentEncoded: false)).sorted()
        #expect(names == ["Doc.supernote"])
    }

    @Test func remoteImageBecomesANote() async throws {
        remote.putFile("Photo du tableau.png", pngData())
        await sync()
        let file = try NoteFile.load(from: local("Photo du tableau.supernote"))
        #expect(file.images.count == 1)
        #expect(file.pages.count == 1)
    }

    @Test func updatedPDFReplacesAnUntouchedNote() async throws {
        remote.putFile("Doc.pdf", pdfData(pages: 1))
        await sync()
        remote.putFile("Doc.pdf", pdfData(pages: 4))
        await sync()
        #expect(try NoteFile.load(from: local("Doc.supernote")).pages.count == 4)
    }

    // MARK: - PDF annotés sur Nextcloud

    private func isPDF(_ data: Data?) -> Bool {
        data.map { $0.prefix(4) == Data("%PDF".utf8) } ?? false
    }

    private func localNames(_ folder: String = "") -> [String] {
        let url = folder.isEmpty ? store.rootURL : local(folder)
        return ((try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? []).sorted()
    }

    @Test func eachNoteIsSentAsAnAnnotatedPDF() async throws {
        _ = try await syncedLibrary()
        #expect(isPDF(remote.items["Cours/Maths.pdf"]?.data))
        // Les données modifiables sont cachées ; aucun .supernote visible.
        #expect(remote.items["Cours/.Maths.supernote"] != nil)
        #expect(remote.items["Cours/Maths.supernote"] == nil)
        // Notre propre PDF n'est jamais réimporté.
        await sync()
        await sync()
        #expect(localNames("Cours") == ["Maths.supernote"])
    }

    @Test func importedPDFStaysOriginalUntilAnnotated() async throws {
        let original = pdfData(pages: 2)
        remote.putFile("Doc.pdf", original)
        await sync()
        await sync()
        #expect(remote.items["Doc.pdf"]?.data == original)
        #expect(localNames() == ["Doc.supernote"])

        // On annote : le PDF sur le serveur devient la version annotée.
        var file = try NoteFile.load(from: local("Doc.supernote"))
        file.paper = .lined
        try file.write(to: local("Doc.supernote"))
        await sync()
        let annotated = remote.items["Doc.pdf"]?.data
        #expect(isPDF(annotated))
        #expect(annotated != original)
        await sync()
        #expect(localNames() == ["Doc.supernote"])
    }

    @Test func deletingThePDFElsewhereDeletesTheNote() async throws {
        _ = try await syncedLibrary()
        remote.remove("Cours/Maths.pdf")
        await sync()
        #expect(localNames("Cours").isEmpty)
        #expect(remote.items["Cours/.Maths.supernote"] == nil)
    }

    @Test func oldVisibleNotesAreConverted() async throws {
        let data = try noteData(.dots)
        remote.putFile("Ancienne.supernote", data)  // envoyée par l'ancienne version
        await sync()
        #expect((try? Data(contentsOf: local("Ancienne.supernote"))) == data)
        #expect(remote.items["Ancienne.supernote"] == nil)
        #expect(remote.items[".Ancienne.supernote"]?.data == data)
        #expect(isPDF(remote.items["Ancienne.pdf"]?.data))
    }

    @Test func editFromAnotherDeviceIsNotTakenForANewPDF() async throws {
        _ = try await syncedLibrary()
        let edited = try noteData(.seyes, pages: 2)
        putRemoteNote("Cours/Maths.supernote", edited)
        remote.putFile("Cours/Maths.pdf", pdfData(pages: 2))  // son PDF annoté
        await sync()
        #expect((try? Data(contentsOf: local("Cours/Maths.supernote"))) == edited)
        #expect(localNames("Cours") == ["Maths.supernote"])
    }

    @Test func pdfReplacedElsewhereArrivesAsNewVersion() async throws {
        _ = try await syncedLibrary()
        remote.putFile("Cours/Maths.pdf", pdfData(pages: 5))  // remplacé depuis le Mac
        await sync()
        #expect(localNames("Cours") == ["Maths (nouvelle version).supernote", "Maths.supernote"])
        #expect(try NoteFile.load(from: local("Cours/Maths (nouvelle version).supernote")).pages.count == 5)
    }
}
