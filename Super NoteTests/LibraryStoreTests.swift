import Foundation
import Testing
@testable import Super_Note

@MainActor
struct LibraryStoreTests {
    private func makeStore() -> LibraryStore {
        let root = FileManager.default.temporaryDirectory.appending(path: "library-\(UUID().uuidString)")
        return LibraryStore(rootURL: root.appending(path: "Notes"), trashURL: root.appending(path: "Trash"))
    }

    @Test func defaultTitlesAreRecognized() {
        // Ancien format.
        #expect(LibraryStore.isDefaultNoteTitle("Note sans titre"))
        #expect(LibraryStore.isDefaultNoteTitle("Note sans titre 3"))
        #expect(LibraryStore.isDefaultNoteTitle("Note sans titre (2)"))
        // Nouveau format daté.
        #expect(LibraryStore.isDefaultNoteTitle("Note du 16 nov. 2026 à 14h32"))
        #expect(LibraryStore.isDefaultNoteTitle("Note du 1 févr. 2026 à 9h05 2"))
        #expect(LibraryStore.isDefaultNoteTitle("Note du 3 mai 2026 à 23h59"))
        #expect(LibraryStore.isDefaultNoteTitle(LibraryStore.defaultNoteTitle()))
        // Titres choisis par l'utilisateur.
        #expect(!LibraryStore.isDefaultNoteTitle("Physique"))
        #expect(!LibraryStore.isDefaultNoteTitle("Note sans titre (conflit)"))
        #expect(!LibraryStore.isDefaultNoteTitle("Note du 16 nov. 2026 à 14h32 – révisions"))
        #expect(!LibraryStore.isDefaultNoteTitle("Note sur Kant"))
    }

    @Test func defaultTitleHasNoForbiddenCharacters() {
        var components = DateComponents()
        components.year = 2026; components.month = 11; components.day = 16; components.hour = 14; components.minute = 32
        let date = Calendar.current.date(from: components)!
        let title = LibraryStore.defaultNoteTitle(for: date)
        #expect(title == "Note du 16 nov. 2026 à 14h32")
        #expect(!title.contains(":") && !title.contains("/"))
    }

    @Test func newNotesGetADatedTitle() throws {
        let store = makeStore()
        let first = try #require(store.createNote(in: store.rootURL))
        let second = try #require(store.createNote(in: store.rootURL))
        let firstName = first.deletingPathExtension().lastPathComponent
        let secondName = second.deletingPathExtension().lastPathComponent
        #expect(firstName.hasPrefix("Note du "))
        #expect(first != second)
        #expect(LibraryStore.isDefaultNoteTitle(firstName))
        #expect(LibraryStore.isDefaultNoteTitle(secondName))
    }

    @Test func undoPutsTrashedItemsBack() throws {
        let store = makeStore()
        let folder = try #require(store.createFolder(in: store.rootURL, named: "Cours"))
        let note = try #require(store.createNote(in: folder, named: "Physique"))
        let other = try #require(store.createNote(in: store.rootURL, named: "Maths"))
        store.setFavorite(true, for: folder)

        let trashed = store.moveToTrash([note, other, folder], offeringUndo: true)
        #expect(trashed.count == 2) // la note part avec son dossier
        #expect(store.trashUndo?.message.hasSuffix("déplacés dans Récemment supprimés") == true)
        #expect(!store.exists(folder) && !store.exists(other))

        store.undoTrash()
        #expect(store.trashUndo == nil)
        #expect(store.exists(folder))
        #expect(store.exists(note))
        #expect(store.exists(other))
        #expect(store.item(at: folder)?.isFavorite == true)
        #expect(store.item(at: note)?.trashInfo == nil)
        #expect(store.trashedItems().isEmpty)
    }

    @Test func restoringAFolderThenItsNoteKeepsThemTogether() throws {
        let store = makeStore()
        let folder = try #require(store.createFolder(in: store.rootURL, named: "Cours"))
        let note = try #require(store.createNote(in: folder, named: "Physique"))
        let trashedNote = store.moveToTrash([note])
        let trashedFolder = store.moveToTrash([folder])
        // Ordre défavorable : la note d'abord.
        store.restore(trashedNote + trashedFolder)
        #expect(store.exists(note))
        #expect(!store.exists(store.rootURL.appending(path: "Cours 2")))
    }

    @Test func undoRestoresOriginalNameDespiteTrashCollision() throws {
        let store = makeStore()
        // Une « Maths » est déjà dans la corbeille.
        let first = try #require(store.createNote(in: store.rootURL, named: "Maths"))
        store.moveToTrash([first])
        let note = try #require(store.createNote(in: store.rootURL, named: "Maths"))
        let trashed = store.moveToTrash([note], offeringUndo: true)
        #expect(trashed.first?.deletingPathExtension().lastPathComponent == "Maths 2")
        #expect(store.item(at: try #require(trashed.first))?.trashInfo?.originalName == "Maths")

        store.undoTrash()
        #expect(store.exists(note))
        #expect(!store.exists(store.rootURL.appending(path: "Maths 2.supernote")))

        // Le nom d'origine est pris à destination : suffixe, comme avant.
        let other = try #require(store.createNote(in: store.rootURL, named: "Physique"))
        let trashedOther = store.moveToTrash([other])
        _ = try #require(store.createNote(in: store.rootURL, named: "Physique"))
        let restored = store.restore(trashedOther)
        #expect(restored.first?.deletingPathExtension().lastPathComponent == "Physique 2")
    }

    @Test func trashInfoWithoutOriginalNameStillDecodes() throws {
        let legacy = Data(#"{"originalParent":"Cours","date":0}"#.utf8)
        let info = try JSONDecoder().decode(TrashInfo.self, from: legacy)
        #expect(info.originalParent == "Cours")
        #expect(info.originalName == nil)
    }

    @Test func singleDeletionMessage() throws {
        let store = makeStore()
        let note = try #require(store.createNote(in: store.rootURL, named: "Physique"))
        store.moveToTrash([note], offeringUndo: true)
        #expect(store.trashUndo?.message == "Déplacé dans Récemment supprimés")
        // Suppression faite par la synchronisation : pas de message.
        store.trashUndo = nil
        let other = try #require(store.createNote(in: store.rootURL, named: "Maths"))
        store.moveToTrash([other])
        #expect(store.trashUndo == nil)
    }

    @Test func errorsHaveHumanTitles() {
        let store = makeStore()
        store.rename(store.rootURL.appending(path: "absent.supernote"), to: "")
        #expect(store.error?.title == "Impossible de renommer")
        store.error = nil
        store.errorMessage = "La note n'a pas pu être enregistrée.\nDétail"
        #expect(store.error?.title == "La note n'a pas pu être enregistrée")
        #expect(store.error?.message == "Détail")
        #expect(LibraryError.describe(URLError(.notConnectedToInternet)) == "Pas de connexion Internet.")
        #expect(LibraryError.describe(CocoaError(.fileWriteOutOfSpace)).contains("espace"))
    }
}
