import SwiftUI
import UIKit
import VisionKit

/// Scanner de documents de VisionKit (caméra, détection des bords) ; les
/// pages numérisées sont assemblées en un PDF.
struct DocumentScannerView: UIViewControllerRepresentable {
    /// Faux sur simulateur et sur les appareils sans caméra.
    static var isSupported: Bool { VNDocumentCameraViewController.isSupported }

    /// Appelé avec le PDF produit, ou nil si l'utilisateur annule.
    var onFinish: (Result<Data, Error>?) -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let onFinish: (Result<Data, Error>?) -> Void

        init(onFinish: @escaping (Result<Data, Error>?) -> Void) {
            self.onFinish = onFinish
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            let images = (0..<scan.pageCount).map { scan.imageOfPage(at: $0) }
            onFinish(.success(ScannedPDF.make(from: images)))
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            onFinish(nil)
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            onFinish(.failure(error))
        }
    }
}

/// Assemble des pages numérisées en un PDF léger (JPEG, largeur A4).
enum ScannedPDF {
    private static let pageWidth: CGFloat = 595
    private static let maxPixels: CGFloat = 2200

    static func make(from images: [UIImage]) -> Data {
        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, .zero, nil)
        for image in images {
            guard image.size.width > 0, image.size.height > 0 else { continue }
            let pageSize = CGSize(width: pageWidth, height: pageWidth * image.size.height / image.size.width)
            UIGraphicsBeginPDFPageWithInfo(CGRect(origin: .zero, size: pageSize), nil)
            // Image JPEG passée telle quelle au PDF (pas de réencodage sans perte).
            if let jpeg = compressed(image).jpegData(compressionQuality: 0.7),
               let provider = CGDataProvider(data: jpeg as CFData),
               let cgImage = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
               let context = UIGraphicsGetCurrentContext() {
                context.saveGState()
                context.translateBy(x: 0, y: pageSize.height)
                context.scaleBy(x: 1, y: -1)
                context.draw(cgImage, in: CGRect(origin: .zero, size: pageSize))
                context.restoreGState()
            } else {
                image.draw(in: CGRect(origin: .zero, size: pageSize))
            }
        }
        UIGraphicsEndPDFContext()
        return data as Data
    }

    /// Réduit les numérisations très grandes (inutile au-delà de ~250 dpi en A4).
    private static func compressed(_ image: UIImage) -> UIImage {
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let factor = min(1, maxPixels / max(pixels.width, pixels.height))
        // Redessiner applique aussi l'orientation (ignorée par le JPEG du PDF).
        guard factor < 1 || image.imageOrientation != .up else { return image }
        let size = CGSize(width: pixels.width * factor, height: pixels.height * factor)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
