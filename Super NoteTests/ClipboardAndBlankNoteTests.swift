import Foundation
import PencilKit
import Testing
@testable import Super_Note

struct InkClipboardTests {
    private func stroke(at y: CGFloat, color: UIColor = .black) -> PKStroke {
        let points = (0..<6).map { i in
            PKStrokePoint(location: CGPoint(x: 100 + CGFloat(i) * 15, y: y), timeOffset: Double(i) * 0.01,
                          size: CGSize(width: 3, height: 3), opacity: 1, force: 0.5, azimuth: 1, altitude: 0.7)
        }
        return PKStroke(ink: PKInk(.monoline, color: color), path: PKStrokePath(controlPoints: points, creationDate: .now))
    }

    @Test func roundTripKeepsStrokesImagesAndBounds() throws {
        var moved = stroke(at: 200, color: .red)
        moved.transform = CGAffineTransform(translationX: 12, y: -4)
        let strokes = [stroke(at: 100), moved]
        let image = NoteImage(data: Data([0x89, 0x50, 0x4E, 0x47, 1, 2]), frame: CGRect(x: 5, y: 6, width: 70, height: 80))
        let bounds = CGRect(x: 5, y: 6, width: 300, height: 220)

        let data = try InkClipboard(strokes: strokes, images: [image], bounds: bounds).encoded()
        let decoded = try #require(InkClipboard.decoded(from: data))

        #expect(decoded.bounds == bounds)
        #expect(decoded.images == [image])
        #expect(!decoded.isEmpty)
        let pasted = decoded.strokes
        #expect(pasted.count == 2)
        #expect(pasted.map(\.path.count) == strokes.map(\.path.count))
        #expect(pasted[1].transform == moved.transform)
        #expect(RGBAColor(pasted[1].ink.color).isClose(to: RGBAColor(.red)))
        let a = pasted[0].renderBounds, b = strokes[0].renderBounds
        #expect(abs(a.midX - b.midX) < 1 && abs(a.midY - b.midY) < 1 && abs(a.width - b.width) < 1)
    }

    @Test func imagesOnlyClipboardHasNoStrokes() throws {
        let image = NoteImage(data: Data([0xFF, 0xD8]), frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        let data = try InkClipboard(strokes: [], images: [image], bounds: image.frame).encoded()
        let decoded = try #require(InkClipboard.decoded(from: data))
        #expect(decoded.strokes.isEmpty)
        #expect(decoded.images.count == 1)
        #expect(!decoded.isEmpty)
    }

    @Test func emptyAndInvalidData() {
        #expect(InkClipboard(strokes: [], images: [], bounds: .zero).isEmpty)
        #expect(InkClipboard.decoded(from: Data("3".utf8)) == nil)
        #expect(InkClipboard.decoded(from: Data()) == nil)
    }

    @Test func imageTypeFromSignature() {
        #expect(InkClipboard.imageTypeIdentifier(for: Data([0x89, 0x50, 0x4E, 0x47, 0x0D])) == "public.png")
        #expect(InkClipboard.imageTypeIdentifier(for: Data([0xFF, 0xD8, 0xFF])) == "public.jpeg")
    }
}

struct BlankNoteTests {
    private func stroke() -> PKStroke {
        let points = (0..<3).map { i in
            PKStrokePoint(location: CGPoint(x: 10 + CGFloat(i) * 10, y: 10), timeOffset: Double(i) * 0.01,
                          size: CGSize(width: 3, height: 3), opacity: 1, force: 0.5, azimuth: 1, altitude: 0.7)
        }
        return PKStroke(ink: PKInk(.monoline, color: .black), path: PKStrokePath(controlPoints: points, creationDate: .now))
    }

    @Test func newNoteIsBlank() {
        #expect(NoteFile().isBlank)
        var file = NoteFile()
        file.drawing = PKDrawing().dataRepresentation()
        file.paper = .seyes
        #expect(file.isBlank)
    }

    @Test func anyContentMakesItNotBlank() {
        var ink = NoteFile()
        ink.drawing = PKDrawing(strokes: [stroke()]).dataRepresentation()
        #expect(!ink.isBlank)

        var image = NoteFile()
        image.images = [NoteImage(data: Data([1]), frame: .zero)]
        #expect(!image.isBlank)

        var pdf = NoteFile()
        pdf.documents = [Data([1])]
        pdf.pages = [NotePage(pdfDocument: 0, pdfPage: 0, height: 800)]
        #expect(!pdf.isBlank)

        var twoPages = NoteFile()
        twoPages.pages = [.paper, .paper]
        #expect(!twoPages.isBlank)

        var corrupt = NoteFile()
        corrupt.drawing = Data([1, 2, 3])
        #expect(!corrupt.isBlank)
    }

