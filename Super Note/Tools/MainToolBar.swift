import SwiftUI
import UIKit

/// La barre principale : annuler/rétablir, stylos, surligneurs, gomme, lasso
/// et capture d'écran. Le reste (laser, règle, dessin au doigt, jeux de couleurs…) est
/// dans le menu « ⋯ » ; quand la place manque, une partie des stylos et des
/// surligneurs y passe aussi.
/// Toucher un outil le sélectionne ; le toucher à nouveau, le garder appuyé
/// ou cliquer avec le bouton secondaire ouvre ses réglages.
struct MainToolBar: View {
    @Bindable var workspace: EditorWorkspace
    var axis: Axis = .horizontal
    /// Barre verticale collée au bord gauche (les outils pointent vers la droite).
    var isDockedLeading = true
    var isDragging = false
    /// Longueur disponible le long de la barre : elle n'est jamais dépassée.
    var maxLength: CGFloat = .infinity
    /// Bord du popover de réglages qui porte la flèche (`.bottom` : au-dessus de la barre).
    var popoverEdge: Edge = .bottom
    /// Replier la barre en pastille.
    var onCollapse: (() -> Void)?
    /// Double tap sur la poignée : remettre la barre à sa place.
    var onResetPosition: (() -> Void)?

    @Environment(ToolPalette.self) private var palette
    @State private var settingsTarget: ToolSelection?
    @State private var isNamingColorSet = false
    @State private var colorSetName = ""
    @State private var isConfirmingReset = false

    private var isVertical: Bool { axis == .vertical }

    var body: some View {
        @Bindable var palette = palette
        let content = content
        let layout = isVertical
            ? AnyLayout(VStackLayout(spacing: BarMetrics.spacing))
            : AnyLayout(HStackLayout(spacing: BarMetrics.spacing))

        layout {
            if content.showsGrip { grip }

            SymbolButton(symbol: "arrow.uturn.backward", label: "Annuler") { workspace.active?.undo() }
                .disabled(!(workspace.active?.canUndo ?? false))
                .modifier(ToolCell(axis: axis, kind: .symbol))
            SymbolButton(symbol: "arrow.uturn.forward", label: "Rétablir") { workspace.active?.redo() }
                .disabled(!(workspace.active?.canRedo ?? false))
                .modifier(ToolCell(axis: axis, kind: .symbol))

            separator

            if !content.pens.isEmpty {
                ForEach(content.pens, id: \.self) { index in
                    let config = palette.pens[index]
                    toolButton(.pen(index), kind: .instrument, hasSettings: true, rotates: true) { isSelected in
                        InstrumentCell(kind: .pen(config.kind), color: config.color.color, isSelected: isSelected, showsHint: isSelected)
                    } settings: {
                        PenSettingsView(config: $palette.pens[index], isHighlighter: false, zoomScale: activeZoomScale)
                    }
                }
                separator
            }

            if !content.highlighters.isEmpty {
                ForEach(content.highlighters, id: \.self) { index in
                    let config = palette.highlighters[index]
                    toolButton(.highlighter(index), kind: .instrument, hasSettings: true, rotates: true) { isSelected in
                        InstrumentCell(kind: .highlighter, color: config.color.color, isSelected: isSelected, showsHint: isSelected)
                    } settings: {
                        PenSettingsView(config: $palette.highlighters[index], isHighlighter: true, zoomScale: activeZoomScale)
                    }
                }
                separator
            }

            toolButton(.eraser, kind: .instrument, hasSettings: true, rotates: true) { isSelected in
                InstrumentCell(kind: .eraser, color: .clear, isSelected: isSelected, showsHint: isSelected)
            } settings: {
                EraserSettingsView(config: $palette.eraser)
            }
            toolButton(.lasso, kind: .symbol, hasSettings: false) { isSelected in
                SymbolGlyph(symbol: "lasso", isSelected: isSelected)
            } settings: {
                EmptyView()
            }
            .accessibilityShowsLargeContentViewer()

            screenshotButton

            if let transient = transientTool {
                transientButton(transient)
            }

            moreMenu(content)
        }
        .padding(isVertical ? .vertical : .horizontal, BarMetrics.endPadding)
        .frame(width: isVertical ? BarMetrics.thickness : nil, height: isVertical ? nil : BarMetrics.thickness)
        .glassEffect(.regular, in: .capsule)
        .animation(.snappy(duration: 0.25), value: content)
        .onChange(of: palette.pens) { workspace.applyTool() }
        .onChange(of: palette.highlighters) { workspace.applyTool() }
        .onChange(of: palette.eraser) { workspace.applyTool() }
        .sensoryFeedback(.selection, trigger: workspace.selection)
        // Réglages demandés d'ailleurs (palette rapide de l'Apple Pencil) :
        // l'outil actif reste toujours visible dans la barre, son popover peut s'ancrer.
        .onChange(of: workspace.requestedToolSettings, initial: true) { _, request in
            guard let request else { return }
            workspace.requestedToolSettings = nil
            openSettings(request)
        }
        .alert("Enregistrer les couleurs", isPresented: $isNamingColorSet) {
            TextField("Nom (ex. Maths)", text: $colorSetName)
            Button("Annuler", role: .cancel) {}
            Button("Enregistrer") { palette.saveColorSet(named: colorSetName) }
        } message: {
            Text("Les couleurs des 5 stylos et des 4 surligneurs seront enregistrées sous ce nom.")
        }
        .alert("Réinitialiser les outils ?", isPresented: $isConfirmingReset) {
            Button("Annuler", role: .cancel) {}
            Button("Réinitialiser", role: .destructive) { palette.resetToDefaults() }
        } message: {
            Text("Les stylos, les surligneurs et la gomme retrouvent leurs couleurs et leurs épaisseurs d'origine. Les jeux de couleurs enregistrés sont conservés.")
        }
    }

