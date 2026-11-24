import SwiftUI

/// La barre d'outils flotte au-dessus des notes ; on la déplace au doigt
/// (glisser depuis la poignée ou n'importe où sur la barre). Par défaut elle
/// est centrée en bas ; posée contre le bord gauche ou droit, elle passe à la
/// verticale. On la replie en pastille depuis le menu « ⋯ » ou en la lançant
/// vers le bas ; toucher la pastille la rouvre.
struct FloatingToolBar: View {
    @Bindable var workspace: EditorWorkspace
    let container: CGSize

    /// Position du centre, en fraction de la zone (y < 0 : position par défaut).
    @AppStorage("editor.toolbar.x") private var storedX = 0.5
    @AppStorage("editor.toolbar.y") private var storedY = -1.0
    /// "", "leading" ou "trailing" : bord contre lequel la barre est verticale.
    @AppStorage("editor.toolbar.dock") private var dock = ""
    @AppStorage("editor.toolbar.collapsed") private var isCollapsed = false
    @Environment(ToolPalette.self) private var palette
    @Environment(\.self) private var environment

    @State private var size = CGSize(width: 560, height: 56)
    @State private var drag: CGSize = .zero
    @State private var isDragging = false
    @State private var dropCount = 0

    private let margin: CGFloat = 6
    /// Écart entre la barre et le bas de la zone, à sa place par défaut.
    private let bottomGap: CGFloat = 12
    /// Distance au bord en dessous de laquelle la barre s'y colle.
    private let dockDistance: CGFloat = 90
    /// Vitesse vers le bas (pt/s) au-delà de laquelle un lancer replie la barre.
    private let flingSpeed: CGFloat = 900

    private var axis: Axis { dock.isEmpty || isCollapsed ? .horizontal : .vertical }

