import Foundation
import PencilKit
import Testing
@testable import Super_Note

struct FunctionRecognitionTests {
    private let cm = FunctionCurve.centimeter

    /// Trait le long de y = f(x) (repère de l'écran), avec un léger tremblement.
    private func stroke(_ x0: CGFloat, _ x1: CGFloat, jitter: CGFloat = 1, _ f: (CGFloat) -> CGFloat) -> PKStroke {
        let points = stride(from: x0, through: x1, by: 3).enumerated().map { i, x in
            let wobble = sin(CGFloat(i) * 0.9) * jitter
            return PKStrokePoint(location: CGPoint(x: x + wobble, y: f(x) - wobble), timeOffset: Double(i) * 0.01,
                                 size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: .now))
    }

    @Test func usualFunctionsAreRecognized() throws {
        let cases: [(ShapeRecognizer.Shape, PKStroke)] = [
            (.sinusoid, stroke(40, 400) { 200 + 60 * sin(($0 - 40) / 360 * 6 * .pi) }),
            (.cubic, stroke(60, 340) { 200 - 140 * pow(($0 - 200) / 140, 3) }),
            (.squareRoot, stroke(60, 340) { 300 - 200 * sqrt(($0 - 60) / 280) }),
            (.exponential, stroke(60, 340) { 100 + 220 * exp(-($0 - 60) / 70) }),
            (.logarithm, stroke(45, 340) { 300 - 70 * log(($0 - 40) / 10) }),
            (.hyperbola, stroke(35, 340) { 50 + 3000 / ($0 - 20) }),
        ]
        for (expected, input) in cases {
            let result = try #require(ShapeRecognizer.recognize(input))
            #expect(result.shape == expected)
            #expect(result.function != nil)
        }
    }

    /// Les paramètres retrouvés sont ceux de la courbe tracée (en cm).
    @Test func parametersAreRecoveredInCentimeters() throws {
        let points = stride(from: CGFloat(50), through: 400, by: 1.5).map { (x: CGFloat) -> CGPoint in
            CGPoint(x: x, y: 200 - 1.5 * cm * cos((x - 50) / cm * 1.2 + 0.4))
        }
        let fit = try #require(FunctionFitter.fit(points, family: .sinusoid))
        #expect(abs(fit.curve.amplitude - 1.5) < 0.01)
        #expect(abs(fit.curve.rate - 1.2) < 0.01)
        #expect(abs(fit.curve.phase - 0.4) < 0.01)
        #expect(fit.mean < 0.05)
        #expect(fit.curve.equation == "y = 1,5 cos(1,2x + 0,4)")
    }

    /// Étirer une courbe donne la courbe des points étirés (même famille).
    @Test func stretchingKeepsTheFamily() throws {
        let points = stride(from: CGFloat(60), through: 340, by: 1.5).map { (x: CGFloat) -> CGPoint in
            CGPoint(x: x, y: 330 - 0.5 * cm * exp((x - 60) / cm * 0.6))
        }
        let curve = try #require(FunctionFitter.fit(points, family: .exponential)?.curve)
        let t = CGAffineTransform(a: 2, b: 0, c: 0, d: 0.5, tx: 30, ty: -12)
        let stretched = try #require(curve.transformed(by: t))
        let worst = points.map { stretched.distance(to: $0.applying(t)) }.max() ?? .infinity
        #expect(worst < 0.01)
        #expect(curve.transformed(by: CGAffineTransform(rotationAngle: 0.3)) == nil)
    }

    @Test func zigzagAndHandwritingAreNotSinusoids() {
        let zigzag = (0..<7).map { i in CGPoint(x: 40 + CGFloat(i) * 60, y: i.isMultiple(of: 2) ? 260 : 140) }
        var dense: [PKStrokePoint] = []
        for (a, b) in zip(zigzag, zigzag.dropFirst()) {
            for k in 0..<20 {
                let t = CGFloat(k) / 20
                dense.append(PKStrokePoint(location: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t),
                                           timeOffset: Double(dense.count) * 0.01, size: CGSize(width: 3, height: 3),
                                           opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2))
            }
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: dense, creationDate: .now))
        #expect(ShapeRecognizer.recognize(stroke)?.shape == .polyline)
    }
}

@MainActor
struct FunctionCurveEditingTests {
    private func makeModel() throws -> NoteEditorModel {
        let root = FileManager.default.temporaryDirectory.appending(path: "curves-\(UUID().uuidString)")
        let store = LibraryStore(rootURL: root.appending(path: "Notes"), trashURL: root.appending(path: "Trash"))
        let url = try #require(store.createNote(in: store.rootURL))
        let model = NoteEditorModel(url: url, store: store)
        model.canvas.frame = CGRect(x: 0, y: 0, width: 800, height: 1000)
        model.canvas.zoomScale = 1
        model.canvas.contentOffset = .zero
        model.canvas.tool = PKInkingTool(.monoline, color: .black, width: 1.2)
        return model
    }