    // MARK: - Contenu adaptatif

    /// Les stylos et surligneurs affichés, et la poignée si elle tient.
    private struct Content: Equatable {
        var pens: [Int]
        var highlighters: [Int]
        var showsGrip: Bool
    }

    /// Du plus complet au plus réduit : on retire tour à tour un surligneur
    /// et un stylo, puis les surligneurs, puis la poignée.
    private static let candidates: [(pens: Int, highlighters: Int, grip: Bool)] = [
        (5, 4, true), (5, 3, true), (4, 3, true), (4, 2, true), (3, 2, true),
        (3, 1, true), (2, 1, true), (1, 1, true), (1, 0, true), (1, 0, false),
    ]

    private var content: Content {
        let hasTransient = transientTool != nil
        let penCount = palette.pens.count, markerCount = palette.highlighters.count
        let choice = Self.candidates.first { candidate in
            length(
                pens: min(candidate.pens, penCount),
                highlighters: min(candidate.highlighters, markerCount),
                grip: candidate.grip,
                transient: hasTransient
            ) <= maxLength
        } ?? Self.candidates[Self.candidates.count - 1]

        var selectedPen: Int?, selectedMarker: Int?
        switch workspace.selection {
        case .pen(let index): selectedPen = index
        case .highlighter(let index): selectedMarker = index
        default: break
        }
        var pens = Self.shown(count: penCount, limit: choice.pens, selected: selectedPen)
        var markers = Self.shown(count: markerCount, limit: choice.highlighters, selected: selectedMarker)
        // Plus de place pour les surligneurs : l'actif prend la place d'un stylo.
        if markers.isEmpty, let selectedMarker, palette.highlighters.indices.contains(selectedMarker), !pens.isEmpty {
            pens.removeLast()
            markers = [selectedMarker]
        }
        return Content(pens: pens, highlighters: markers, showsGrip: choice.grip)
    }

    /// Les `limit` premiers outils ; l'outil actif remplace le dernier s'il n'y est pas.
    private static func shown(count: Int, limit: Int, selected: Int?) -> [Int] {
        var indices = Array(0..<min(limit, count))
        if let selected, (0..<count).contains(selected), !indices.contains(selected), !indices.isEmpty {
            indices[indices.count - 1] = selected
        }
        return indices
    }

