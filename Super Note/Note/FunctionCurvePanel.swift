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
    /// Équation en cours de saisie (courbe tracée depuis une expression).
    @State private var formulaText = ""
    @State private var formulaError: String?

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
                    ForEach(FunctionCurve.Family.fittable, id: \.self) { family in
                        Button {
                            model.changeSelectedCurveFamily(family)
                        } label: {
                            if family == curve.family {
                                Label(family.title, systemImage: "checkmark")
                            } else {
                                Text(family.title)
                            }
                        }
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

            if curve.family == .expression {
                HStack(spacing: 8) {
                    Text(curve.axis == .horizontal ? "y =" : "x =").font(.system(.title3, design: .serif))
                    TextField("sin(x)", text: $formulaText)
                        .font(.system(.title3, design: .serif))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.numbersAndPunctuation)
                        .submitLabel(.done)
                        .onSubmit(applyFormula)
                        .onAppear { formulaText = curve.formula?.text(variable: "x") ?? "" }
                }
                if let formulaError {
                    Text(formulaError).font(.caption).foregroundStyle(.orange)
                }
            } else {
                Text(curve.equation)
                    .font(.system(.title3, design: .serif))
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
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

    private func applyFormula() {
        do {
            model.setSelectedCurveFormula(try MathExpression.parse(formulaText))
            formulaError = nil
        } catch {
            formulaError = error.message
        }
    }

    private func refreshRanges(_ curve: FunctionCurve, strokeIndex: Int) {
        let key = "\(strokeIndex)-\(curve.family.rawValue)"
        guard key != rangeKey || ranges.isEmpty else { return }
        rangeKey = key
        ranges = Dictionary(uniqueKeysWithValues: curve.parameters.map { ($0, curve.range(of: $0)) })
    }
}

// MARK: - Tracer une fonction

/// Feuille « Tracer une fonction » : l'équation tapée comme on l'écrit
/// (2sin(x) + x/3, e^(−x²/2), √x…), l'intervalle des x, les axes.
struct PlotFunctionSheet: View {
    let model: NoteEditorModel
    @Environment(\.dismiss) private var dismiss

    @AppStorage("plot.expression") private var text = "sin(x)"
    @AppStorage("plot.from") private var fromText = "−5"
    @AppStorage("plot.to") private var toText = "5"
    @AppStorage("plot.axes") private var showsAxes = true
    @FocusState private var focused: Bool

    private static let examples = ["x²", "x³ − 3x", "sin(x)", "2cos(3x)", "e^(−x²/2)", "e^x", "ln(x)", "1/x", "√x", "|x|", "tan(x)", "e^(−x/3) sin(2x)"]

    private var parsed: Result<MathExpression, MathExpression.ParseError> {
        do { return .success(try MathExpression.parse(text)) } catch { return .failure(error) }
    }

    private static func number(_ text: String) -> Double? {
        Double(text.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")
            .trimmingCharacters(in: .whitespaces))
    }

    private var range: ClosedRange<Double>? {
        guard let from = Self.number(fromText), let to = Self.number(toText), to > from, to - from <= 40 else { return nil }
        return from...to
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 8) {
                        Text("y =").font(.system(.title3, design: .serif))
                        TextField("sin(x)", text: $text)
                            .font(.system(.title3, design: .serif))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.numbersAndPunctuation)
                            .focused($focused)
                            .submitLabel(.done)
                            .onSubmit(plot)
                    }
                    switch parsed {
                    case .success(let formula):
                        Text("y = \(formula.text(variable: "x"))")
                            .font(.system(.body, design: .serif))
                            .foregroundStyle(.secondary)
                    case .failure(let error):
                        Label(error.message, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Self.examples, id: \.self) { example in
                                Button(example) { text = example }
                                    .buttonStyle(.bordered)
                                    .font(.system(.callout, design: .serif))
                            }
                        }
                    }
                } footer: {
                    Text("Multiplication implicite (2x, 3sin x), virgule décimale, π, e, sin, cos, tan, exp, ln, log, √, |x|.")
                }

                Section("Intervalle (en cm, 1 unité = 1 cm)") {
                    HStack {
                        Text("De x =")
                        TextField("−5", text: $fromText).keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing)
                        Text("à x =")
                        TextField("5", text: $toText).keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing)
                    }
                    if range == nil {
                        Text("Un intervalle croissant de 40 cm au plus.").font(.callout).foregroundStyle(.orange)
                    }
                    Toggle("Axes gradués", isOn: $showsAxes)
                }

                if case .success(let formula) = parsed, let range {
                    Section("Aperçu") {
                        FunctionPreview(formula: formula, range: range, showsAxes: showsAxes)
                            .frame(height: 180)
                    }
                }
            }
            .navigationTitle("Tracer une fonction")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Tracer", action: plot)
                        .disabled(range == nil || (try? parsed.get()) == nil)
                }
            }
            .onAppear { focused = true }
        }
    }

    private func plot() {
        guard case .success(let formula) = parsed, let range else { return }
        if model.plotFunction(formula, from: range.lowerBound, to: range.upperBound, axes: showsAxes) {
            dismiss()
        }
    }
}

/// Petit aperçu de la courbe (échelle ajustée à la place disponible).
private struct FunctionPreview: View {
    let formula: MathExpression
    let range: ClosedRange<Double>
    let showsAxes: Bool

    var body: some View {
        Canvas { context, size in
            let steps = 400
            let xs = (0...steps).map { range.lowerBound + (range.upperBound - range.lowerBound) * Double($0) / Double(steps) }
            let ys = xs.map { formula.evaluate($0) }
            let finite = ys.filter { $0.isFinite && abs($0) < 1e6 }.sorted()
            guard !finite.isEmpty else { return }
            // On ignore les 2 % extrêmes (asymptotes) pour l'échelle verticale.
            let low = min(finite[finite.count / 50], 0), high = max(finite[finite.count - 1 - finite.count / 50], 0)
            let span = max(high - low, 1e-6)
            func point(_ x: Double, _ y: Double) -> CGPoint {
                CGPoint(x: (x - range.lowerBound) / (range.upperBound - range.lowerBound) * size.width,
                        y: size.height - (y - low) / span * (size.height - 16) - 8)
            }
            if showsAxes {
                var axes = Path()
                axes.move(to: point(range.lowerBound, 0)); axes.addLine(to: point(range.upperBound, 0))
                if range.contains(0) { axes.move(to: CGPoint(x: point(0, 0).x, y: 0)); axes.addLine(to: CGPoint(x: point(0, 0).x, y: size.height)) }
                context.stroke(axes, with: .color(.secondary), lineWidth: 1)
            }
            var curve = Path()
            var drawing = false
            var previous: Double?
            for (x, y) in zip(xs, ys) {
                guard y.isFinite, y >= low - span, y <= high + span, abs(y - (previous ?? y)) < span else {
                    drawing = false
                    previous = y.isFinite ? y : nil
                    continue
                }
                drawing ? curve.addLine(to: point(x, y)) : curve.move(to: point(x, y))
                drawing = true
                previous = y
            }
            context.stroke(curve, with: .color(.accentColor), lineWidth: 2)
        }
        .clipped()
    }
}
