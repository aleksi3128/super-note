import SwiftUI

/// Palette Flat UI (flatuicolors.com, palette d'origine), utilisée dans toute l'app.
enum FlatUI {
    struct Swatch: Hashable, Identifiable {
        let name: String
        let hex: UInt32

        var id: String { name }
        var rgba: RGBAColor {
            RGBAColor(Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
        }
        var color: Color { rgba.color }
        var uiColor: UIColor { rgba.uiColor }
    }

    static let turquoise = Swatch(name: "Turquoise", hex: 0x1ABC9C)
    static let greenSea = Swatch(name: "Vert d'eau", hex: 0x16A085)
    static let emerald = Swatch(name: "Émeraude", hex: 0x2ECC71)
    static let nephritis = Swatch(name: "Vert", hex: 0x27AE60)
    static let peterRiver = Swatch(name: "Bleu ciel", hex: 0x3498DB)
    static let belizeHole = Swatch(name: "Bleu", hex: 0x2980B9)
    static let amethyst = Swatch(name: "Améthyste", hex: 0x9B59B6)
    static let wisteria = Swatch(name: "Violet", hex: 0x8E44AD)
    static let wetAsphalt = Swatch(name: "Ardoise", hex: 0x34495E)
    static let midnightBlue = Swatch(name: "Bleu nuit", hex: 0x2C3E50)
    static let sunFlower = Swatch(name: "Jaune", hex: 0xF1C40F)
    static let orange = Swatch(name: "Orange", hex: 0xF39C12)
    static let carrot = Swatch(name: "Carotte", hex: 0xE67E22)
    static let pumpkin = Swatch(name: "Citrouille", hex: 0xD35400)
    static let alizarin = Swatch(name: "Rouge", hex: 0xE74C3C)
    static let pomegranate = Swatch(name: "Grenat", hex: 0xC0392B)
    static let clouds = Swatch(name: "Nuage", hex: 0xECF0F1)
    static let silver = Swatch(name: "Argent", hex: 0xBDC3C7)
    static let concrete = Swatch(name: "Béton", hex: 0x95A5A6)
    static let asbestos = Swatch(name: "Gris", hex: 0x7F8C8D)
    /// Pas dans Flat UI, mais indispensable pour écrire.
    static let ink = Swatch(name: "Noir", hex: 0x1E1E1E)

    /// Couleurs des stylos, par teinte : la claire en haut, la foncée en bas.
    static let penColumns: [(light: Swatch, dark: Swatch)] = [
        (asbestos, ink),
        (wetAsphalt, midnightBlue),
        (peterRiver, belizeHole),
        (turquoise, greenSea),
        (emerald, nephritis),
        (sunFlower, orange),
        (carrot, pumpkin),
        (alizarin, pomegranate),
        (amethyst, wisteria),
    ]

    static var penColors: [Swatch] { penColumns.flatMap { [$0.light, $0.dark] } }

    /// Couleurs vives qui restent lisibles sous le texte.
    static let highlighterColors: [Swatch] = [sunFlower, orange, carrot, alizarin, amethyst, peterRiver, turquoise, emerald]

    /// La couleur de la liste la plus proche (pour convertir d'anciens réglages).
    static func nearest(to color: RGBAColor, in swatches: [Swatch]) -> Swatch {
        swatches.min { a, b in distance(a.rgba, color) < distance(b.rgba, color) } ?? ink
    }

    /// Nom de la couleur la plus proche, en minuscules (« bleu ciel »), pour VoiceOver.
    static func spokenName(of color: RGBAColor, in swatches: [Swatch]) -> String {
        nearest(to: color, in: swatches).name.lowercased(with: Locale(identifier: "fr_FR"))
    }

    private static func distance(_ a: RGBAColor, _ b: RGBAColor) -> Double {
        let dr = a.red - b.red, dg = a.green - b.green, db = a.blue - b.blue
        return dr * dr + dg * dg + db * db
    }
}

/// Le sélecteur de couleurs d'iOS (grille, spectre, curseurs, favoris et
/// opacité).
struct SystemColorPicker: UIViewControllerRepresentable {
    @Binding var color: RGBAColor
    var supportsAlpha = true

    func makeCoordinator() -> Coordinator { Coordinator(color: $color) }

    func makeUIViewController(context: Context) -> UIColorPickerViewController {
        let picker = UIColorPickerViewController()
        picker.supportsAlpha = supportsAlpha
        picker.selectedColor = color.uiColor
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIColorPickerViewController, context: Context) {
        context.coordinator.color = $color
        let shown = RGBAColor(picker.selectedColor)
        if !shown.isClose(to: color) || abs(shown.alpha - color.alpha) > 0.01 {
            picker.selectedColor = color.uiColor
        }
    }

    final class Coordinator: NSObject, UIColorPickerViewControllerDelegate {
        var color: Binding<RGBAColor>

        init(color: Binding<RGBAColor>) {
            self.color = color
        }

        func colorPickerViewController(_ picker: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) {
            self.color.wrappedValue = RGBAColor(color)
        }
    }
}

extension SystemColorPicker {
    /// Le sélecteur d'iOS ne se met pas en page en dessous d'environ 360 points :
    /// on le laisse à sa taille et on le réduit à l'affichage.
    func compactPicker() -> some View {
        let scale: CGFloat = 0.85
        let size = CGSize(width: 360, height: 600)
        return frame(width: size.width, height: size.height)
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: size.width * scale, height: size.height * scale, alignment: .topLeading)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
