import Foundation
import PencilKit
import UIKit

nonisolated enum PaperStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case blank, lined, grid, dots, seyes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .blank: "Vierge"
        case .lined: "Lignée"
        case .grid: "Petits carreaux"
        case .dots: "Pointillée"
        case .seyes: "Seyès"
        }
    }

    var symbol: String {
        switch self {
        case .blank: "doc"
        case .lined: "line.3.horizontal"
        case .grid: "squareshape.split.3x3"
        case .dots: "circle.grid.3x3"
        case .seyes: "text.justify.left"
        }
    }
}

/// Une page de la note : une feuille de papier A4 ou une page d'un PDF importé.
nonisolated struct NotePage: Codable, Sendable, Hashable {
    /// Index dans `NoteFile.documents` (nil pour une page de papier).
    var pdfDocument: Int?
    /// Index de la page dans ce PDF (à partir de 0).
    var pdfPage: Int?
    /// Hauteur dans le repère de la note (la largeur est toujours `NoteLayout.pageWidth`).
    var height: CGFloat

    static var paper: NotePage { NotePage(pdfDocument: nil, pdfPage: nil, height: NoteLayout.a4Height) }

    var isPaper: Bool { pdfDocument == nil }
}

/// Une image collée dans la note (capture, photo…).
nonisolated struct NoteImage: Codable, Sendable, Hashable, Identifiable {
    var id = UUID()
    /// PNG ou JPEG.
    var data: Data
    /// Position dans le repère de la note.
    var frame: CGRect
}

/// Paramètres d'un trait qui est le graphe d'une fonction, modifiables après
/// coup. Le trait est retrouvé par sa date de création et son nombre de
/// points (conservés tels quels par PencilKit) ; la courbe est exprimée dans
/// le repère de son tracé, avant la transformation du trait.
nonisolated struct NoteFunctionCurve: Codable, Sendable, Equatable {
    var strokeDate: Date
    var pointCount: Int
    var curve: FunctionCurve

    init(stroke: PKStroke, curve: FunctionCurve) {
        strokeDate = stroke.path.creationDate
        pointCount = stroke.path.count
        self.curve = curve
    }

    /// Un trait gommé en partie (masque) n'est plus la courbe.
    func matches(_ stroke: PKStroke) -> Bool {
        stroke.path.creationDate == strokeDate && stroke.path.count == pointCount && stroke.mask == nil
    }
}

