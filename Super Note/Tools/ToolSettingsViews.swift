import SwiftUI

/// Réglage d'un stylo ou d'un surligneur : l'épaisseur et la palette d'iOS.
struct PenSettingsView: View {
    @Binding var config: PenConfig
    let isHighlighter: Bool
    /// Zoom de la note (gardé pour la barre d'outils).
    var zoomScale: CGFloat = 1

    var body: some View {
        VStack(spacing: 8) {
            WidthPicker(
                width: $config.width,
                presets: config.kind.presetMillimeters,
                color: config.color.color.opacity(isHighlighter ? 0.6 : 1)
            )

            // Palette d'iOS : grille, spectre, curseurs, pipette, favoris et opacité.
            SystemColorPicker(color: $config.color)
                .compactPicker()
        }
        .padding(8)
        .fixedSize()
    }
}

struct EraserSettingsView: View {
    @Binding var config: EraserConfig

    var body: some View {
        VStack(spacing: 16) {
            Picker("Gomme", selection: $config.kind) {
                ForEach(EraserConfig.Kind.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            .pickerStyle(.segmented)

            // Toujours présente (grisée en mode Objet) : un popover ne
            // s'agrandit pas de façon fiable quand son contenu change.
            WidthPicker(width: $config.width, presets: EraserConfig.presetMillimeters, color: .secondary)
                .disabled(config.kind == .vector)
                .opacity(config.kind == .vector ? 0.35 : 1)
                .accessibilityHint(config.kind == .vector ? "Disponible avec la gomme pixel" : "")
        }
        .padding(16)
        .fixedSize()
    }
}

/// Épaisseurs proposées (en millimètres) : un point de la bonne taille et sa valeur.
struct WidthPicker: View {
    @Binding var width: CGFloat
    let presets: [Double]
    let color: Color

    private var millimeters: Double { width.millimeters }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(presets, id: \.self) { value in
                let isSelected = abs(millimeters - value) < 0.05
                Button {
                    width = value.points
                } label: {
                    VStack(spacing: 3) {
                        // Liseré : un point noir reste visible en mode sombre.
                        Circle()
                            .fill(color)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
                            .frame(width: dotSize(value), height: dotSize(value))
                            .frame(height: 22)
                        Text(Self.format(value))
                            .font(.caption2.weight(isSelected ? .bold : .regular))
                            .monospacedDigit()
                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    }
                    .frame(width: 46, height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(Self.format(value)) \(value >= 2 ? "millimètres" : "millimètre")")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private func dotSize(_ value: Double) -> CGFloat {
        let largest = presets.max() ?? 1
        return 4 + 16 * CGFloat(value / largest)
    }

    static func format(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "fr_FR")))
    }
}

/// Aperçu d'un trait avec les réglages courants, sur une feuille blanche
/// (la feuille reste blanche en mode sombre).
struct StrokePreview: View {
    let config: PenConfig
    let isHighlighter: Bool
    var scale: CGFloat = 1

    var body: some View {
        Canvas { context, size in
            var path = Path()
            path.move(to: CGPoint(x: 20, y: size.height * 0.62))
            path.addCurve(
                to: CGPoint(x: size.width - 20, y: size.height * 0.38),
                control1: CGPoint(x: size.width * 0.35, y: -size.height * 0.15),
                control2: CGPoint(x: size.width * 0.65, y: size.height * 1.15)
            )
            context.stroke(
                path,
                with: .color(config.color.color.opacity(isHighlighter ? 0.55 : 1)),
                style: StrokeStyle(
                    lineWidth: max(0.5, config.clampedWidth * scale * (isHighlighter ? 0.9 : 1)),
                    lineCap: isHighlighter ? .butt : .round,
                    lineJoin: .round
                )
            )
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.black.opacity(0.08)))
    }
}
