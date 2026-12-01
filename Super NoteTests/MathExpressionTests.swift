import Foundation
import PencilKit
import Testing
@testable import Super_Note

struct MathExpressionTests {
    @Test func parsesAsWrittenByHand() throws {
        let cases: [(String, Double, Double)] = [
            ("2sin(x) + x/3", 0.7, 2 * sin(0.7) + 0.7 / 3),
            ("1,5 e^(−x²/2)", 0.7, 1.5 * exp(-0.49 / 2)),
            ("y = 3x(x−1)", 0.7, 3 * 0.7 * -0.3),
            ("sin 2x", 0.7, sin(1.4)),
            ("|x| − 2", -0.7, -1.3),
            ("√(x+1)", 0.7, sqrt(1.7)),
            ("2πx", 0.5, .pi),
            ("e^-x cos(3x)", 0.7, exp(-0.7) * cos(2.1)),
            ("x²+2x³", 0.7, 0.49 + 2 * 0.343),
            ("-x^2", 0.7, -0.49),
            ("f(t) = ln(t)", 2, log(2)),
        ]
        for (text, x, expected) in cases {
            let formula = try MathExpression.parse(text)
            #expect(abs(formula.evaluate(x) - expected) < 1e-12, "\(text)")
            // Relu à l'identique depuis son écriture enregistrée.
            let back = try MathExpression.parse(formula.preciseText)
            #expect(abs(back.evaluate(x) - expected) < 1e-12, "\(text) → \(formula.preciseText)")
        }
    }

    @Test func writesCleanly() throws {
        #expect(try MathExpression.parse("x^2 - 3x + 1").description == "x² − 3x + 1")
        #expect(try MathExpression.parse("3x(x-1)").description == "3x(x − 1)")
        #expect(try MathExpression.parse("1,5 e^(-x^2/2)").description == "1,5 e^(−x²/2)")
    }

    @Test func reportsMistakes() {
        for text in ["2x +", "sin(", "foo(x)", "|x"] {
            #expect(throws: MathExpression.ParseError.self) { try MathExpression.parse(text) }
        }
    }

    /// Une courbe enregistrée avant l'ajout des nouveaux champs se relit.
    @Test func oldCurvesStillDecode() throws {
        let json = #"{"family":"sinusoid","axis":"horizontal","origin":[10,20],"unit":39.7,"amplitude":1.5,"rate":2,"phase":0,"odd":false,"start":0,"end":5}"#
        let curve = try JSONDecoder().decode(FunctionCurve.self, from: Data(json.utf8))
        #expect(curve.family == .sinusoid && curve.damping == 0 && curve.formula == nil)
        let plotted = FunctionCurve(family: .expression, origin: .zero, amplitude: 1, formula: try MathExpression.parse("sin(x)/x"), start: 1, end: 5)
        let back = try JSONDecoder().decode(FunctionCurve.self, from: JSONEncoder().encode(plotted))
        #expect(back.value(2) == plotted.value(2))
    }
}

struct NewFamilyRecognitionTests {
    private func stroke(_ x0: CGFloat, _ x1: CGFloat, _ f: (CGFloat) -> CGFloat) -> PKStroke {
        let points = stride(from: x0, through: x1, by: 3).enumerated().map { i, x in
            let wobble = sin(CGFloat(i) * 0.9)
            return PKStrokePoint(location: CGPoint(x: x + wobble, y: f(x) - wobble), timeOffset: Double(i) * 0.01,
                                 size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: .now))
    }

    @Test func bellSigmoidAndDampedOscillation() throws {
        let gaussian = try #require(ShapeRecognizer.recognize(stroke(40, 380) { 280 - 160 * exp(-pow(($0 - 190) / 75, 2) / 2) }))
        #expect(gaussian.shape == .gaussian)
        let sigmoid = try #require(ShapeRecognizer.recognize(stroke(40, 380) { 200 - 120 * tanh(($0 - 210) / 40) }))
        #expect(sigmoid.shape == .sigmoid)
        let damped = try #require(ShapeRecognizer.recognize(stroke(40, 440) { 200 - 110 * exp(-($0 - 40) / 160) * cos(($0 - 40) / 400 * 8 * .pi) }))
        #expect(damped.shape == .damped)
    }
}

@MainActor
struct PlotFunctionTests {
    private func makeModel() throws -> NoteEditorModel {
        let root = FileManager.default.temporaryDirectory.appending(path: "plot-\(UUID().uuidString)")
        let store = LibraryStore(rootURL: root.appending(path: "Notes"), trashURL: root.appending(path: "Trash"))
        let url = try #require(store.createNote(in: store.rootURL))
        let model = NoteEditorModel(url: url, store: store)
        model.canvas.frame = CGRect(x: 0, y: 0, width: 800, height: 1000)
        model.canvas.zoomScale = 1
        model.canvas.contentOffset = .zero
        model.canvas.tool = PKInkingTool(.monoline, color: .black, width: 0.75)
        return model
    }

    @Test func plottedFunctionIsEditableAndSaved() throws {
        let model = try makeModel()
        #expect(model.plotFunction(try MathExpression.parse("x²/4"), from: -3, to: 3, axes: true))
        // Deux axes et la courbe, sélectionnée pour la modifier.
        #expect(model.canvas.drawing.strokes.count == 3)
        #expect(model.curveSelection?.curve.family == .expression)
        let before = model.canvas.drawing.strokes[2].renderBounds
        model.setSelectedCurveFormula(try MathExpression.parse("sin(x)"))
        #expect(model.canvas.drawing.strokes[2].renderBounds != before)
        model.deselectCurve()

        model.saveNow()
        let file = try NoteFile.load(from: model.url)
        #expect(file.functionCurves.count == 1)
        #expect(abs((file.functionCurves[0].curve.value(1) ?? 0) - sin(1)) < 1e-9)
    }

    /// tan a des asymptotes : un trait par branche.
    @Test func discontinuousFunctionsAreSplit() throws {
        let model = try makeModel()
        #expect(model.plotFunction(try MathExpression.parse("tan(x)"), from: -4, to: 4, axes: false))
        #expect(model.canvas.drawing.strokes.count == 3)
        model.undo()
        #expect(model.canvas.drawing.strokes.isEmpty)
    }
}
