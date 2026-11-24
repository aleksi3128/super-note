import Foundation
import PencilKit
import Testing
@testable import Super_Note

struct NoteFileTests {
    /// Format de la version 1 : une seule feuille, sans liste de pages.
    private struct VersionOne: Codable {
        var version = 1
        var paper = PaperStyle.grid
        var drawing: Data
    }

    private func stroke(at y: CGFloat) -> PKStroke {
        let points = (0..<5).map { i in
            PKStrokePoint(location: CGPoint(x: 100 + CGFloat(i) * 20, y: y), timeOffset: Double(i) * 0.01,
                          size: CGSize(width: 4, height: 4), opacity: 1, force: 0.4, azimuth: 1, altitude: 0.6)
        }
        return PKStroke(ink: PKInk(.monoline, color: .black), path: PKStrokePath(controlPoints: points, creationDate: .now))
    }

    @Test func versionOneNotesGetEnoughPages() throws {
        let drawing = PKDrawing(strokes: [stroke(at: 3000)])
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(VersionOne(drawing: drawing.dataRepresentation()))
        let file = try PropertyListDecoder().decode(NoteFile.self, from: data)
        #expect(file.pages.count == 3)
        #expect(file.pages.allSatisfy { $0.isPaper })
    }

    @Test func roundTripKeepsEverything() throws {
        var file = NoteFile()
        file.paper = .seyes
        file.pages = [.paper, NotePage(pdfDocument: 0, pdfPage: 2, height: 600)]
        file.documents = [Data([1, 2, 3])]
        file.images = [NoteImage(data: Data([9]), frame: CGRect(x: 10, y: 20, width: 30, height: 40))]
        file.handwrittenText = "Théorème de Pythagore"
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).supernote")
        try file.write(to: url)
        let loaded = try NoteFile.load(from: url)
        #expect(loaded.paper == .seyes)
        #expect(loaded.pages == file.pages)
        #expect(loaded.images == file.images)
        #expect(loaded.documents == file.documents)
        #expect(loaded.searchableText.contains("Pythagore"))
    }

    @Test func pruningRemapsDocumentIndexes() {
        var file = NoteFile()
        file.documents = [Data([0]), Data([1]), Data([2])]
        file.pages = [NotePage(pdfDocument: 2, pdfPage: 0, height: 500), .paper]
        file.pruneDocuments()
        #expect(file.documents == [Data([2])])
        #expect(file.pages[0].pdfDocument == 0)
    }

    @Test func layoutStacksPagesWithGaps() {
        let layout = NoteLayout(pages: [.paper, NotePage(pdfDocument: 0, pdfPage: 0, height: 500), .paper])
        #expect(layout.frames[1].minY == NoteLayout.a4Height + NoteLayout.gap)
        #expect(layout.pageIndex(at: layout.frames[2].midY) == 2)
        #expect(layout.totalHeight == NoteLayout.a4Height * 2 + 500 + NoteLayout.gap * 2)
    }

    @Test @MainActor func monolineStrokesKeepTheirLiveThickness() {
        // Pression variable : tailles 3, 4, 5, 4, 6 → tout le trait passe à la médiane (4).
        let sizes: [CGFloat] = [3, 4, 5, 4, 6]
        let points = sizes.enumerated().map { i, size in
            PKStrokePoint(location: CGPoint(x: 100 + CGFloat(i) * 20, y: 100), timeOffset: Double(i) * 0.01,
                          size: CGSize(width: size, height: size), opacity: 1, force: 0.4, azimuth: 1, altitude: 0.6)
        }
        let uneven = PKStroke(ink: PKInk(.monoline, color: .black), path: PKStrokePath(controlPoints: points, creationDate: .now))
        let even = NoteEditorModel.evened(uneven)
        #expect(even?.path.allSatisfy { $0.size == CGSize(width: 4, height: 4) } == true)
        #expect(even?.path.count == sizes.count)
        // Déjà uniforme : on ne touche à rien (pas de redessin).
        #expect(NoteEditorModel.evened(stroke(at: 100)) == nil)
    }

    @Test @MainActor func monolineThicknessMapping() {
        // Mesuré : épaisseur rendue = 2 × (taille du point − 2).
        #expect(MonolineMetrics.pointSize(forThickness: 2) == 3)
        #expect(MonolineMetrics.pointSize(forThickness: 12) == 8)
        // 0,3 mm : le trait le plus fin que PencilKit accepte ; puis de plus en plus épais.
        #expect(MonolineMetrics.toolWidth(forThickness: 0.3.points) == 0.5)
        #expect(MonolineMetrics.toolWidth(forThickness: 0.5.points) < MonolineMetrics.toolWidth(forThickness: 1.0.points))
    }

    @Test func searchSnippetIgnoresAccentsAndCase() {
        let snippet = SearchIndex.snippet(of: "theoreme", in: "Rappel : le Théorème de Thalès s'applique ici")
        #expect(snippet?.contains("Théorème") == true)
        #expect(SearchIndex.snippet(of: "absent", in: "rien") == nil)
    }
}
