import Foundation
import Testing
import UIKit
@testable import Super_Note

struct LaTeXConversionTests {
    @Test func recognizedFormulasBecomePlottable() throws {
        let cases: [(String, Double, Double)] = [
            (#"y = \frac { 1 } { 2 } x ^ { 2 }"#, 3, 4.5),
            (#"y = \sqrt { x + 1 }"#, 3, 2),
            (#"f ( x ) = 2 \sin \left( 3 x \right)"#, 0.5, 2 * sin(1.5)),
            (#"y = e ^ { - x } \cdot \cos x"#, 1, exp(-1) * cos(1)),
            (#"y = \mathrm { e } ^ { x ^ { 2 } }"#, 1, M_E),
            (#"y = \sqrt [ 3 ] { x }"#, 8, 2),
            (#"y = \left| x - 2 \right|"#, 0, 2),
        ]
        for (latex, x, expected) in cases {
            let formula = try MathExpression.parse(latex: latex)
            #expect(abs(formula.evaluate(x) - expected) < 1e-9, "\(latex)")
        }
    }

    @Test func refusesWhatCannotBePlotted() {
        for latex in [#"x _ { 0 } = 1"#, #"\begin{pmatrix} 1 & 2 \end{pmatrix}"#, #"\int x d x"#] {
            #expect(throws: MathExpression.ParseError.self) { try MathExpression.parse(latex: latex) }
        }
    }
}

struct MathRecognizerTests {
    /// Une formule dessinée (police manuscrite) est lue par le modèle Core ML.
    @Test func readsADrawnFormula() throws {
        let text = "x² + 3x = 0" as NSString
        let font = UIFont(name: "Noteworthy-Light", size: 64) ?? .systemFont(ofSize: 64)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.black]
        let size = text.size(withAttributes: attributes)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: CGSize(width: size.width + 40, height: size.height + 40), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: size.width + 40, height: size.height + 40))
            text.draw(at: CGPoint(x: 20, y: 20), withAttributes: attributes)
        }
        let latex = try MathRecognizer.shared.recognize(try #require(image.cgImage))
        #expect(latex.contains("x"), "\(latex)")
        #expect(latex.contains("^"), "\(latex)")
        #expect(latex.contains("="), "\(latex)")
    }

    @Test func decodesByteLevelTokens() {
        // « Ġ » code l'espace dans le BPE de GPT-2.
        #expect(MathRecognizer.text(of: [1, 5, 6, 2], vocabulary: ["", "", "", "", "", "x", "Ġ=", ""]) == "x =")
    }
}