    private let wave = stride(from: CGFloat(60), through: 420, by: 3).map { (x: CGFloat) -> CGPoint in
        CGPoint(x: x, y: 300 + 50 * sin((x - 60) / 360 * 4 * .pi))
    }

    @Test func snappedFunctionCanBeEditedAndUndone() throws {
        let model = try makeModel()
        #expect(model.snapShapeNow(viewPoints: wave))
        #expect(model.gestureFeedback?.text.hasPrefix("Sinusoïde · y = ") == true)

        // Toucher la courbe la sélectionne.
        #expect(model.selectCurve(atViewPoint: CGPoint(x: 60, y: 300)))
        let original = try #require(model.curveSelection?.curve)
        let before = model.canvas.drawing.strokes[0].renderBounds

        // Amplitude doublée : la courbe est deux fois plus haute.
        var taller = original
        taller[.amplitude] = original[.amplitude] * 2
        model.beginCurveEdit()
        model.setSelectedCurve(taller)
        model.endCurveEdit()
        let after = model.canvas.drawing.strokes[0].renderBounds
        #expect(after.height > before.height * 1.7)
        #expect(model.curveSelection?.curve == taller)

        // Toujours modifiable après coup, puis une seule annulation.
        model.deselectCurve()
        #expect(model.selectCurve(atViewPoint: CGPoint(x: 60, y: 300)))
        #expect(model.curveSelection?.curve == taller)
        model.undo()
        #expect(abs(model.canvas.drawing.strokes[0].renderBounds.height - before.height) < 1)
        #expect(model.selectCurve(atViewPoint: CGPoint(x: 60, y: 300)))
        #expect(model.curveSelection?.curve == original)
    }

    @Test func changingTheFamilyRefitsTheCurve() throws {
        let model = try makeModel()
        let exp = stride(from: CGFloat(60), through: 340, by: 3).map { (x: CGFloat) in CGPoint(x: x, y: 100 + 220 * Foundation.exp(-(x - 60) / 70)) }
        #expect(model.snapShapeNow(viewPoints: exp))
        #expect(model.selectCurve(strokeIndex: 0))
        model.changeSelectedCurveFamily(.hyperbola)
        #expect(model.curveSelection?.curve.family == .hyperbola)
        #expect(model.canUndo)
    }

    /// Largeur et hauteur indépendantes : l'encre garde son épaisseur
    /// moyenne, la courbe reste modifiable avec ses nouveaux paramètres.
    @Test func lassoStretchesWidthOnly() throws {
        let model = try makeModel()
        #expect(model.snapShapeNow(viewPoints: wave))
        let curve = try #require({ () -> FunctionCurve? in
            model.selectCurve(strokeIndex: 0)
            defer { model.deselectCurve() }
            return model.curveSelection?.curve
        }())
        let start = model.canvas.drawing.strokes[0].renderBounds
        model.selectWithLasso(viewPolygon: [CGPoint(x: 0, y: 0), CGPoint(x: 800, y: 0), CGPoint(x: 800, y: 700), CGPoint(x: 0, y: 700)])
        let bounds = try #require(model.lassoSelection?.bounds)
        let stretch = CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY)
            .concatenating(CGAffineTransform(scaleX: 1.5, y: 1))
            .concatenating(CGAffineTransform(translationX: bounds.minX, y: bounds.minY))
        model.beginSelectionTransform()
        model.endSelectionTransform(stretch)

        let stroke = model.canvas.drawing.strokes[0]
        #expect(stroke.transform == .identity)
        #expect(abs(stroke.renderBounds.width - start.width * 1.5) < start.width * 0.05)
        #expect(abs(stroke.renderBounds.height - start.height) < 4)
        #expect(model.selectCurve(strokeIndex: 0))
        let stretched = try #require(model.curveSelection?.curve)
        #expect(abs(stretched.rate - curve.rate / 1.5) < 1e-6)
        #expect(abs(stretched.amplitude - curve.amplitude) < 1e-6)
        model.deselectCurve()
        model.undo()
        #expect(abs(model.canvas.drawing.strokes[0].renderBounds.width - start.width) < 1)
    }

    @Test func curvesAreSavedWithTheNote() throws {
        let model = try makeModel()
        #expect(model.snapShapeNow(viewPoints: wave))
        model.saveNow()
        let file = try NoteFile.load(from: model.url)
        #expect(file.functionCurves.count == 1)
        #expect(file.functionCurves.first?.curve.family == .sinusoid)
        let drawing = try PKDrawing(data: file.drawing)
        #expect(file.functionCurves.first?.matches(drawing.strokes[0]) == true)
    }
}

