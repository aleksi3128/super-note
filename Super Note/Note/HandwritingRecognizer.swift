import CryptoKit
import Foundation
import PencilKit
import UIKit
import Vision

/// Reconnaît l'écriture manuscrite d'une note (Vision, sur l'appareil) pour
/// pouvoir la retrouver avec la recherche.
nonisolated enum HandwritingRecognizer {
    /// Empreinte du dessin : la reconnaissance n'est relancée que s'il a changé.
    static func signature(of drawingData: Data) -> String {
        SHA256.hash(data: drawingData).map { String(format: "%02x", $0) }.joined()
    }

    @concurrent
    static func recognize(drawing: PKDrawing, layout: NoteLayout) async -> String {
        await recognize(drawing: drawing, layout: layout, cache: [:]).text
    }

    /// Ne repasse dans Vision que les pages dont l'encre a changé : `cache`
    /// associe l'empreinte de l'encre d'une page aux lignes déjà reconnues.
    @concurrent
    static func recognize(drawing: PKDrawing, layout: NoteLayout, cache: [String: [String]]) async
        -> (text: String, cache: [String: [String]]) {
        let bounds = drawing.bounds
        guard !bounds.isNull, !drawing.strokes.isEmpty else { return ("", [:]) }
        var lines: [String] = []
        var newCache: [String: [String]] = [:]
        for index in layout.pages(intersecting: bounds) {
            if Task.isCancelled { return ("", cache) }
            let frame = layout.frames[index]
            let pageStrokes = drawing.strokes.filter { $0.renderBounds.intersects(frame) }
            guard !pageStrokes.isEmpty else { continue }
            // L'empreinte inclut la position de la page : déplacer une page la refait.
            let key = "\(Int(frame.minY))-" + signature(of: PKDrawing(strokes: pageStrokes).dataRepresentation())
            if let known = cache[key] {
                newCache[key] = known
                lines += known
                continue
            }
            guard let image = inkOnWhite(drawing, rect: frame, scale: 1.5) else { continue }
            var request = RecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = [Locale.Language(identifier: "fr-FR"), Locale.Language(identifier: "en-US")]
            guard let observations = try? await request.perform(on: image) else { continue }
            let pageLines = observations.compactMap { $0.topCandidates(1).first?.string }
            newCache[key] = pageLines
            lines += pageLines
        }
        return (lines.joined(separator: "\n"), newCache)
    }

    /// Texte d'une image (sélection au lasso convertie en texte).
    @concurrent
    static func recognize(image: CGImage) async -> String {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = [Locale.Language(identifier: "fr-FR"), Locale.Language(identifier: "en-US")]
        guard let observations = try? await request.perform(on: image) else { return "" }
        return observations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    private static func inkOnWhite(_ drawing: PKDrawing, rect: CGRect, scale: CGFloat) -> CGImage? {
        let ink = NoteRenderer.inkImage(drawing, rect: rect, scale: scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: rect.size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: rect.size))
            ink.draw(in: CGRect(origin: .zero, size: rect.size))
        }.cgImage
    }
}
