import Foundation
import PDFKit
import PencilKit
import UIKit

/// Un PDF importé, dessinable depuis n'importe quel thread.
nonisolated final class PDFSource: @unchecked Sendable {
    private let document: CGPDFDocument
    private let lock = NSLock()

    init?(data: Data) {
        guard let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider)
        else { return nil }
        self.document = document
    }

    var pageCount: Int { document.numberOfPages }

    /// Taille affichée de la page (rotation comprise), en points PDF.
    func pageSize(_ index: Int) -> CGSize {
        lock.withLock {
            guard let page = document.page(at: index + 1) else { return CGSize(width: 595, height: 842) }
            return Self.displaySize(of: page)
        }
    }

    private static func displaySize(of page: CGPDFPage) -> CGSize {
        let box = page.getBoxRect(.cropBox)
        let rotation = ((page.rotationAngle % 360) + 360) % 360
        return rotation == 90 || rotation == 270 ? CGSize(width: box.height, height: box.width) : box.size
    }

    /// Dessine la page pour qu'elle remplisse `size` (contexte en repère UIKit).
    func draw(page index: Int, in ctx: CGContext, size: CGSize) {
        lock.withLock {
            guard let page = document.page(at: index + 1) else { return }
            let box = page.getBoxRect(.cropBox)
            let rotated = Self.displaySize(of: page)
            guard rotated.width > 0, rotated.height > 0 else { return }
            let rotation = ((page.rotationAngle % 360) + 360) % 360

            ctx.saveGState()
            ctx.translateBy(x: 0, y: size.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.scaleBy(x: size.width / rotated.width, y: size.height / rotated.height)
            switch rotation {
            case 90:
                ctx.translateBy(x: 0, y: rotated.height)
                ctx.rotate(by: -.pi / 2)
            case 180:
                ctx.translateBy(x: rotated.width, y: rotated.height)
                ctx.rotate(by: .pi)
            case 270:
                ctx.translateBy(x: rotated.width, y: 0)
                ctx.rotate(by: .pi / 2)
            default:
                break
            }
            ctx.translateBy(x: -box.minX, y: -box.minY)
            ctx.clip(to: box)
            ctx.interpolationQuality = .high
            ctx.setRenderingIntent(.defaultIntent)
            ctx.drawPDFPage(page)
            ctx.restoreGState()
        }
    }
}

/// Préparation d'un PDF avant import.
nonisolated enum PDFImport {
    struct Result: Sendable {
        let pages: [NotePage]
        let text: String
    }

    /// Pages de note correspondant à toutes les pages d'un PDF (document `documentIndex`).
    static func pages(for data: Data, documentIndex: Int) -> Result? {
        guard let source = PDFSource(data: data), source.pageCount > 0 else { return nil }
        let pages = (0..<source.pageCount).map { index -> NotePage in
            let size = source.pageSize(index)
            let height = size.width > 0 ? NoteLayout.pageWidth * size.height / size.width : NoteLayout.a4Height
            return NotePage(pdfDocument: documentIndex, pdfPage: index, height: height)
        }
        let text = PDFDocument(data: data)?.string ?? ""
        return Result(pages: pages, text: text)
    }
}