    /// Longueur de la barre pour un contenu donné (mêmes cases que `body`).
    private func length(pens: Int, highlighters: Int, grip: Bool, transient: Bool) -> CGFloat {
        let symbol = BarMetrics.length(of: .symbol, axis)
        let instrument = BarMetrics.length(of: .instrument, axis)
        var cells: [CGFloat] = []
        if grip { cells.append(BarMetrics.length(of: .grip, axis)) }
        cells += [symbol, symbol, BarMetrics.separator]
        for count in [pens, highlighters] where count > 0 {
            cells += Array(repeating: instrument, count: count) + [BarMetrics.separator]
        }
        // Gomme, lasso et capture d'écran.
        cells += [instrument, symbol, symbol]
        if transient { cells.append(symbol) }
        cells.append(symbol)
        return 2 * BarMetrics.endPadding + cells.reduce(0, +) + BarMetrics.spacing * CGFloat(cells.count - 1)
    }

    /// Laser : outil du menu, affiché dans la barre tant qu'il est actif.
    private var transientTool: ToolSelection? {
        workspace.selection == .laser ? .laser : nil
    }

    /// Capture d'écran, toujours dans la barre : la toucher à nouveau l'annule.
    private var screenshotButton: some View {
        let isSelected = workspace.selection == .screenshot
        return Button {
            if isSelected {
                workspace.finishScreenshot()
            } else {
                workspace.selection = .screenshot
            }
        } label: {
            SymbolGlyph(symbol: "camera.viewfinder", isSelected: isSelected)
        }
        .buttonStyle(.plain)
        .modifier(ToolCell(axis: axis, kind: .symbol))
        .accessibilityLabel("Capture d'écran")
        .accessibilityHint(isSelected ? "Touchez pour annuler la capture" : "Touchez puis encadrez la zone à capturer")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityShowsLargeContentViewer()
    }

    /// Zoom du volet actif, pour montrer les épaisseurs à leur taille réelle.
    private var activeZoomScale: CGFloat {
        guard let active = workspace.active else { return 1 }
        _ = active.zoomPercent
        return active.canvas.zoomScale
    }

    // MARK: - Éléments

    private var grip: some View {
        GripGlyph(isVertical: isVertical, isActive: isDragging)
            .modifier(ToolCell(axis: axis, kind: .grip))
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { onResetPosition?() }
            .accessibilityElement()
            .accessibilityLabel("Poignée de la barre d'outils")
            .accessibilityHint("Glissez pour déplacer la barre. Touchez deux fois pour la replacer en bas de l'écran.")
            .accessibilityAction { onResetPosition?() }
            .accessibilityAction(named: "Replacer en bas") { onResetPosition?() }
            .accessibilityAction(named: "Réduire la barre") { onCollapse?() }
    }

    private var separator: some View {
        Capsule()
            .fill(.secondary.opacity(0.35))
            .frame(width: isVertical ? 26 : 1, height: isVertical ? 1 : 26)
            .padding(isVertical ? .vertical : .horizontal, (BarMetrics.separator - 1) / 2)
    }

    private func openSettings(_ tool: ToolSelection) {
        workspace.selection = tool
        settingsTarget = tool
    }

