import Foundation
import PencilKit
import Testing
@testable import Super_Note

struct ShapeRecognizerTests {
    /// Trait « à main levée » passant par ces points, avec un léger tremblement.
    private func stroke(_ points: [CGPoint], jitter: CGFloat = 1.2) -> PKStroke {
        var dense: [CGPoint] = []
        for (a, b) in zip(points, points.dropFirst()) {
            let steps = max(1, Int(hypot(b.x - a.x, b.y - a.y) / 4))
            for i in 0..<steps {
                let t = CGFloat(i) / CGFloat(steps)
                let wobble = sin(CGFloat(dense.count) * 0.9) * jitter
                dense.append(CGPoint(x: a.x + (b.x - a.x) * t + wobble, y: a.y + (b.y - a.y) * t - wobble))
            }
        }
        if let last = points.last { dense.append(last) }
        let controlPoints = dense.enumerated().map { i, p in
            PKStrokePoint(location: p, timeOffset: Double(i) * 0.01, size: CGSize(width: 3, height: 3),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: controlPoints, creationDate: .now))
    }

    private func circle(center: CGPoint, radius: CGFloat, rx: CGFloat? = nil) -> [CGPoint] {
        (0...60).map { i in
            let t = CGFloat(i) / 60 * 2 * .pi
            return CGPoint(x: center.x + (rx ?? radius) * cos(t), y: center.y + radius * sin(t))
        }
    }

    /// Carré de côté `side` aux coins arrondis (rayon `radius`), tracé d'un trait.
    private func roundedSquare(origin: CGPoint, side: CGFloat, radius: CGFloat) -> [CGPoint] {
        let corners = [
            (CGPoint(x: origin.x + side - radius, y: origin.y + radius), -CGFloat.pi / 2),
            (CGPoint(x: origin.x + side - radius, y: origin.y + side - radius), 0),
            (CGPoint(x: origin.x + radius, y: origin.y + side - radius), CGFloat.pi / 2),
            (CGPoint(x: origin.x + radius, y: origin.y + radius), CGFloat.pi),
        ]
        var points = [CGPoint(x: origin.x + radius, y: origin.y)]
        for (center, start) in corners {
            for i in 0...8 {
                let t = start + CGFloat(i) / 8 * .pi / 2
                points.append(CGPoint(x: center.x + radius * cos(t), y: center.y + radius * sin(t)))
            }
        }
        points.append(CGPoint(x: origin.x + radius + 2, y: origin.y))
        return points
    }

    private func points(of stroke: PKStroke) -> [CGPoint] {
        stroke.path.map(\.location)
    }

    @Test func straightLineSnaps() {
        let result = ShapeRecognizer.recognize(stroke([CGPoint(x: 100, y: 100), CGPoint(x: 400, y: 104)]))
        #expect(result?.shape == .line)
        // Presque horizontale → parfaitement horizontale.
        let ys = result?.stroke.path.map(\.location.y) ?? []
        #expect((ys.max() ?? 0) - (ys.min() ?? 0) < 0.5)
    }

    @Test func circleAndEllipse() {
        #expect(ShapeRecognizer.recognize(stroke(circle(center: CGPoint(x: 300, y: 300), radius: 80)))?.shape == .circle)
        #expect(ShapeRecognizer.recognize(stroke(circle(center: CGPoint(x: 300, y: 300), radius: 60, rx: 140)))?.shape == .ellipse)
    }

