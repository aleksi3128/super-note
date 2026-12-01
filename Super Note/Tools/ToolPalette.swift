import Observation
import PencilKit
import SwiftUI

struct RGBAColor: Codable, Hashable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double = 1

    init(_ red: Double, _ green: Double, _ blue: Double, _ alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    init(_ color: UIColor) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        func clamp(_ v: CGFloat) -> Double { Double(min(max(v, 0), 1)) }
        self.init(clamp(r), clamp(g), clamp(b), clamp(a))
    }

    var uiColor: UIColor { UIColor(red: red, green: green, blue: blue, alpha: alpha) }
    var color: Color { Color(uiColor) }

    /// Code couleur « #RRGGBB ».
    var hex: String {
        String(format: "#%02X%02X%02X", Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
    }

    init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if text.hasPrefix("#") { text.removeFirst() }
        if text.count == 3 { text = text.map { "\($0)\($0)" }.joined() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
    }

    func isClose(to other: RGBAColor) -> Bool {
        abs(red - other.red) < 0.01 && abs(green - other.green) < 0.01 && abs(blue - other.blue) < 0.01
    }

    static var penSwatches: [RGBAColor] { FlatUI.penColors.map(\.rgba) }
    static var highlighterSwatches: [RGBAColor] { FlatUI.highlighterColors.map(\.rgba) }
}

enum InkKind: String, Codable, CaseIterable, Identifiable {
    case pen, monoline, fountainPen, pencil, marker

    var id: String { rawValue }

    /// Un seul type de stylo : la monoline (épaisseur constante).
    static let penKinds: [InkKind] = [.monoline]

    var title: String {
        switch self {
        case .pen: "Stylo"
        case .monoline: "Monoline"
        case .fountainPen: "Plume"
        case .pencil: "Crayon"
        case .marker: "Surligneur"
        }
    }

    var inkType: PKInkingTool.InkType {
        switch self {
        case .pen: .pen
        case .monoline: .monoline
        case .fountainPen: .fountainPen
        case .pencil: .pencil
        case .marker: .marker
        }
    }

    /// Épaisseurs possibles, en points (1 mm ≈ 4 pt sur une page A4).
    var widthRange: ClosedRange<CGFloat> {
        switch self {
        // Limites de la monoline PencilKit (largeur d'outil 0,5…4).
        case .monoline: 0.8...16
        default: inkType.validWidthRange
        }
    }

    /// Tailles proposées, en millimètres.
    var presetMillimeters: [Double] {
        let values: [Double] = self == .marker ? [3, 4, 5, 6, 8] : [0.3, 0.5, 0.7, 1, 1.5, 2]
        return values.filter { widthRange.contains(CGFloat($0) * NoteLayout.pointsPerMillimeter) }
    }
}

extension CGFloat {
    var millimeters: Double { Double(self / NoteLayout.pointsPerMillimeter) }
}

extension Double {
    var points: CGFloat { CGFloat(self) * NoteLayout.pointsPerMillimeter }
}

/// Correspondance entre l'épaisseur d'un trait monoline et PencilKit.
/// Fixe : l'aperçu pendant le tracé et le trait final ont la même épaisseur.
enum MonolineMetrics {
    /// Taille de point PencilKit pour une épaisseur donnée (épaisseur = 2 × (taille − 2)).
    static func pointSize(forThickness thickness: CGFloat) -> CGFloat {
        thickness / 2 + 2
    }

    /// Taille de point que PencilKit donne aux traits monoline d'une largeur
    /// d'outil (mesuré sur iPad : largeur 0,75 → taille 2,75, soit une
    /// épaisseur tracée de 2 × largeur).
    static func livePointSize(forToolWidth width: CGFloat) -> CGFloat {
        width + 2
    }

    /// Largeur d'outil PencilKit (0,5…4) pour une épaisseur choisie : 0,3 mm
    /// donne le trait le plus fin possible, chaque palier épaissit nettement.
    static func toolWidth(forThickness thickness: CGFloat) -> CGFloat {
        let range = PKInkingTool.InkType.monoline.validWidthRange
        let millimeters = thickness / NoteLayout.pointsPerMillimeter
        let width = range.lowerBound + (millimeters - 0.3) * 1.25
        return Swift.min(Swift.max(width, range.lowerBound), range.upperBound)
    }
}

struct PenConfig: Codable, Hashable, Identifiable {
    var id = UUID()
    var kind: InkKind
    var color: RGBAColor
    var width: CGFloat

    /// Épaisseur en points, ramenée dans les limites de l'encre.
    var clampedWidth: CGFloat {
        let range = kind.widthRange
        return min(max(width, range.lowerBound), range.upperBound)
    }

