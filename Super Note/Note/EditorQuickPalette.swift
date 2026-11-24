import SwiftUI

/// Palette rapide affichée près du crayon (geste « palette » de l'Apple Pencil,
/// pression de l'Apple Pencil Pro) : stylos, surligneurs, gomme et lasso en un
/// toucher, et l'accès aux réglages complets de l'outil. Se ferme dès qu'on
/// écrit, qu'on choisit un outil ou qu'on appuie sur Échap.
struct EditorQuickPalette: View {
    let workspace: EditorWorkspace
    /// Position du crayon dans le volet, si elle est connue.
    let anchor: CGPoint?

    @Environment(ToolPalette.self) private var palette
    @State private var size = CGSize(width: 520, height: 56)
    @ScaledMetric(relativeTo: .body) private var cell: CGFloat = 44

    var body: some View {
        GeometryReader { geometry in
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    pens
                    divider
                    highlighters
                    divider
                    tools
                }
                VStack(spacing: 0) {
                    HStack(spacing: 0) { pens }
                    HStack(spacing: 0) {
                        highlighters
                        divider
                        tools
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .glassEffect(.regular, in: .rect(cornerRadius: cell / 2 + 6))
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .frame(maxWidth: max(geometry.size.width - 16, 0))
            .position(position(in: geometry.size))
        }
        .onEscape { workspace.quickPalette = nil }
        .sensoryFeedback(.selection, trigger: workspace.selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Palette rapide")
    }

    // MARK: - Contenu

    @ViewBuilder private var pens: some View {
        ForEach(palette.pens.indices, id: \.self) { index in
            colorButton(.pen(index), color: palette.pens[index].color.color, label: "Stylo \(index + 1)")
        }
    }

    @ViewBuilder private var highlighters: some View {
        ForEach(palette.highlighters.indices, id: \.self) { index in
            colorButton(.highlighter(index), color: palette.highlighters[index].color.color.opacity(0.7), label: "Surligneur \(index + 1)", isWide: true)
        }
    }

    @ViewBuilder private var tools: some View {
        symbolButton(.eraser, symbol: "eraser", label: "Gomme")
        symbolButton(.lasso, symbol: "lasso", label: "Lasso")
        if hasSettings {
            Button {
                workspace.openToolSettings()
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .frame(width: cell, height: cell)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Réglages de l'outil")
        }
    }

    private var divider: some View {
        Capsule()
            .fill(Color(uiColor: .separator))
            .frame(width: 1, height: cell * 0.55)
            .padding(.horizontal, 4)
    }

    private var hasSettings: Bool {
        switch workspace.selection {
        case .pen, .highlighter, .eraser: true
        default: false
        }
    }

    private func colorButton(_ tool: ToolSelection, color: Color, label: String, isWide: Bool = false) -> some View {
        let isSelected = workspace.selection == tool
        return Button {
            choose(tool)
        } label: {
            ZStack {
                if isSelected {
                    Circle()
                        .strokeBorder(Color.accentColor, lineWidth: 2.5)
                        .frame(width: cell * 0.7, height: cell * 0.7)
                }
                RoundedRectangle(cornerRadius: isWide ? 4 : cell, style: .continuous)
                    .fill(color)
                    .overlay(
                        RoundedRectangle(cornerRadius: isWide ? 4 : cell, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5)
                    )
                    .frame(width: cell * (isWide ? 0.48 : 0.42), height: cell * (isWide ? 0.3 : 0.42))
            }
            .frame(width: cell, height: cell)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func symbolButton(_ tool: ToolSelection, symbol: String, label: String) -> some View {
        let isSelected = workspace.selection == tool
        return Button {
            choose(tool)
        } label: {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(isSelected ? Color.accentColor : .primary)
                .frame(width: cell * 0.8, height: cell * 0.8)
                .background(Circle().fill(isSelected ? Color.accentColor.opacity(0.16) : .clear))
                .frame(width: cell, height: cell)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func choose(_ tool: ToolSelection) {
        workspace.selection = tool
        withAnimation(.snappy(duration: 0.2)) { workspace.quickPalette = nil }
    }

    // MARK: - Position

    /// Au-dessus du crayon (dessous s'il n'y a pas la place), sans sortir du
    /// volet ; en haut au centre si la position du crayon est inconnue.
    private func position(in container: CGSize) -> CGPoint {
        let margin: CGFloat = 8
        let halfW = size.width / 2, halfH = size.height / 2
        var point: CGPoint
        if let anchor {
            point = CGPoint(x: anchor.x, y: anchor.y - 36 - halfH)
            if point.y - halfH < margin { point.y = anchor.y + 36 + halfH }
        } else {
            point = CGPoint(x: container.width / 2, y: 90 + halfH)
        }
        point.x = min(max(point.x, halfW + margin), max(halfW + margin, container.width - halfW - margin))
        point.y = min(max(point.y, halfH + margin), max(halfH + margin, container.height - halfH - margin))
        return point
    }
}