    /// Un carré tracé vite (coins arrondis) reste un carré, aux angles vifs.
    @Test func roundedSquareStaysASquareWithSharpCorners() throws {
        let result = try #require(ShapeRecognizer.recognize(stroke(roundedSquare(origin: CGPoint(x: 100, y: 100), side: 200, radius: 22))))
        #expect(result.shape == .square)
        let snapped = points(of: result.stroke)
        for corner in [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100), CGPoint(x: 300, y: 300), CGPoint(x: 100, y: 300)] {
            let nearest = snapped.map { hypot($0.x - corner.x, $0.y - corner.y) }.min() ?? .infinity
            #expect(nearest < 4)
        }
    }

    @Test func rectangleAndTriangles() {
        let rect = [CGPoint(x: 100, y: 100), CGPoint(x: 400, y: 102), CGPoint(x: 398, y: 300), CGPoint(x: 101, y: 298), CGPoint(x: 100, y: 104)]
        #expect(ShapeRecognizer.recognize(stroke(rect))?.shape == .rectangle)
        let triangle = [CGPoint(x: 60, y: 320), CGPoint(x: 360, y: 320), CGPoint(x: 265, y: 225), CGPoint(x: 62, y: 318)]
        #expect(ShapeRecognizer.recognize(stroke(triangle))?.shape == .triangle)
        let right = [CGPoint(x: 80, y: 80), CGPoint(x: 82, y: 320), CGPoint(x: 330, y: 318), CGPoint(x: 83, y: 82)]
        #expect(ShapeRecognizer.recognize(stroke(right))?.shape == .rightTriangle)
    }

    @Test func regularPolygonsAndStar() {
        func regular(_ n: Int, step: Int = 1) -> [CGPoint] {
            (0...n).map { i in
                let a = -CGFloat.pi / 2 + CGFloat((i * step) % n) * 2 * .pi / CGFloat(n)
                return CGPoint(x: 300 + 130 * cos(a), y: 300 + 130 * sin(a))
            }
        }
        #expect(ShapeRecognizer.recognize(stroke(regular(5)))?.shape == .pentagon)
        #expect(ShapeRecognizer.recognize(stroke(regular(6)))?.shape == .hexagon)
        #expect(ShapeRecognizer.recognize(stroke(regular(5, step: 2)))?.shape == .star)
    }

    /// Les courbes restent des courbes : ni ligne brisée, ni angles.
    @Test func arcsAndParabolas() {
        let arc = (0...40).map { i -> CGPoint in
            let t = CGFloat.pi + CGFloat(i) / 40 * .pi
            return CGPoint(x: 300 + 140 * cos(t), y: 300 + 140 * sin(t))
        }
        #expect(ShapeRecognizer.recognize(stroke(arc))?.shape == .arc)
        let parabola = (0...40).map { i -> CGPoint in
            let x = 60 + CGFloat(i) * 7
            return CGPoint(x: x, y: 60 + pow((x - 200) / 140, 2) * 260)
        }
        #expect(ShapeRecognizer.recognize(stroke(parabola))?.shape == .parabola)
        let wave = (0...80).map { i -> CGPoint in
            let x = 40 + CGFloat(i) * 4
            return CGPoint(x: x, y: 200 + 70 * sin((x - 40) / 320 * 4 * .pi))
        }
        #expect(ShapeRecognizer.recognize(stroke(wave))?.shape == .sinusoid)
    }

    @Test func arrowInOneStroke() {
        let arrow = [CGPoint(x: 60, y: 200), CGPoint(x: 340, y: 200), CGPoint(x: 305, y: 180), CGPoint(x: 340, y: 200), CGPoint(x: 305, y: 220)]
        #expect(ShapeRecognizer.recognize(stroke(arrow, jitter: 0.6))?.shape == .arrow)
    }

    /// Un « > » tracé à part au bout d'une ligne devient une pointe de flèche.
    @Test func arrowheadSnapsToTheEndOfANearbyLine() throws {
        let shaft = stroke([CGPoint(x: 60, y: 200), CGPoint(x: 340, y: 200)], jitter: 0)
        let chevron = stroke([CGPoint(x: 305, y: 172), CGPoint(x: 343, y: 201), CGPoint(x: 306, y: 229)], jitter: 0.5)
        let result = try #require(ShapeRecognizer.recognize(chevron, nearby: [shaft]))
        #expect(result.shape == .arrowhead)
        // La pointe est exactement au bout de la ligne.
        let tip = points(of: result.stroke).max { $0.x < $1.x }
        #expect(abs((tip?.x ?? 0) - 340) < 0.5 && abs((tip?.y ?? 0) - 200) < 0.5)
    }

    @Test func handwritingIsLeftAlone() {
        // Un gribouillis (zigzag serré) ne doit pas devenir une forme.
        let scribble = (0..<30).map { i in CGPoint(x: 100 + CGFloat(i) * 8, y: i.isMultiple(of: 2) ? 100 : 140 + CGFloat(i % 3) * 9) }
        #expect(ShapeRecognizer.recognize(stroke(scribble, jitter: 0)) == nil)
        // Des boucles d'écriture non plus.
        let loops = (0...300).map { i -> CGPoint in
            let t = CGFloat(i) / 300 * 6 * .pi
            return CGPoint(x: 60 + t * 14 + 25 * sin(t), y: 200 - 45 * (1 - cos(t)))
        }
        #expect(ShapeRecognizer.recognize(stroke(loops, jitter: 0)) == nil)
    }
}