    var tool: PKInkingTool {
        if kind == .monoline {
            return PKInkingTool(.monoline, color: color.uiColor, width: MonolineMetrics.toolWidth(forThickness: clampedWidth))
        }
        return PKInkingTool(kind.inkType, color: color.uiColor, width: clampedWidth)
    }

    /// Monoline : chaque trait est rendu d'épaisseur constante, quelle que
    /// soit l'inclinaison ou la pression du crayon.
    var evensWidth: Bool { kind == .monoline }
}

struct EraserConfig: Codable, Hashable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case vector, bitmap
        var id: String { rawValue }
        var title: String { self == .vector ? "Objet" : "Pixel" }
    }

    var kind: Kind = .vector
    var width: CGFloat = 4.0.points

    /// Plage de PencilKit, sauf si elle est vide : certaines versions d'iOS
    /// renvoient 0…0 alors que la gomme accepte bien une largeur, ce qui
    /// faisait disparaître toutes les tailles proposées.
    static var widthRange: ClosedRange<CGFloat> {
        let range = PKEraserTool.EraserType.bitmap.validWidthRange
        return range.upperBound > range.lowerBound ? range : 2...80
    }

    static var presetMillimeters: [Double] {
        [1, 2, 4, 6, 10, 15].filter { widthRange.contains($0.points) }
    }

    var tool: PKEraserTool {
        switch kind {
        case .vector: PKEraserTool(.vector)
        case .bitmap: PKEraserTool(.bitmap, width: width)
        }
    }
}

enum ToolSelection: Hashable {
    case pen(Int)
    case highlighter(Int)
    case eraser
    case lasso
    case laser
    case screenshot

    /// Outils qui « écrivent » : on y revient après la gomme ou une capture.
    var isDrawingTool: Bool {
        switch self {
        case .pen, .highlighter, .lasso: true
        case .eraser, .laser, .screenshot: false
        }
    }
}

/// Un jeu de couleurs enregistré (par exemple une par matière).
struct ColorSet: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var pens: [RGBAColor]
    var highlighters: [RGBAColor]
}

/// La trousse : 5 stylos, 4 surligneurs et la gomme, sauvegardés entre les sessions.
@Observable
final class ToolPalette {
    var pens: [PenConfig] {
        didSet {
            noteNewColors(pens.map(\.color), previous: oldValue.map(\.color), slot: "p")
            save()
        }
    }
    var highlighters: [PenConfig] {
        didSet {
            noteNewColors(highlighters.map(\.color), previous: oldValue.map(\.color), slot: "h")
            save()
        }
    }
    var eraser: EraserConfig { didSet { save() } }
    /// Dernières couleurs choisies (la plus récente en premier).
    private(set) var recentColors: [RGBAColor] = [] { didSet { save() } }
    var colorSets: [ColorSet] = [] { didSet { save() } }

    private struct Stored: Codable {
        var pens: [PenConfig]
        var highlighters: [PenConfig]
        var eraser: EraserConfig
        var recentColors: [RGBAColor]?
        var colorSets: [ColorSet]?
    }

    private static let recentLimit = 12
    @ObservationIgnored private var isLoading = true
    /// Couleurs en attente d'entrer dans les récentes, par emplacement (« p0 »,
    /// « h2 »…) : pendant un glissé dans le spectre, seule la dernière compte.
    @ObservationIgnored private var pendingRecents: [String: RGBAColor] = [:]
    @ObservationIgnored private var recentTask: Task<Void, Never>?

    private static let storageKey = "toolPalette.v1"

    static let defaultPens: [PenConfig] = [
        PenConfig(kind: .monoline, color: FlatUI.ink.rgba, width: 0.5.points),
        PenConfig(kind: .monoline, color: FlatUI.belizeHole.rgba, width: 0.5.points),
        PenConfig(kind: .monoline, color: FlatUI.alizarin.rgba, width: 0.5.points),
        PenConfig(kind: .monoline, color: FlatUI.nephritis.rgba, width: 0.5.points),
        PenConfig(kind: .monoline, color: FlatUI.wisteria.rgba, width: 0.5.points),
    ]

    static let defaultHighlighters: [PenConfig] = [
        PenConfig(kind: .marker, color: FlatUI.sunFlower.rgba, width: 5.0.points),
        PenConfig(kind: .marker, color: FlatUI.emerald.rgba, width: 5.0.points),
        PenConfig(kind: .marker, color: FlatUI.alizarin.rgba, width: 5.0.points),
        PenConfig(kind: .marker, color: FlatUI.peterRiver.rgba, width: 5.0.points),
    ]