/// Rendu hors écran d'une note : miniatures, captures et export PDF.
nonisolated struct NoteRenderer {
    let file: NoteFile
    let drawing: PKDrawing
    let layout: NoteLayout
    private let sources: [PDFSource?]
    private let images: [(frame: CGRect, image: UIImage)]

    init(file: NoteFile) {
        self.init(file: file, drawing: (try? PKDrawing(data: file.drawing)) ?? PKDrawing())
    }

    init(file: NoteFile, drawing: PKDrawing, sources: [PDFSource?]? = nil) {
        self.file = file
        self.drawing = drawing
        layout = NoteLayout(pages: file.pages)
        self.sources = sources ?? file.documents.map { PDFSource(data: $0) }
        images = file.images.compactMap { item in
            UIImage(data: item.data).map { (item.frame, $0) }
        }
    }

    /// Dessine le fond (papier ou PDF) d'une page, en coordonnées locales à la page.
    func drawBackground(page index: Int, in ctx: CGContext) {
        let page = file.pages[index]
        let size = layout.frames[index].size
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))
        if let doc = page.pdfDocument, let pdfPage = page.pdfPage,
           sources.indices.contains(doc), let source = sources[doc] {
            source.draw(page: pdfPage, in: ctx, size: size)
        } else {
            PaperRenderer.draw(file.paper, in: ctx, rect: CGRect(origin: .zero, size: size), pageSize: size)
        }
    }

    /// Dessine une zone de la note (coordonnées de la note) : bureau, pages, images et encre.
    func draw(rect: CGRect, in ctx: CGContext, inkScale: CGFloat, includeDesk: Bool = true) {
        ctx.saveGState()
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        if includeDesk {
            ctx.setFillColor(UIColor(white: 0.88, alpha: 1).cgColor)
            ctx.fill(rect)
        }
        for index in layout.pages(intersecting: rect) {
            let frame = layout.frames[index]
            ctx.saveGState()
            ctx.clip(to: frame)
            ctx.translateBy(x: frame.minX, y: frame.minY)
            drawBackground(page: index, in: ctx)
            ctx.restoreGState()
        }
        for item in images where item.frame.intersects(rect) {
            UIGraphicsPushContext(ctx)
            item.image.draw(in: item.frame)
            UIGraphicsPopContext()
        }
        let ink = Self.inkImage(drawing, rect: rect, scale: inkScale)
        UIGraphicsPushContext(ctx)
        ink.draw(in: rect)
        UIGraphicsPopContext()
        ctx.restoreGState()
    }

    /// Image d'une zone de la note (toujours en mode clair : papier blanc,
    /// encre jamais inversée).
    func image(of rect: CGRect, scale: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat(for: Self.lightTraits)
        format.scale = scale
        format.opaque = true
        var image = UIImage()
        Self.lightTraits.performAsCurrent {
            image = UIGraphicsImageRenderer(size: rect.size, format: format).image { context in
                draw(rect: rect, in: context.cgContext, inkScale: scale)
            }
        }
        return image
    }

    static var lightTraits: UITraitCollection { UITraitCollection(userInterfaceStyle: .light) }

    /// L'encre seule ; rendue en mode clair pour que le noir reste noir.
    static func inkImage(_ drawing: PKDrawing, rect: CGRect, scale: CGFloat) -> UIImage {
        var ink = UIImage()
        lightTraits.performAsCurrent {
            ink = drawing.image(from: rect, scale: scale)
        }
        return ink
    }

    /// Écrit chaque page de la note dans un PDF au format A4.
    func writePages(to context: UIGraphicsPDFRendererContext) {
        Self.lightTraits.performAsCurrent { writeLightPages(to: context) }
    }

    private func writeLightPages(to context: UIGraphicsPDFRendererContext) {
        let a4Width: CGFloat = 595.28
        let factor = a4Width / NoteLayout.pageWidth
        for (index, frame) in layout.frames.enumerated() {
            let bounds = CGRect(x: 0, y: 0, width: a4Width, height: frame.height * factor)
            context.beginPage(withBounds: bounds, pageInfo: [:])
            let ctx = context.cgContext
            ctx.saveGState()
            ctx.scaleBy(x: factor, y: factor)
            // Fond vectoriel (le PDF d'origine reste net), puis images et encre.
            drawBackground(page: index, in: ctx)
            ctx.translateBy(x: -frame.minX, y: -frame.minY)
            ctx.clip(to: frame)
            for item in images where item.frame.intersects(frame) {
                UIGraphicsPushContext(ctx)
                item.image.draw(in: item.frame)
                UIGraphicsPopContext()
            }
            let ink = Self.inkImage(drawing, rect: frame, scale: 3)
            UIGraphicsPushContext(ctx)
            ink.draw(in: frame)
            UIGraphicsPopContext()
            ctx.restoreGState()
        }
    }
}

/// Export de notes en PDF.
nonisolated enum NoteExporter {
    /// Crée un PDF (dans le dossier temporaire) à partir d'une ou plusieurs notes.
    @concurrent
    static func exportPDF(of urls: [URL], title: String) async throws -> URL {
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: title, kCGPDFContextCreator as String: "Super Note"]
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595.28, height: 841.89), format: format)
        let data = renderer.pdfData { context in
            for url in urls {
                guard let file = try? NoteFile.load(from: url) else { continue }
                NoteRenderer(file: file).writePages(to: context)
            }
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safeTitle = title.replacingOccurrences(of: "/", with: "-")
        let output = folder.appending(path: "\(safeTitle).pdf")
        try data.write(to: output)
        return output
    }
}

/// Génère (hors du thread principal) et met en cache les miniatures des notes.
nonisolated enum Thumbnailer {
    nonisolated(unsafe) private static let cache = NSCache<NSString, UIImage>()

    /// Proportions de la miniature (format A4).
    static let aspectRatio = NoteLayout.a4Height / NoteLayout.pageWidth

    @concurrent
    static func thumbnail(for url: URL, modified: Date, width: CGFloat, displayScale: CGFloat) async -> UIImage? {
        let key = "\(url.path(percentEncoded: false))|\(modified.timeIntervalSince1970)|\(width)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let file = try? NoteFile.load(from: url) else { return nil }
        let renderer = NoteRenderer(file: file)
        let first = renderer.layout.frames.first ?? CGRect(x: 0, y: 0, width: NoteLayout.pageWidth, height: NoteLayout.a4Height)
        let rect = CGRect(x: 0, y: first.minY, width: NoteLayout.pageWidth, height: NoteLayout.pageWidth * aspectRatio)
        let scale = width / NoteLayout.pageWidth * displayScale
        let image = renderer.image(of: rect, scale: scale)
        cache.setObject(image, forKey: key)
        return image
    }
}