@MainActor
struct PageOrganizationTests {
    private func makeModel() throws -> NoteEditorModel {
        let root = FileManager.default.temporaryDirectory.appending(path: "pages-\(UUID().uuidString)")
        let store = LibraryStore(rootURL: root.appending(path: "Notes"), trashURL: root.appending(path: "Trash"))
        let url = try #require(store.createNote(in: store.rootURL))
        return NoteEditorModel(url: url, store: store)
    }

    private func dot(at point: CGPoint) -> PKStroke {
        let points = (0..<3).map { i in
            PKStrokePoint(location: CGPoint(x: point.x + CGFloat(i) * 10, y: point.y), timeOffset: Double(i) * 0.01,
                          size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: .now))
    }

    @Test func movingAPageMovesItsInk() throws {
        let model = try makeModel()
        model.addPage()
        let first = model.layout.frames[0]
        let stroke = dot(at: CGPoint(x: 200, y: first.midY))
        model.insert(strokes: [stroke], images: [], from: stroke.renderBounds, at: CGPoint(x: 210, y: first.midY))
        #expect(model.pages.count >= 2)

        model.movePage(from: 0, to: 1)
        let second = model.layout.frames[1]
        let moved = try #require(model.canvas.drawing.strokes.first)
        #expect(second.contains(CGPoint(x: moved.renderBounds.midX, y: moved.renderBounds.midY)))

        model.undo()
        let back = try #require(model.canvas.drawing.strokes.first)
        #expect(first.contains(CGPoint(x: back.renderBounds.midX, y: back.renderBounds.midY)))
    }

    @Test func duplicatingAPageCopiesItsInk() throws {
        let model = try makeModel()
        let first = model.layout.frames[0]
        let stroke = dot(at: CGPoint(x: 200, y: first.midY))
        model.insert(strokes: [stroke], images: [], from: stroke.renderBounds, at: CGPoint(x: 210, y: first.midY))
        let pageCount = model.pages.count
        model.duplicatePage(0)
        #expect(model.pages.count == pageCount + 1)
        #expect(model.canvas.drawing.strokes.count == 2)
    }

    @Test func lassoUsesScreenPositionEvenWhenScrolled() throws {
        let model = try makeModel()
        let stroke = dot(at: CGPoint(x: 300, y: 600))
        model.insert(strokes: [stroke], images: [], from: stroke.renderBounds, at: CGPoint(x: 310, y: 600))
        model.clearLassoSelection()
        model.canvas.frame = CGRect(x: 0, y: 0, width: 800, height: 1000)
        model.canvas.zoomScale = 1
        model.canvas.contentOffset = CGPoint(x: 0, y: 400)
        // À l'écran, le trait est à y = 600 − 400 = 200.
        let around = [CGPoint(x: 250, y: 150), CGPoint(x: 400, y: 150), CGPoint(x: 400, y: 250), CGPoint(x: 250, y: 250)]
        model.selectWithLasso(viewPolygon: around)
        #expect(model.lassoSelection?.strokeIndices == [0])
    }

    @Test func holdingThePencilSnapsTheShapeImmediately() throws {
        let model = try makeModel()
        model.canvas.frame = CGRect(x: 0, y: 0, width: 800, height: 1000)
        model.canvas.zoomScale = 1
        model.canvas.contentOffset = .zero
        model.canvas.tool = PKInkingTool(.monoline, color: .black, width: 1.2)
        let circle = (0...60).map { i -> CGPoint in
            let t = CGFloat(i) / 60 * 2 * .pi
            return CGPoint(x: 300 + 80 * cos(t), y: 300 + 80 * sin(t))
        }
        #expect(model.snapShapeNow(viewPoints: circle))
        #expect(model.canvas.drawing.strokes.count == 1)
        #expect(model.canUndo)
        // Un trait d'écriture n'est pas transformé.
        let scribble = (0..<30).map { i in CGPoint(x: 100 + CGFloat(i) * 8, y: i.isMultiple(of: 2) ? 500 : 540 + CGFloat(i % 3) * 9) }
        #expect(!model.snapShapeNow(viewPoints: scribble))
    }