    private func toolButton<Glyph: View, Settings: View>(
        _ tool: ToolSelection,
        kind: ToolCell.Kind,
        hasSettings: Bool,
        rotates: Bool = false,
        @ViewBuilder glyph: (Bool) -> Glyph,
        @ViewBuilder settings: @escaping () -> Settings
    ) -> some View {
        let isSelected = workspace.selection == tool
        return Button {
            if isSelected && hasSettings {
                settingsTarget = tool
            } else {
                workspace.selection = tool
            }
        } label: {
            glyph(isSelected).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(ToolCell(axis: axis, kind: kind, rotation: rotates ? (isDockedLeading ? 90 : -90) : 0))
        // Appui long ou clic secondaire : réglages directement.
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.4).onEnded { _ in
                if hasSettings { openSettings(tool) }
            }
        )
        .gesture(SecondaryClickGesture {
            if hasSettings { openSettings(tool) } else { workspace.selection = tool }
        })
        .accessibilityLabel(palette.spokenName(for: tool))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(isSelected && hasSettings ? "Touchez à nouveau pour afficher les réglages." : "")
        .accessibilityActions {
            if hasSettings {
                Button("Réglages") { openSettings(tool) }
            }
        }
        .popover(
            isPresented: Binding(
                get: { settingsTarget == tool },
                set: { if !$0, settingsTarget == tool { settingsTarget = nil } }
            ),
            arrowEdge: popoverEdge
        ) {
            settings()
                .environment(palette)
                .presentationCompactAdaptation(.popover)
        }
    }

    /// Laser ou capture actifs : les toucher ramène à l'outil précédent.
    private func transientButton(_ tool: ToolSelection) -> some View {
        Button {
            workspace.finishScreenshot()
        } label: {
            SymbolGlyph(symbol: tool == .laser ? "cursorarrow.rays" : "camera.viewfinder", isSelected: true)
        }
        .buttonStyle(.plain)
        .modifier(ToolCell(axis: axis, kind: .symbol))
        .transition(.scale(scale: 0.6).combined(with: .opacity))
        .accessibilityLabel(palette.spokenName(for: tool))
        .accessibilityAddTraits(.isSelected)
        .accessibilityHint("Touchez pour revenir à l'outil précédent.")
        .accessibilityShowsLargeContentViewer()
    }

    // MARK: - Menu « ⋯ »

    private func moreMenu(_ content: Content) -> some View {
        let hiddenPens = palette.pens.indices.filter { !content.pens.contains($0) }
        let hiddenMarkers = palette.highlighters.indices.filter { !content.highlighters.contains($0) }

        return Menu {
            if !hiddenPens.isEmpty || !hiddenMarkers.isEmpty {
                Section {
                    if !hiddenPens.isEmpty {
                        Menu {
                            ForEach(hiddenPens, id: \.self) { index in
                                hiddenToolButton(.pen(index), config: palette.pens[index], swatches: FlatUI.penColors)
                            }
                        } label: {
                            Label("Autres stylos", systemImage: "pencil.tip")
                        }
                    }
                    if !hiddenMarkers.isEmpty {
                        Menu {
                            ForEach(hiddenMarkers, id: \.self) { index in
                                hiddenToolButton(.highlighter(index), config: palette.highlighters[index], swatches: FlatUI.highlighterColors)
                            }
                        } label: {
                            Label(hiddenMarkers.count == palette.highlighters.count ? "Surligneurs" : "Autres surligneurs", systemImage: "highlighter")
                        }
                    }
                }
            }

            Section {
                Toggle(isOn: modeBinding(.laser)) {
                    Label("Pointeur laser", systemImage: "cursorarrow.rays")
                }
            }

            Section {
                Toggle(isOn: Binding(
                    get: { workspace.active?.isRulerActive ?? false },
                    set: { workspace.active?.isRulerActive = $0 }
                )) {
                    Label("Règle", systemImage: "ruler")
                }
                .disabled(workspace.active == nil)
                Toggle(isOn: $workspace.allowsFingerDrawing) {
                    Label("Dessiner avec le doigt", systemImage: "hand.draw")
                }
            }

            Section {
                colorSetsMenu
                Button {
                    isConfirmingReset = true
                } label: {
                    Label("Réinitialiser les outils…", systemImage: "arrow.counterclockwise")
                }
            }

            Section {
                Button {
                    onCollapse?()
                } label: {
                    Label("Réduire la barre d'outils", systemImage: "chevron.down.circle")
                }
            }
        } label: {
            SymbolGlyph(symbol: "ellipsis", isSelected: false)
        }
        .menuOrder(.fixed)
        .buttonStyle(.plain)
        .modifier(ToolCell(axis: axis, kind: .symbol))
        .accessibilityLabel("Plus d'outils et d'options")
        .accessibilityShowsLargeContentViewer()
    }

    /// Laser ou capture : cocher active le mode, décocher ramène à l'outil précédent.
    private func modeBinding(_ tool: ToolSelection) -> Binding<Bool> {
        Binding(
            get: { workspace.selection == tool },
            set: { isOn in
                if isOn {
                    workspace.selection = tool
                } else if workspace.selection == tool {
                    workspace.finishScreenshot()
                }
            }
        )
    }

    private func hiddenToolButton(_ tool: ToolSelection, config: PenConfig, swatches: [FlatUI.Swatch]) -> some View {
        Button {
            workspace.selection = tool
        } label: {
            Label {
                Text("\(FlatUI.nearest(to: config.color, in: swatches).name), \(ToolPalette.widthText(config.width))")
            } icon: {
                Image(uiImage: Self.dot(config.color))
            }
        }
        .accessibilityLabel(palette.spokenName(for: tool))
    }

    /// Pastille de couleur pour les menus (qui ignorent la teinte des symboles).
    private static func dot(_ color: RGBAColor) -> UIImage {
        let size = CGSize(width: 20, height: 20)
        return UIGraphicsImageRenderer(size: size).image { context in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 1.5, dy: 1.5)
            color.uiColor.setFill()
            context.cgContext.fillEllipse(in: rect)
            UIColor.separator.setStroke()
            context.cgContext.setLineWidth(1)
            context.cgContext.strokeEllipse(in: rect)
        }
        .withRenderingMode(.alwaysOriginal)
    }

    private var colorSetsMenu: some View {
        Menu {
            if !palette.colorSets.isEmpty {
                Section {
                    ForEach(palette.colorSets) { set in
                        Button {
                            palette.apply(set)
                        } label: {
                            Label(set.name, systemImage: "circle.hexagongrid.fill")
                        }
                    }
                }
            }
            Button {
                colorSetName = ""
                isNamingColorSet = true
            } label: {
                Label("Enregistrer les couleurs actuelles…", systemImage: "square.and.arrow.down")
            }
            if !palette.colorSets.isEmpty {
                Menu {
                    ForEach(palette.colorSets) { set in
                        Button(set.name, role: .destructive) { palette.deleteColorSet(set) }
                    }
                } label: {
                    Label("Supprimer un jeu", systemImage: "trash")
                }
            }
        } label: {
            Label("Jeux de couleurs", systemImage: "paintpalette")
        }
    }
}