    @Test func defaultTitles() {
        #expect(NoteFile.isDefaultTitle("Note sans titre"))
        #expect(NoteFile.isDefaultTitle("Note sans titre 2"))
        #expect(NoteFile.isDefaultTitle("Note sans titre 14"))
        #expect(NoteFile.isDefaultTitle(LibraryStore.defaultNoteTitle()))
        #expect(!NoteFile.isDefaultTitle("Note sans titre bis"))
        #expect(!NoteFile.isDefaultTitle("Cours de maths"))
        #expect(!NoteFile.isDefaultTitle("note sans titre"))
    }

    @Test func suggestedTitleUsesFirstWords() {
        #expect(NoteFile.suggestedTitle(fromRecognizedText: "Théorème de Pythagore\nDans un triangle rectangle") == "Théorème de Pythagore")
        let long = "Les équations différentielles linéaires du premier ordre à coefficients constants"
        let title = NoteFile.suggestedTitle(fromRecognizedText: long)
        #expect(title == "Les équations différentielles linéaires")
        #expect((title?.count ?? 0) <= 40)
        // Pas de « / » ni de « : » dans un nom de fichier, pas de point au début.
        #expect(NoteFile.suggestedTitle(fromRecognizedText: ".Cours 12/03 : optique") == "Cours 12-03 optique")
        // Une ligne sans lettres est ignorée.
        #expect(NoteFile.suggestedTitle(fromRecognizedText: "1.\n— \nCourses") == "Courses")
        #expect(NoteFile.suggestedTitle(fromRecognizedText: "") == nil)
        #expect(NoteFile.suggestedTitle(fromRecognizedText: "42 — 7") == nil)
        let word = String(repeating: "a", count: 60)
        #expect(NoteFile.suggestedTitle(fromRecognizedText: word)?.count == 40)
    }

    @Test func availableNameAvoidsCollisions() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(NoteFile.availableName("Courses", in: folder) == "Courses")
        try NoteFile().write(to: folder.appending(path: "Courses.supernote"))
        #expect(NoteFile.availableName("Courses", in: folder) == "Courses 2")
        try NoteFile().write(to: folder.appending(path: "Courses 2.supernote"))
        #expect(NoteFile.availableName("Courses", in: folder) == "Courses 3")
    }

    /// Note vide ouverte dans deux fenêtres : l'une écrit, l'autre se ferme.
    /// La note n'est jetée que si le disque est resté vide et inchangé.
    @Test func blankNoteModifiedElsewhereIsKept() throws {
        let opened = Date(timeIntervalSince1970: 1_000)
        let later = opened.addingTimeInterval(5)
        var ink = NoteFile()
        ink.drawing = PKDrawing(strokes: [stroke()]).dataRepresentation()

        #expect(NoteEditorModel.canDiscardBlankNote(file: NoteFile(), modificationDate: opened, knownModificationDate: opened))
        // Vide sur le disque, mais réécrit depuis l'ouverture.
        #expect(!NoteEditorModel.canDiscardBlankNote(file: NoteFile(), modificationDate: later, knownModificationDate: opened))
        // De l'encre sur le disque.
        #expect(!NoteEditorModel.canDiscardBlankNote(file: ink, modificationDate: opened, knownModificationDate: opened))
        // Fichier illisible ou date inconnue.
        #expect(!NoteEditorModel.canDiscardBlankNote(file: nil, modificationDate: opened, knownModificationDate: opened))
        #expect(!NoteEditorModel.canDiscardBlankNote(file: NoteFile(), modificationDate: nil, knownModificationDate: opened))
    }

    @Test func blankNoteRewrittenOnDiskIsKept() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "Note sans titre.supernote")
        try NoteFile().write(to: url)
        let opened = Date(timeIntervalSince1970: 1_000)
        try FileManager.default.setAttributes([.modificationDate: opened], ofItemAtPath: url.path(percentEncoded: false))
        let known = NoteEditorModel.modificationDate(of: url)
        #expect(known == opened)
        #expect(NoteEditorModel.canDiscardBlankNote(at: url, knownModificationDate: known))

        // Une autre fenêtre réécrit le fichier (toujours vide).
        try NoteFile().write(to: url)
        try FileManager.default.setAttributes([.modificationDate: opened.addingTimeInterval(5)], ofItemAtPath: url.path(percentEncoded: false))
        #expect(!NoteEditorModel.canDiscardBlankNote(at: url, knownModificationDate: known))
    }
}