/// Contenu d'un fichier `.supernote` (property list binaire).
nonisolated struct NoteFile: Codable, Sendable {
    static let fileExtension = "supernote"
    static let currentVersion = 2

    var version = currentVersion
    /// Par défaut : petits carreaux bleu clair sur fond blanc.
    var paper: PaperStyle = .grid
    var drawing = Data()
    var pages: [NotePage] = [.paper]
    var images: [NoteImage] = []
    /// PDF importés (les pages y font référence par index).
    var documents: [Data] = []
    /// Texte des PDF importés, pour la recherche.
    var documentText = ""
    /// Écriture manuscrite reconnue, pour la recherche.
    var handwrittenText = ""
    /// Empreinte du dessin au moment de la reconnaissance.
    var handwritingSignature = ""
    /// Courbes de fonctions modifiables.
    var functionCurves: [NoteFunctionCurve] = []

    init() {}

    private enum CodingKeys: String, CodingKey {
        case version, paper, drawing, pages, images, documents, documentText, handwrittenText, handwritingSignature
        case functionCurves
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        paper = try c.decodeIfPresent(PaperStyle.self, forKey: .paper) ?? .grid
        drawing = try c.decodeIfPresent(Data.self, forKey: .drawing) ?? Data()
        images = try c.decodeIfPresent([NoteImage].self, forKey: .images) ?? []
        documents = try c.decodeIfPresent([Data].self, forKey: .documents) ?? []
        documentText = try c.decodeIfPresent(String.self, forKey: .documentText) ?? ""
        handwrittenText = try c.decodeIfPresent(String.self, forKey: .handwrittenText) ?? ""
        handwritingSignature = try c.decodeIfPresent(String.self, forKey: .handwritingSignature) ?? ""
        functionCurves = (try? c.decodeIfPresent([NoteFunctionCurve].self, forKey: .functionCurves)) ?? []
        if let pages = try c.decodeIfPresent([NotePage].self, forKey: .pages), !pages.isEmpty {
            self.pages = pages
        } else {
            // Version 1 : une seule feuille qui s'allongeait vers le bas.
            let bounds = (try? PKDrawing(data: drawing))?.bounds ?? .null
            let bottom = bounds.isNull ? 0 : bounds.maxY
            let count = max(1, Int(ceil(bottom / (NoteLayout.a4Height + NoteLayout.gap))))
            pages = Array(repeating: .paper, count: count)
        }
    }

    static func load(from url: URL) throws -> NoteFile {
        let data = try Data(contentsOf: url)
        if data.isEmpty { return NoteFile() }
        return try PropertyListDecoder().decode(NoteFile.self, from: data)
    }

    func write(to url: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        var file = self
        file.version = Self.currentVersion
        let data = try encoder.encode(file)
        // L'écriture atomique remplace le fichier : on préserve les favoris.
        let preserved = url.extendedAttributes(FileAttributes.preservedOnWrite)
        try data.write(to: url, options: .atomic)
        url.restoreExtendedAttributes(preserved)
    }

    /// Tout le texte cherchable de la note.
    var searchableText: String {
        [handwrittenText, documentText].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Retire les PDF qui ne sont plus utilisés par aucune page.
    mutating func pruneDocuments() {
        let used = Set(pages.compactMap(\.pdfDocument))
        guard used.count < documents.count else { return }
        var remap: [Int: Int] = [:]
        var kept: [Data] = []
        for (index, data) in documents.enumerated() where used.contains(index) {
            remap[index] = kept.count
            kept.append(data)
        }
        documents = kept
        pages = pages.map { page in
            var page = page
            if let doc = page.pdfDocument { page.pdfDocument = remap[doc] }
            return page
        }
    }
}

/// Disposition verticale des pages dans le repère de la note.
nonisolated struct NoteLayout: Sendable, Equatable {
    /// Largeur logique d'une page : le canvas est zoomé pour la faire tenir
    /// dans la largeur du volet, quelle que soit sa taille.
    static let pageWidth: CGFloat = 834
    /// Format A4 (210 × 297 mm) : 834 × 297 / 210.
    static let a4Height: CGFloat = 1179.5
    /// Espace entre deux pages.
    static let gap: CGFloat = 28
    /// Points par millimètre sur une page A4.
    static let pointsPerMillimeter: CGFloat = pageWidth / 210

    let frames: [CGRect]

    init(pages: [NotePage]) {
        var y: CGFloat = 0
        var frames: [CGRect] = []
        for page in pages {
            frames.append(CGRect(x: 0, y: y, width: Self.pageWidth, height: page.height))
            y += page.height + Self.gap
        }
        self.frames = frames
    }

    var totalHeight: CGFloat { frames.last?.maxY ?? 0 }

    /// Page la plus proche d'une ordonnée.
    func pageIndex(at y: CGFloat) -> Int {
        guard !frames.isEmpty else { return 0 }
        if let index = frames.firstIndex(where: { y < $0.maxY + Self.gap / 2 }) { return index }
        return frames.count - 1
    }

    /// Pages qui croisent un rectangle.
    func pages(intersecting rect: CGRect) -> [Int] {
        frames.indices.filter { frames[$0].intersects(rect) }
    }
}

/// Dessine le papier (lignes, carreaux…) d'une page, en coordonnées locales à la page.
nonisolated enum PaperRenderer {
    static func draw(_ style: PaperStyle, in ctx: CGContext, rect: CGRect, pageSize: CGSize) {
        let paper = rect.intersection(CGRect(origin: .zero, size: pageSize))
        guard !paper.isNull, !paper.isEmpty else { return }

        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(paper)
        ctx.clip(to: paper)

        // Couleurs Flat UI : Peter River, Alizarin, Amethyst, Concrete.
        let blue = UIColor(red: 0.204, green: 0.596, blue: 0.859, alpha: 0.5)
        let margin = UIColor(red: 0.906, green: 0.298, blue: 0.235, alpha: 0.55)
        let lilac = UIColor(red: 0.608, green: 0.349, blue: 0.714, alpha: 1)

        switch style {
        case .blank:
            break
        case .lined:
            horizontalLines(ctx, in: paper, spacing: 32, start: 96, color: blue, width: 1)
            verticalLine(ctx, in: paper, x: 80, color: margin, width: 1)
        case .grid:
            // Petits carreaux de 5 mm, bleu clair.
            let lightBlue = UIColor(red: 0.204, green: 0.596, blue: 0.859, alpha: 0.42)
            let step = 5 * NoteLayout.pointsPerMillimeter
            horizontalLines(ctx, in: paper, spacing: step, start: 0, color: lightBlue, width: 0.8)
            verticalLines(ctx, in: paper, spacing: step, start: 0, color: lightBlue, width: 0.8)
        case .dots:
            dots(ctx, in: paper, spacing: 24, radius: 1.3, color: UIColor(red: 0.584, green: 0.647, blue: 0.651, alpha: 0.8))
        case .seyes:
            // Grands carreaux : interligne de 8 pt, carreau de 32 pt, marge rouge.
            horizontalLines(ctx, in: paper, spacing: 8, start: 64, color: lilac.withAlphaComponent(0.25), width: 0.5)
            horizontalLines(ctx, in: paper, spacing: 32, start: 64, color: lilac.withAlphaComponent(0.6), width: 0.8)
            verticalLines(ctx, in: paper, spacing: 32, start: 128, color: lilac.withAlphaComponent(0.45), width: 0.6)
            verticalLine(ctx, in: paper, x: 112, color: margin, width: 1.2)
        }
    }

    private static func horizontalLines(_ ctx: CGContext, in rect: CGRect, spacing: CGFloat, start: CGFloat, color: UIColor, width: CGFloat) {
        var y = max(start, start + ceil((rect.minY - start) / spacing) * spacing)
        guard y <= rect.maxY else { return }
        while y <= rect.maxY {
            ctx.move(to: CGPoint(x: rect.minX, y: y))
            ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
            y += spacing
        }
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(width)
        ctx.strokePath()
    }

    private static func verticalLines(_ ctx: CGContext, in rect: CGRect, spacing: CGFloat, start: CGFloat, color: UIColor, width: CGFloat) {
        var x = max(start, start + ceil((rect.minX - start) / spacing) * spacing)
        guard x <= rect.maxX else { return }
        while x <= rect.maxX {
            ctx.move(to: CGPoint(x: x, y: rect.minY))
            ctx.addLine(to: CGPoint(x: x, y: rect.maxY))
            x += spacing
        }
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(width)
        ctx.strokePath()
    }

    private static func verticalLine(_ ctx: CGContext, in rect: CGRect, x: CGFloat, color: UIColor, width: CGFloat) {
        guard x >= rect.minX, x <= rect.maxX else { return }
        ctx.move(to: CGPoint(x: x, y: rect.minY))
        ctx.addLine(to: CGPoint(x: x, y: rect.maxY))
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(width)
        ctx.strokePath()
    }

    private static func dots(_ ctx: CGContext, in rect: CGRect, spacing: CGFloat, radius: CGFloat, color: UIColor) {
        ctx.setFillColor(color.cgColor)
        var y = ceil(rect.minY / spacing) * spacing
        while y <= rect.maxY {
            var x = ceil(rect.minX / spacing) * spacing
            while x <= rect.maxX {
                ctx.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                x += spacing
            }
            y += spacing
        }
        ctx.fillPath()
    }
}

// MARK: - Note vide et titre automatique

nonisolated extension NoteFile {
    /// Rien n'a jamais été mis dans la note : ni encre, ni image, ni PDF, et
    /// une seule feuille de papier.
    var isBlank: Bool {
        guard images.isEmpty, documents.isEmpty, pages.count == 1, pages[0].isPaper else { return false }
        if drawing.isEmpty { return true }
        guard let ink = try? PKDrawing(data: drawing) else { return false }
        return ink.strokes.isEmpty
    }

    /// Titre donné automatiquement (« Note du 16 nov. 2026 à 14h32 »,
    /// « Note sans titre 2 »…), jamais choisi par l'utilisateur.
    static func isDefaultTitle(_ title: String) -> Bool {
        LibraryStore.isDefaultNoteTitle(title)
    }

    /// Titre tiré des premiers mots reconnus (au plus `maxLength` caractères),
    /// ou nil si l'écriture ne donne rien d'exploitable.
    static func suggestedTitle(fromRecognizedText text: String, maxLength: Int = 40) -> String? {
        let trim = CharacterSet.whitespaces.union(.punctuationCharacters).union(.symbols)
        for line in text.split(whereSeparator: \.isNewline) {
            let cleaned = line
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: " ")
            let words = cleaned.split(whereSeparator: \.isWhitespace).map(String.init)
            var title = ""
            for word in words {
                let candidate = title.isEmpty ? word : "\(title) \(word)"
                if candidate.count > maxLength { break }
                title = candidate
            }
            if title.isEmpty, let first = words.first { title = String(first.prefix(maxLength)) }
            title = title.trimmingCharacters(in: trim)
            // Au moins deux lettres : « 1 » ou « — » ne font pas un titre.
            if title.filter(\.isLetter).count >= 2 { return title }
        }
        return nil
    }

    /// Nom libre dans `folder` : `base`, sinon « base 2 », « base 3 »…
    static func availableName(_ base: String, in folder: URL) -> String {
        var index = 1
        while true {
            let name = index == 1 ? base : "\(base) \(index)"
            let candidate = folder.appending(path: "\(name).\(fileExtension)", directoryHint: .notDirectory)
            if !FileManager.default.fileExists(atPath: candidate.path(percentEncoded: false)) { return name }
            index += 1
        }
    }
}