    var body: some View {
        Group {
            if isCollapsed {
                collapsedPill
            } else {
                MainToolBar(
                    workspace: workspace,
                    axis: axis,
                    isDockedLeading: dock != "trailing",
                    isDragging: isDragging,
                    maxLength: (axis == .horizontal ? container.width : container.height) - 2 * margin,
                    popoverEdge: popoverEdge,
                    onCollapse: { setCollapsed(true) },
                    onResetPosition: resetPosition
                )
            }
        }
        // Les cases sont de taille fixe : au-delà, la loupe d'accessibilité prend le relais.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
            size = newSize
            // Trop haute pour l'écran (rotation…) : on repasse à l'horizontale.
            if axis == .vertical, newSize.height > container.height - 2 * margin { dock = "" }
        }
        .shadow(color: .black.opacity(isDragging ? 0.22 : 0.12), radius: isDragging ? 16 : 8, y: isDragging ? 8 : 3)
        .scaleEffect(isDragging ? 1.03 : 1)
        .animation(.snappy(duration: 0.2), value: isDragging)
        .animation(.snappy(duration: 0.3), value: dock)
        .animation(.snappy(duration: 0.3), value: isCollapsed)
        .sensoryFeedback(.impact(weight: .light), trigger: dropCount)
        // Réglages demandés alors que la barre est repliée : on la déplie
        // (MainToolBar ouvrira le popover en apparaissant).
        .onChange(of: workspace.requestedToolSettings, initial: true) { _, request in
            if request != nil, isCollapsed { setCollapsed(false) }
        }
        .gesture(
            DragGesture(minimumDistance: 8, coordinateSpace: .global)
                .onChanged { value in
                    isDragging = true
                    drag = value.translation
                }
                .onEnded { value in
                    let predicted = CGPoint(
                        x: base.x + value.predictedEndTranslation.width,
                        y: base.y + value.predictedEndTranslation.height
                    )
                    if !isCollapsed, value.velocity.height > flingSpeed, predicted.y > container.height {
                        collapse(towardX: predicted.x)
                    } else {
                        drop(
                            at: CGPoint(x: base.x + value.translation.width, y: base.y + value.translation.height),
                            fingerX: value.location.x
                        )
                    }
                }
        )
        .position(clamped(CGPoint(x: base.x + drag.width, y: base.y + drag.height)))
    }

    /// Les réglages s'ouvrent vers la page : au-dessus d'une barre basse,
    /// en dessous d'une barre haute, à côté d'une barre verticale.
    private var popoverEdge: Edge {
        if axis == .vertical { return dock == "trailing" ? .trailing : .leading }
        return clamped(base).y > container.height / 2 ? .bottom : .top
    }

    // MARK: - Pastille

    private var collapsedPill: some View {
        let fill = currentColor
        return Button {
            setCollapsed(false)
        } label: {
            Image(systemName: currentSymbol)
                .font(.callout.weight(.bold))
                .foregroundStyle(glyphColor(on: fill))
                .frame(width: 32, height: 32)
                .background(Circle().fill(fill))
                .overlay(Circle().strokeBorder(Color.black.opacity(0.12)))
                .frame(width: 52, height: 52)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Afficher la barre d'outils")
        .accessibilityValue(palette.spokenName(for: workspace.selection))
    }

    private var currentColor: Color {
        switch workspace.selection {
        case .pen(let i) where palette.pens.indices.contains(i): palette.pens[i].color.color
        case .highlighter(let i) where palette.highlighters.indices.contains(i): palette.highlighters[i].color.color
        case .eraser: Color(red: 0.91, green: 0.78, blue: 0.75)
        case .laser: FlatUI.alizarin.color
        default: .accentColor
        }
    }

    /// Noir sur un fond clair (surligneur jaune…), blanc sur un fond foncé.
    private func glyphColor(on background: Color) -> Color {
        let resolved = background.resolve(in: environment)
        let luminance = 0.2126 * Double(resolved.linearRed)
            + 0.7152 * Double(resolved.linearGreen)
            + 0.0722 * Double(resolved.linearBlue)
        return luminance > 0.3 ? .black : .white
    }

    private var currentSymbol: String {
        switch workspace.selection {
        case .pen: "pencil.tip"
        case .highlighter: "highlighter"
        case .eraser: "eraser"
        case .lasso: "lasso"
        case .laser: "cursorarrow.rays"
        case .screenshot: "camera.viewfinder"
        }
    }

    // MARK: - Position

    private func setCollapsed(_ collapsed: Bool) {
        isCollapsed = collapsed
        dropCount += 1
    }

    /// Barre lancée vers le bas : elle se replie en pastille au bas de l'écran.
    private func collapse(towardX x: CGFloat) {
        withAnimation(.snappy(duration: 0.3)) {
            dock = ""
            storedX = min(max(x / max(container.width, 1), 0), 1)
            if storedY >= 0 { storedY = 1 }
            drag = .zero
            isCollapsed = true
        }
        isDragging = false
        dropCount += 1
    }

    private func resetPosition() {
        withAnimation(.snappy) {
            storedX = 0.5
            storedY = -1
            dock = ""
        }
        dropCount += 1
    }

    /// `fingerX` : position du doigt ; la barre se colle au bord quand le doigt
    /// s'en approche.
    private func drop(at proposed: CGPoint, fingerX: CGFloat) {
        let length = axis == .horizontal ? size.width : size.height
        let fitsVertically = length + 2 * margin <= container.height
        var newDock = ""
        if !isCollapsed && fitsVertically {
            if fingerX < dockDistance {
                newDock = "leading"
            } else if fingerX > container.width - dockDistance {
                newDock = "trailing"
            }
        }
        let end: CGPoint
        if newDock == "leading" {
            end = CGPoint(x: 0, y: container.height / 2)
        } else if newDock == "trailing" {
            end = CGPoint(x: container.width, y: container.height / 2)
        } else {
            end = proposed
        }
        withAnimation(.snappy(duration: 0.3)) {
            dock = newDock
            let point = newDock.isEmpty ? clamped(end) : end
            storedX = point.x / max(container.width, 1)
            storedY = newDock.isEmpty ? point.y / max(container.height, 1) : 0.5
            drag = .zero
        }
        isDragging = false
        dropCount += 1
    }

    private var base: CGPoint {
        if !isCollapsed, dock == "leading" {
            return CGPoint(x: 0, y: container.height / 2)
        }
        if !isCollapsed, dock == "trailing" {
            return CGPoint(x: container.width, y: container.height / 2)
        }
        // Par défaut : centrée en bas, juste au-dessus de la zone d'accueil.
        let defaultY = container.height - bottomGap - size.height / 2
        return CGPoint(
            x: storedX * container.width,
            y: storedY < 0 ? defaultY : storedY * container.height
        )
    }

    /// La barre reste entièrement visible.
    private func clamped(_ point: CGPoint) -> CGPoint {
        let halfW = size.width / 2, halfH = size.height / 2
        let x = container.width < size.width + 2 * margin
            ? container.width / 2
            : min(max(point.x, halfW + margin), container.width - halfW - margin)
        let y = container.height < size.height + 2 * margin
            ? container.height / 2
            : min(max(point.y, halfH + margin), container.height - halfH - margin)
        return CGPoint(x: x, y: y)
    }
}