@MainActor
struct LassoAndArrowTests {
    private func stroke(_ points: [CGPoint]) -> PKStroke {
        var dense: [PKStrokePoint] = []
        for (a, b) in zip(points, points.dropFirst()) {
            let steps = max(1, Int(hypot(b.x - a.x, b.y - a.y) / 3))
            for k in 0..<steps {
                let t = CGFloat(k) / CGFloat(steps)
                dense.append(PKStrokePoint(location: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t),
                                           timeOffset: Double(dense.count) * 0.01, size: CGSize(width: 3, height: 3),
                                           opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2))
            }
        }
        return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: dense, creationDate: .now))
    }

    /// Le lasso prend ce qu'il touche, même en partie.
    @Test func lassoTakesPartiallyEnclosedInk() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "lasso-\(UUID().uuidString)")
        let store = LibraryStore(rootURL: root.appending(path: "Notes"), trashURL: root.appending(path: "Trash"))
        let url = try #require(store.createNote(in: store.rootURL))
        let model = NoteEditorModel(url: url, store: store)
        model.canvas.frame = CGRect(x: 0, y: 0, width: 800, height: 1000)
        model.canvas.zoomScale = 1
        model.canvas.contentOffset = .zero
        let line = stroke([CGPoint(x: 100, y: 300), CGPoint(x: 500, y: 300)])
        model.canvas.drawing = PKDrawing(strokes: [line])
        model.canvasViewDrawingDidChange(model.canvas)
        // Seul le début du trait est entouré.
        model.selectWithLasso(viewPolygon: [CGPoint(x: 60, y: 250), CGPoint(x: 180, y: 250), CGPoint(x: 180, y: 350), CGPoint(x: 60, y: 350)])
        #expect(model.lassoSelection?.strokeIndices == [0])
        // Un lasso qui ne fait que croiser le trait, sans en entourer de point.
        model.clearLassoSelection()
        model.selectWithLasso(viewPolygon: [CGPoint(x: 300.5, y: 250), CGPoint(x: 301.5, y: 250), CGPoint(x: 301.5, y: 350), CGPoint(x: 300.5, y: 350)])
        #expect(model.lassoSelection?.strokeIndices == [0])
        // Un lasso à côté ne prend rien.
        model.clearLassoSelection()
        model.selectWithLasso(viewPolygon: [CGPoint(x: 100, y: 400), CGPoint(x: 300, y: 400), CGPoint(x: 300, y: 500)])
        #expect(model.lassoSelection == nil)
    }

    /// Une forme tracée dans une couleur pas encore utilisée a l'épaisseur
    /// de l'écriture faite avec le même stylo.
    @Test func shapeInANewColorKeepsThePenThickness() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "size-\(UUID().uuidString)")
        let store = LibraryStore(rootURL: root.appending(path: "Notes"), trashURL: root.appending(path: "Trash"))
        let url = try #require(store.createNote(in: store.rootURL))
        let model = NoteEditorModel(url: url, store: store)
        model.canvas.frame = CGRect(x: 0, y: 0, width: 800, height: 1000)
        model.canvas.zoomScale = 1
        model.canvas.contentOffset = .zero
        let width: CGFloat = 0.8125
        model.canvas.tool = PKInkingTool(.monoline, color: .blue, width: width)
        // Écriture en bleu : PencilKit lui a donné des points de 2,9.
        let written = (0..<20).map { i in
            PKStrokePoint(location: CGPoint(x: 100 + CGFloat(i) * 4, y: 100), timeOffset: Double(i) * 0.01,
                          size: CGSize(width: 2.9, height: 2.9), opacity: 1, force: 0.6, azimuth: 0, altitude: 0.9)
        }
        let stroke = PKStroke(ink: PKInk(.monoline, color: .blue), path: PKStrokePath(controlPoints: written, creationDate: .now))
        model.canvas.drawing = PKDrawing(strokes: [stroke])
        model.canvasViewDrawingDidChange(model.canvas)
        // Même stylo, en rouge (aucun trait rouge encore) : une ligne.
        model.canvas.tool = PKInkingTool(.monoline, color: .red, width: width)
        #expect(model.snapShapeNow(viewPoints: (0...40).map { CGPoint(x: 100 + CGFloat($0) * 7, y: 400) }))
        let shape = try #require(model.canvas.drawing.strokes.last)
        #expect(abs((shape.path.first?.size.width ?? 0) - 2.9) < 0.001)
    }

    /// Un trait, puis un petit retour en arrière dessus : une flèche dont la
    /// pointe est au demi-tour.
    @Test func retracingTheEndOfALineMakesAnArrow() throws {
        let result = try #require(ShapeRecognizer.recognize(stroke([CGPoint(x: 60, y: 200), CGPoint(x: 340, y: 203), CGPoint(x: 305, y: 202)])))
        #expect(result.shape == .arrow)
        let points = result.stroke.path.map(\.location)
        let tip = try #require(points.max { $0.x < $1.x })
        #expect(abs(tip.x - 340) < 4)
        // Une ligne simple reste une ligne.
        #expect(ShapeRecognizer.recognize(stroke([CGPoint(x: 60, y: 200), CGPoint(x: 340, y: 203)]))?.shape == .line)
    }
}
