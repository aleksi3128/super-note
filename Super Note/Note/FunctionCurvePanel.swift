import SwiftUI

/// Courbe de fonction sélectionnée : elle est surlignée, ses extrémités se
/// tirent pour l'allonger ou la raccourcir, et un panneau donne son équation,
/// son type et ses paramètres. Toucher ailleurs termine.
struct FunctionCurveOverlay: View {
    let model: NoteEditorModel

    private enum End { case start, end }

    /// Plages des curseurs, figées pendant la modification (sinon elles
    /// suivraient la valeur et le curseur ne bougerait jamais).
    @State private var ranges: [FunctionCurve.Parameter: ClosedRange<Double>] = [:]
    @State private var rangeKey = ""
    @State private var draggedEnd: End?

    var body: some View {
        if let selection = model.curveSelection {
            let curve = selection.curve
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture { model.deselectCurve() }

                Path { path in
                    path.addLines(curve.points(spacing: 3).map { model.viewPoint(ofCurvePoint: $0, transform: selection.transform) })
                }
                .stroke(Color.accentColor.opacity(0.35), style: StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round))
                .allowsHitTesting(false)

                handle(.start, selection: selection)
                handle(.end, selection: selection)
            }
            .coordinateSpace(.named("curve"))
            .overlay(alignment: .bottom) {
                panel(curve)
                    .padding(.horizontal, 16)
                    .padding(.bottom, NoteEditorView.toolbarClearance + 28)
            }
            .onAppear { refreshRanges(curve, strokeIndex: selection.strokeIndex) }
            .onChange(of: "\(selection.strokeIndex)-\(curve.family.rawValue)") { _, _ in
                refreshRanges(curve, strokeIndex: selection.strokeIndex)
            }
        }
    }

    // MARK: - Extrémités

    @ViewBuilder
    private func handle(_ end: End, selection: NoteEditorModel.CurveSelection) -> some View {
        let curve = selection.curve
        let u = end == .start ? curve.start : curve.end
        if let v = curve.value(u) {
            let point = model.viewPoint(ofCurvePoint: curve.location(u: u, v: v), transform: selection.transform)
            Circle()
                .fill(.white)
                .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 2.5))
                .frame(width: 24, height: 24)
                .scaleEffect(draggedEnd == end ? 1.25 : 1)
                .contentShape(Circle().inset(by: -12))
                .gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .named("curve"))
                        .onChanged { value in
                            if draggedEnd == nil {
                                draggedEnd = end
                                model.beginCurveEdit()
                            }
                            moveEnd(end, toViewPoint: value.location)
                        }
                        .onEnded { _ in
                            draggedEnd = nil
                            model.endCurveEdit()
                        }
                )
                .offset(x: point.x - 12, y: point.y - 12)
                .accessibilityLabel(end == .start ? "Début de la courbe" : "Fin de la courbe")
                .accessibilityHint("Faites glisser pour allonger ou raccourcir la courbe.")
        }
    }

    /// L'extrémité suit le doigt le long de l'axe de la fonction, sans
    /// franchir l'asymptote (logarithme, hyperbole) ni l'autre extrémité.
    private func moveEnd(_ end: End, toViewPoint point: CGPoint) {
        guard var curve = model.curveSelection?.curve, var u = model.curveAbscissa(atViewPoint: point) else { return }
        let other = end == .start ? curve.end : curve.start
        let current = end == .start ? curve.start : curve.end
        u = min(max(u, -40), 40)
        if curve.family == .logarithm || curve.family == .hyperbola {
            let side: Double = current > 0 ? 1 : -1
            u = side * max(u * side, 0.05)
        }
        // Garder le sens du tracé et au moins 3 mm de courbe.
        let direction: Double = current > other ? 1 : -1
        if (u - other) * direction < 0.3 { u = other + 0.3 * direction }
        if end == .start { curve.start = u } else { curve.end = u }
        model.setSelectedCurve(curve)
    }

    // MARK: - Panneau

    private func panel(_ curve: FunctionCurve) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(FunctionCurve.Family.allCases, id: \.self) { family in
                        Button {
                            model.changeSelectedCurveFamily(family)
                        } label: {
                            if family == curve.family {
                                Label(family.title, systemImage: "checkmark")
                            } else {
                                Text(family.title)
                            }
                        }
                        .disabled(!model.canChangeSelectedCurve(to: family))
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(curve.title).font(.headline)
                        Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold))
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .tint(.primary)
                .accessibilityLabel("Type de courbe : \(curve.title)")

                Spacer(minLength: 8)

                iconButton("Symétrie", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down") {
                    var flipped = curve
                    flipped.flip()
                    model.setSelectedCurve(flipped)
                }
                iconButton("Supprimer", systemImage: "trash", tint: .red) { model.deleteSelectedCurve() }
                iconButton("Terminé", systemImage: "checkmark") { model.deselectCurve() }
            }

            Text(curve.equation)
                .font(.system(.title3, design: .serif))
                .textSelection(.enabled)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text("Repère de la courbe · 1 unité = 1 cm")
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(curve.parameters) { parameter in
                parameterRow(parameter, curve: curve)
            }
        }
        .padding(16)
        .frame(maxWidth: 460)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        // Le panneau garde ses touchers (le fond, lui, termine la modification).
        .contentShape(Rectangle())
        .onTapGesture {}
    }

    private func parameterRow(_ parameter: FunctionCurve.Parameter, curve: FunctionCurve) -> some View {
        let range = ranges[parameter] ?? curve.range(of: parameter)
        let logarithmic = curve.isLogarithmic(parameter)
        let position = Binding<Double>(
            get: {
                let value = min(max(curve[parameter], range.lowerBound), range.upperBound)
                guard range.upperBound > range.lowerBound else { return 0 }
                return logarithmic
                    ? log(value / range.lowerBound) / log(range.upperBound / range.lowerBound)
                    : (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            },
            set: { t in
                let value = logarithmic
                    ? range.lowerBound * pow(range.upperBound / range.lowerBound, t)
                    : range.lowerBound + t * (range.upperBound - range.lowerBound)
                guard var updated = model.curveSelection?.curve else { return }
                updated[parameter] = FunctionCurve.snapped(value, for: parameter)
                model.setSelectedCurve(updated)
            }
        )
        return HStack(spacing: 12) {
            Text(parameter.title)
                .font(.subheadline)
                .frame(width: 104, alignment: .leading)
            Slider(value: position, in: 0...1) { editing in
                if editing { model.beginCurveEdit() } else { model.endCurveEdit() }
            }
            .accessibilityLabel(parameter.title)
            .accessibilityValue(curve.formatted(parameter))
            Text(curve.formatted(parameter))
                .font(.subheadline.monospacedDigit())
                .frame(width: 76, alignment: .trailing)
        }
    }

    private func iconButton(_ title: String, systemImage: String, tint: Color = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.medium))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(tint)
        .accessibilityLabel(title)
    }

    private func refreshRanges(_ curve: FunctionCurve, strokeIndex: Int) {
        let key = "\(strokeIndex)-\(curve.family.rawValue)"
        guard key != rangeKey || ranges.isEmpty else { return }
        rangeKey = key
        ranges = Dictionary(uniqueKeysWithValues: curve.parameters.map { ($0, curve.range(of: $0)) })
    }
}