// MARK: - Presse-papiers

/// Encre copiée au lasso : traits vectoriels et images, avec leurs bornes.
/// Écrite dans le presse-papiers sous un type propre à l'app (à côté d'un
/// PNG pour les autres apps), elle se recolle modifiable.
nonisolated struct InkClipboard: Codable, Sendable {
    static let pasteboardType = "com.aleksiiiiiii.supernote.ink"

    /// `PKDrawing(strokes:).dataRepresentation()`.
    var drawing: Data
    var images: [NoteImage]
    /// Bornes du contenu copié, dans le repère de la note d'origine.
    var bounds: CGRect

    init(strokes: [PKStroke], images: [NoteImage], bounds: CGRect) {
        drawing = strokes.isEmpty ? Data() : PKDrawing(strokes: strokes).dataRepresentation()
        self.images = images
        self.bounds = bounds
    }

    var strokes: [PKStroke] {
        guard !drawing.isEmpty else { return [] }
        return (try? PKDrawing(data: drawing))?.strokes ?? []
    }

    var isEmpty: Bool { drawing.isEmpty && images.isEmpty }

    func encoded() throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(self)
    }

    static func decoded(from data: Data) -> InkClipboard? {
        try? PropertyListDecoder().decode(InkClipboard.self, from: data)
    }

    /// Type de l'image (PNG ou JPEG) d'après sa signature.
    static func imageTypeIdentifier(for data: Data) -> String {
        data.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "public.png" : "public.jpeg"
    }
}