    /// Ligne puis « > » au bout : la pointe s'accroche à la ligne.
    @Test func chevronAfterALineBecomesAnArrowhead() throws {
        let model = try makeModel()
        model.canvas.frame = CGRect(x: 0, y: 0, width: 800, height: 1000)
        model.canvas.zoomScale = 1
        model.canvas.contentOffset = .zero
        model.canvas.tool = PKInkingTool(.monoline, color: .black, width: 1.2)
        let line = (0...70).map { CGPoint(x: 100 + CGFloat($0) * 4, y: 400 + (($0 % 2 == 0) ? 0.6 : -0.6)) }
        #expect(model.snapShapeNow(viewPoints: line))
        #expect(model.gestureFeedback?.text == "Ligne")
        let chevron = (0...20).map { CGPoint(x: 345 + CGFloat($0) * 2, y: 370 + CGFloat($0) * 1.5) }
            + (1...20).map { CGPoint(x: 385 - CGFloat($0) * 2, y: 400 + CGFloat($0) * 1.5) }
        #expect(model.snapShapeNow(viewPoints: chevron))
        #expect(model.gestureFeedback?.text == "Pointe de flèche")
        #expect(model.canvas.drawing.strokes.count == 2)
    }

    @Test func undoneInkDoesNotComeBackWhenWritingAgain() throws {
        let model = try makeModel()
        model.canvas.tool = PKInkingTool(.monoline, color: .black, width: 1)
        let kept = dot(at: CGPoint(x: 100, y: 100))
        model.insert(strokes: [kept], images: [], from: kept.renderBounds, at: CGPoint(x: 110, y: 100))
        model.clearLassoSelection()

        // PencilKit termine un trait sur l'ancien dessin : le trait annulé
        // (« undone ») revient avec le nouveau.
        let undone = dot(at: CGPoint(x: 100, y: 200))
        Thread.sleep(forTimeInterval: 0.01)
        let new = dot(at: CGPoint(x: 100, y: 300))
        model.canvas.drawing = PKDrawing(strokes: model.canvas.drawing.strokes + [undone, new])
        model.canvasViewDrawingDidChange(model.canvas)

        let ys = model.canvas.drawing.strokes.map { $0.renderBounds.midY.rounded() }
        #expect(model.canvas.drawing.strokes.count == 2)
        #expect(!ys.contains(200))
        #expect(ys.contains(300))
    }
}

struct ShapeStrokeSizeTests {
    /// La largeur d'outil redonne l'épaisseur choisie (0,5 mm, 1 mm…).
    @Test func monolineThicknessInvertsToolWidth() {
        for millimeters in [0.5, 0.7, 1.0, 2.0] as [CGFloat] {
            let thickness = millimeters * NoteLayout.pointsPerMillimeter
            let width = MonolineMetrics.toolWidth(forThickness: thickness)
            #expect(abs(NoteEditorModel.monolineThickness(forToolWidth: width) - thickness) < 0.01)
        }
    }

    /// Une forme au stylo le plus fin reste visible : en monoline, PencilKit
    /// trace 2 × (taille − 2), donc la taille doit dépasser 2.
    @Test func thinnestPenShapeIsVisible() {
        let width = MonolineMetrics.toolWidth(forThickness: 0.5 * NoteLayout.pointsPerMillimeter)
        let size = MonolineMetrics.livePointSize(forToolWidth: width)
        #expect(size > 2.5)
        // Celle que PencilKit donne à l'écriture (relevée sur iPad).
        #expect(abs(MonolineMetrics.livePointSize(forToolWidth: 0.75) - 2.75) < 0.001)
    }
}

struct EraserSizeTests {
    /// La gomme pixel propose toujours ses tailles, même quand PencilKit
    /// annonce une plage de largeurs vide.
    @Test func eraserPresetsNeverEmpty() {
        #expect(EraserConfig.presetMillimeters.count >= 4)
        #expect(EraserConfig.widthRange.upperBound > EraserConfig.widthRange.lowerBound)
    }
}