/// Dimensions de la barre. Les cases ont une longueur fixe le long de l'axe
/// pour que `MainToolBar` sache d'avance ce qui tient.
private enum BarMetrics {
    /// Hauteur de la barre horizontale (largeur de la verticale).
    static let thickness: CGFloat = 56
    static let spacing: CGFloat = 2
    static let endPadding: CGFloat = 8
    static let separator: CGFloat = 9

    static func length(of kind: ToolCell.Kind, _ axis: Axis) -> CGFloat {
        let vertical = axis == .vertical
        switch kind {
        case .grip: return vertical ? 24 : 22
        case .symbol: return vertical ? 40 : 38
        case .instrument: return vertical ? 34 : 30
        }
    }
}

/// Place un outil dans la barre ; à la verticale, les instruments pivotent
/// pour pointer vers la page.
private struct ToolCell: ViewModifier {
    enum Kind { case grip, symbol, instrument }

    let axis: Axis
    let kind: Kind
    var rotation: Double = 0

    func body(content: Content) -> some View {
        let length = BarMetrics.length(of: kind, axis)
        let breadth = BarMetrics.thickness - 4
        if axis == .vertical {
            content
                .rotationEffect(.degrees(rotation))
                .frame(width: breadth, height: length)
        } else {
            content.frame(width: length, height: breadth)
        }
    }
}

/// Clic secondaire au trackpad ou à la souris.
private struct SecondaryClickGesture: UIGestureRecognizerRepresentable {
    let action: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        let recognizer = UITapGestureRecognizer()
        recognizer.buttonMaskRequired = .secondary
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
        if recognizer.state == .ended { action() }
    }
}

private struct GripGlyph: View {
    let isVertical: Bool
    let isActive: Bool
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 15

    var body: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: size, weight: .bold))
            .rotationEffect(.degrees(isVertical ? 0 : 90))
            .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
    }
}

private struct SymbolButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 17

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .frame(width: 38, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isEnabled ? .primary : .tertiary)
        .accessibilityLabel(label)
        .accessibilityShowsLargeContentViewer()
    }
}

private struct SymbolGlyph: View {
    let symbol: String
    let isSelected: Bool
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 18

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(isSelected ? Color.accentColor : .primary)
            .frame(width: 38, height: 38)
            .background(Circle().fill(isSelected ? Color.accentColor.opacity(0.16) : .clear))
    }
}