    /// Anciens réglages : tous les stylos deviennent des monolines.
    private static func migrated(pens: [PenConfig]) -> [PenConfig] {
        pens.map { pen in
            var pen = pen
            pen.kind = .monoline
            pen.width = min(max(pen.width, InkKind.monoline.widthRange.lowerBound), InkKind.monoline.widthRange.upperBound)
            return pen
        }
    }

    private static func migrated(highlighters: [PenConfig]) -> [PenConfig] {
        highlighters
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let stored = try? JSONDecoder().decode(Stored.self, from: data),
           stored.pens.count == 5, stored.highlighters.count == 4 {
            pens = Self.migrated(pens: stored.pens)
            highlighters = Self.migrated(highlighters: stored.highlighters)
            eraser = stored.eraser
            recentColors = stored.recentColors ?? []
            colorSets = stored.colorSets ?? []
        } else {
            pens = Self.defaultPens
            highlighters = Self.defaultHighlighters
            eraser = EraserConfig()
        }
        isLoading = false
    }

    /// Une couleur ne devient « récente » qu'une fois le choix posé (une
    /// seconde sans changement), pour ne pas noyer la liste de teintes
    /// intermédiaires.
    private func noteNewColors(_ colors: [RGBAColor], previous: [RGBAColor], slot: String) {
        guard !isLoading else { return }
        for (index, color) in colors.enumerated()
        where !(previous.indices.contains(index) && previous[index].isClose(to: color)) {
            pendingRecents["\(slot)\(index)"] = color
        }
        guard !pendingRecents.isEmpty else { return }
        recentTask?.cancel()
        recentTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.commitRecents()
        }
    }

    private func commitRecents() {
        for color in pendingRecents.values { addRecent(color) }
        pendingRecents = [:]
    }

    func addRecent(_ color: RGBAColor) {
        var list = recentColors.filter { !$0.isClose(to: color) }
        list.insert(color, at: 0)
        recentColors = Array(list.prefix(Self.recentLimit))
    }

    /// Enregistre les couleurs actuelles des stylos et surligneurs.
    func saveColorSet(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let set = ColorSet(name: trimmed, pens: pens.map(\.color), highlighters: highlighters.map(\.color))
        if let index = colorSets.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }) {
            colorSets[index] = ColorSet(id: colorSets[index].id, name: trimmed, pens: set.pens, highlighters: set.highlighters)
        } else {
            colorSets.append(set)
        }
    }

    /// Applique un jeu : seules les couleurs changent (types et épaisseurs restent).
    func apply(_ set: ColorSet) {
        var newPens = pens
        for index in newPens.indices where set.pens.indices.contains(index) {
            newPens[index].color = set.pens[index]
        }
        var newHighlighters = highlighters
        for index in newHighlighters.indices where set.highlighters.indices.contains(index) {
            newHighlighters[index].color = set.highlighters[index]
        }
        isLoading = true
        pens = newPens
        highlighters = newHighlighters
        isLoading = false
        save()
    }

    func deleteColorSet(_ set: ColorSet) {
        colorSets.removeAll { $0.id == set.id }
    }

    /// Remet les stylos, surligneurs et la gomme d'origine (les récentes et
    /// les jeux de couleurs restent).
    func resetToDefaults() {
        isLoading = true
        pens = Self.defaultPens
        highlighters = Self.defaultHighlighters
        eraser = EraserConfig()
        isLoading = false
        save()
    }

    private func save() {
        guard !isLoading else { return }
        let stored = Stored(pens: pens, highlighters: highlighters, eraser: eraser, recentColors: recentColors, colorSets: colorSets)
        if let data = try? JSONEncoder().encode(stored) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}

extension ToolPalette {
    /// Épaisseur lisible : « 0,5 mm ».
    static func widthText(_ width: CGFloat) -> String {
        "\(WidthPicker.format(width.millimeters)) mm"
    }

    /// Nom d'un outil pour VoiceOver : « Stylo noir, 0,5 mm », « Gomme objet »…
    func spokenName(for tool: ToolSelection) -> String {
        switch tool {
        case .pen(let index) where pens.indices.contains(index):
            let pen = pens[index]
            return "Stylo \(FlatUI.spokenName(of: pen.color, in: FlatUI.penColors)), \(Self.widthText(pen.width))"
        case .highlighter(let index) where highlighters.indices.contains(index):
            let marker = highlighters[index]
            return "Surligneur \(FlatUI.spokenName(of: marker.color, in: FlatUI.highlighterColors)), \(Self.widthText(marker.width))"
        case .pen: return "Stylo"
        case .highlighter: return "Surligneur"
        case .eraser: return eraser.kind == .vector ? "Gomme objet" : "Gomme pixel, \(Self.widthText(eraser.width))"
        case .lasso: return "Lasso"
        case .laser: return "Pointeur laser"
        case .screenshot: return "Capture d'écran"
        }
    }
}