/// Un instrument et, sous l'outil actif, un point qui signale ses réglages
/// (second tap ou appui long).
private struct InstrumentCell: View {
    let kind: InstrumentGlyph.Kind
    let color: Color
    let isSelected: Bool
    let showsHint: Bool

    var body: some View {
        VStack(spacing: 2) {
            InstrumentGlyph(kind: kind, color: color, isSelected: isSelected)
            Circle()
                .fill(Color.accentColor)
                .frame(width: 4, height: 4)
                .scaleEffect(showsHint ? 1 : 0.2)
                .opacity(showsHint ? 1 : 0)
        }
        .animation(.snappy(duration: 0.2), value: showsHint)
    }
}

/// Dessin d'un instrument (stylo, surligneur, gomme), en aplats avec une
/// ombre franche à droite. Il « sort » de la barre quand il est sélectionné.
struct InstrumentGlyph: View {
    enum Kind: Equatable {
        case pen(InkKind)
        case highlighter
        case eraser
    }

    let kind: Kind
    let color: Color
    let isSelected: Bool

    private static let metal = Color(red: 0.80, green: 0.82, blue: 0.85)
    private static let collar = Color(red: 0.94, green: 0.93, blue: 0.91)
    private static let eraserPink = Color(red: 0.91, green: 0.78, blue: 0.75)
    private static let slate = Color(red: 0.49, green: 0.53, blue: 0.60)

    var body: some View {
        VStack(spacing: 0) {
            switch kind {
            case .pen:
                // Aiguille de la couleur de l'encre, pointe métallique, bague, corps.
                RoundedRectangle(cornerRadius: 1)
                    .fill(color)
                    .frame(width: 2.5, height: 8)
                flat(ConeShape(topWidthRatio: 0.22), Self.metal)
                    .frame(width: 12, height: 13)
                flat(Rectangle(), Self.collar)
                    .frame(width: 14, height: 3)
                flat(Rectangle(), color)
                    .frame(width: 14, height: 30)
            case .highlighter:
                // Pointe biseautée (teinte claire), bague, corps coloré.
                ZStack {
                    flat(ChiselTipShape(), .white)
                    flat(ChiselTipShape(), color.opacity(0.62))
                }
                .frame(width: 12, height: 13)
                flat(Rectangle(), Self.collar)
                    .frame(width: 18, height: 4)
                flat(Rectangle(), color)
                    .frame(width: 18, height: 30)
            case .eraser:
                // Bloc de gomme rose biseauté sur un corps ardoise.
                flat(SlantedTopShape(), Self.eraserPink)
                    .frame(width: 18, height: 16)
                flat(Rectangle(), Self.slate)
                    .frame(width: 18, height: 30)
            }
        }
        .offset(y: isSelected ? 2 : 12)
        .frame(width: 30, height: 46, alignment: .top)
        .clipped()
        .animation(.spring(response: 0.28, dampingFraction: 0.7), value: isSelected)
    }

    /// Aplat avec une bande plus sombre sur le tiers droit.
    private func flat<S: Shape>(_ shape: S, _ color: Color) -> some View {
        shape
            .fill(color)
            .overlay(
                shape.fill(LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .clear, location: 0.66),
                        .init(color: .black.opacity(0.13), location: 0.66),
                        .init(color: .black.opacity(0.13), location: 1),
                    ],
                    startPoint: .leading, endPoint: .trailing
                ))
            )
    }
}

/// Cône (pointe de stylo) : large en bas, étroit en haut.
private struct ConeShape: Shape {
    /// Largeur du sommet, en part de la largeur de la base.
    var topWidthRatio: CGFloat

    func path(in rect: CGRect) -> Path {
        let half = rect.width * topWidthRatio / 2
        return Path { p in
            p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.midX - half, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.midX + half, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.closeSubpath()
        }
    }
}

/// Pointe biseautée de surligneur : coupée en biais, plus haute à droite.
private struct ChiselTipShape: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.5))
            p.addLine(to: CGPoint(x: rect.maxX - rect.width * 0.25, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.closeSubpath()
        }
    }
}

/// Bloc de gomme dont le dessus est usé en biais.
private struct SlantedTopShape: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.3))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.closeSubpath()
        }
    }
}
