import Observation
import PencilKit
import SwiftUI
import TipKit

/// L'éditeur plein écran : une ou deux notes côte à côte, qui partagent la
/// barre d'outils. Les actions (annuler, règle…) visent le volet actif.
@Observable
final class EditorWorkspace {
    private(set) var panes: [NoteEditorModel] = []
    private(set) var activeID: UUID?
    /// Part de la largeur occupée par le volet de gauche.
    var splitFraction: CGFloat = 0.5

    var selection: ToolSelection = .pen(0) {
        didSet {
            guard selection != oldValue else { return }
            previousSelection = oldValue
            if selection.isDrawingTool { lastDrawingSelection = selection }
            if case .pen(let index) = selection { lastPenIndex = index }
            if case .highlighter(let index) = selection { lastHighlighterIndex = index }
            applyTool()
        }
    }

    /// Demande à la barre d'outils d'ouvrir les réglages de cet outil
    /// (épaisseur, couleur…). La barre remet la valeur à nil une fois ouverts.
    var requestedToolSettings: ToolSelection?
    /// Palette rapide affichée près du crayon (geste « palette » de l'Apple Pencil).
    var quickPalette: QuickPaletteRequest?
    /// Volet dont la vue d'ensemble des pages est affichée.
    var pageOverviewPaneID: UUID?
    /// Un titre est en cours d'édition : les raccourcis d'édition vont au champ texte.
    var isEditingTitle = false

    struct QuickPaletteRequest: Equatable {
        let id = UUID()
        let paneID: UUID
        /// Position du crayon dans le volet, si elle est connue.
        let anchor: CGPoint?
    }

    var allowsFingerDrawing: Bool {
        didSet {
            for pane in panes { applyDrawingPolicy(to: pane) }
            UserDefaults.standard.set(allowsFingerDrawing, forKey: Self.fingerDrawingKey)
        }
    }

    var capture: CapturedImage?
    /// Mode focus : on ne garde que la feuille (en-têtes et barre masqués).
    var isFocusMode = false
    /// Message bref affiché en bas de l'écran.
    var notice: Notice?

    struct Notice: Equatable {
        let id = UUID()
        let text: String
        let symbol: String
    }

    /// Le crayon a déjà été vu pendant cette session.
    @ObservationIgnored private var hasSeenPencil = false

    @ObservationIgnored let store: LibraryStore
    @ObservationIgnored let palette: ToolPalette
    @ObservationIgnored private var lastDrawingSelection: ToolSelection = .pen(0)
    /// Outil choisi juste avant l'outil actuel (geste « outil précédent »).
    @ObservationIgnored private(set) var previousSelection: ToolSelection?
    @ObservationIgnored private var lastPenIndex = 0
    @ObservationIgnored private var lastHighlighterIndex = 0
    /// Traits comptés pour les astuces (plafonné : inutile d'en donner plus).
    @ObservationIgnored private var donatedStrokes = 0
    private static let fingerDrawingKey = "editor.allowsFingerDrawing"

    init(url: URL, store: LibraryStore, palette: ToolPalette) {
        self.store = store
        self.palette = palette
        allowsFingerDrawing = UserDefaults.standard.object(forKey: Self.fingerDrawingKey) as? Bool
            ?? !UIPencilInteraction.prefersPencilOnlyDrawing
        open(url, beside: false)
        EditorTips.writingSession.sendDonation()
    }

    var isSplit: Bool { panes.count > 1 }

    var active: NoteEditorModel? {
        panes.first { $0.id == activeID } ?? panes.first
    }

    func isActive(_ pane: NoteEditorModel) -> Bool { pane.id == active?.id }

    // MARK: - Volets

    /// Ouvre une note : seule, ou à côté de la note active (en remplaçant
    /// l'autre volet si l'écran est déjà partagé).
    func open(_ url: URL, beside: Bool) {
        if let existing = panes.first(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) {
            activeID = existing.id
            return
        }
        let model = NoteEditorModel(url: url, store: store)
        // Zoom absolu : la note ouverte reprend le zoom de celle affichée.
        if let zoom = active?.canvas.zoomScale, zoom > 0, active?.hasLaidOut == true {
            model.initialZoomScale = zoom
        }
        configure(model)
        if beside, let active {
            if isSplit, let other = panes.first(where: { $0.id != active.id }),
               let index = panes.firstIndex(where: { $0.id == other.id }) {
                shutDown(other)
                panes[index] = model
            } else {
                panes.append(model)
                splitFraction = 0.5
            }
        } else {
            for pane in panes { shutDown(pane) }
            panes = [model]
        }
        activeID = model.id
        updateEditingURLs()
    }

    /// Crée une note dans le dossier de la note active et l'ouvre à côté.
    func openNewNoteBeside() {
        let folder = active?.url.deletingLastPathComponent() ?? store.rootURL
        if let url = store.createNote(in: folder) {
            open(url, beside: true)
        }
    }

    /// Crée une note dans le dossier de la note active et l'ouvre à sa place
    /// (l'autre volet, s'il y en a un, reste ouvert).
    func openNewNote() {
        let folder = active?.url.deletingLastPathComponent() ?? store.rootURL
        guard let url = store.createNote(in: folder) else { return }
        guard isSplit, let active, let index = panes.firstIndex(where: { $0.id == active.id }) else {
            open(url, beside: false)
            return
        }
        let model = NoteEditorModel(url: url, store: store)
        if active.hasLaidOut { model.initialZoomScale = active.canvas.zoomScale }
        configure(model)
        shutDown(active)
        panes[index] = model
        activeID = model.id
        updateEditingURLs()
        store.refresh()
    }

    func closePane(_ pane: NoteEditorModel) {
        guard isSplit, let index = panes.firstIndex(where: { $0.id == pane.id }) else { return }
        shutDown(pane)
        panes.remove(at: index)
        activeID = panes.first?.id
        updateEditingURLs()
        store.refresh()
    }

    func closeAll() {
        for pane in panes { shutDown(pane) }
        panes = []
        store.editingURLs = []
        store.refresh()
    }

    func saveAll() {
        for pane in panes { pane.saveNow() }
    }

    func activate(_ pane: NoteEditorModel) {
        if activeID != pane.id { activeID = pane.id }
    }

    private func configure(_ model: NoteEditorModel) {
        model.onActivate = { [weak self, weak model] in
            guard let self, let model else { return }
            self.activate(model)
        }
        model.onPencilAction = { [weak self, weak model] action in
            guard let self, let model else { return }
            self.handlePencil(action, in: model)
        }
        model.onRenamed = { [weak self] in self?.updateEditingURLs() }
        model.onTouchDown = { [weak self] type in self?.touchDown(type) }
        model.onToggleFocus = { [weak self] in self?.toggleFocus() }
        model.isActivePane = { [weak self, weak model] in
            guard let self, let model else { return false }
            return self.isActive(model)
        }
        applyDrawingPolicy(to: model)
        applyTool(to: model)
    }

    /// Ferme la note d'un volet. Son adresse quitte d'abord `editingURLs` :
    /// sinon le titre automatique la croirait encore ouverte et ne ferait rien.
    /// (Une note rouverte ailleurs entre-temps y revient, et reste protégée.)
    private func shutDown(_ pane: NoteEditorModel) {
        let key = pane.url.standardizedFileURL
        if let index = store.editingURLs.firstIndex(where: { $0.standardizedFileURL == key }) {
            store.editingURLs.remove(at: index)
        }
        pane.close()
    }

    private func updateEditingURLs() {
        store.editingURLs = panes.map(\.url)
    }

    // MARK: - Outils

    func applyTool() {
        for pane in panes { applyTool(to: pane) }
    }

    private func applyTool(to pane: NoteEditorModel) {
        switch selection {
        case .pen(let index) where palette.pens.indices.contains(index):
            let config = palette.pens[index]
            pane.apply(tool: config.tool, evensWidth: config.evensWidth, mode: .draw)
        case .highlighter(let index) where palette.highlighters.indices.contains(index):
            pane.apply(tool: palette.highlighters[index].tool, evensWidth: false, mode: .draw)
        case .eraser:
            pane.apply(tool: palette.eraser.tool, evensWidth: false, mode: .draw)
        case .lasso:
            pane.apply(tool: nil, evensWidth: false, mode: .lasso)
        case .laser:
            pane.apply(tool: nil, evensWidth: false, mode: .laser)
        default:
            break
        }
    }

    private func applyDrawingPolicy(to pane: NoteEditorModel) {
        pane.setDrawingPolicy(allowsFingerDrawing ? .anyInput : .pencilOnly)
    }

    /// Dès que l'Apple Pencil touche l'écran, le doigt sert à défiler (plus de
    /// traits avec la paume). Le bouton « main » permet de revenir en arrière.
    private func touchDown(_ type: UITouch.TouchType) {
        // Écrire ferme la palette rapide, comme dans Notes.
        if quickPalette != nil { quickPalette = nil }
        countStroke(type)
        guard type == .pencil, !hasSeenPencil else { return }
        hasSeenPencil = true
        if allowsFingerDrawing {
            allowsFingerDrawing = false
            notice = Notice(text: "Apple Pencil détecté : le doigt sert maintenant à défiler", symbol: "applepencil")
        }
    }

    /// Un contact qui écrit (crayon, ou doigt si le dessin au doigt est permis)
    /// fait avancer les astuces liées à l'écriture.
    private func countStroke(_ type: UITouch.TouchType) {
        guard donatedStrokes < 60, type == .pencil || allowsFingerDrawing else { return }
        switch selection {
        case .pen, .highlighter:
            donatedStrokes += 1
            EditorTips.strokeDrawn.sendDonation()
        default:
            break
        }
    }

    /// Plusieurs minutes d'écriture comptent comme une séance de plus
    /// (l'astuce « Mode focus » arrive alors plus tôt).
    func noteLongWritingSession() {
        guard donatedStrokes >= 10 else { return }
        EditorTips.writingSession.sendDonation()
    }

    func toggleFocus() {
        withAnimation(.snappy(duration: 0.25)) { isFocusMode.toggle() }
        quickPalette = nil
        FocusModeTip().invalidate(reason: .actionPerformed)
        if isFocusMode {
            notice = Notice(text: "Mode focus : touchez avec trois doigts pour en sortir", symbol: "arrow.up.left.and.arrow.down.right")
        }
    }

    /// Copie la sélection du lasso dans l'autre note ouverte.
    func sendSelection(from pane: NoteEditorModel) {
        guard let other = panes.first(where: { $0.id != pane.id }), let content = pane.selectionContent else { return }
        pane.clearLassoSelection()
        other.insert(strokes: content.strokes, images: content.images, from: content.bounds)
        activate(other)
        notice = Notice(text: "Copié dans « \(other.title) »", symbol: "doc.on.doc")
    }

    /// Double-tap sur l'Apple Pencil : gomme, puis retour à l'outil précédent.
    func toggleEraser() {
        selection = selection == .eraser ? lastDrawingSelection : .eraser
    }

    /// Double-tap ou pression de l'Apple Pencil, selon le réglage du système.
    private func handlePencil(_ action: PencilAction, in pane: NoteEditorModel) {
        switch action {
        case .switchEraser: toggleEraser()
        case .switchPrevious: switchToPreviousTool()
        case .showPalette(let anchor): showQuickPalette(in: pane, anchor: anchor)
        }
    }

    /// Revient à l'outil choisi juste avant (geste « outil précédent » du crayon).
    func switchToPreviousTool() {
        guard let previous = previousSelection, previous != .screenshot else {
            toggleEraser()
            return
        }
        selection = previous
    }

    /// Choix d'outil au clavier : stylo et surligneur reprennent le dernier utilisé.
    func select(_ tool: EditorShortcutTool) {
        switch tool {
        case .pen:
            selection = .pen(palette.pens.indices.contains(lastPenIndex) ? lastPenIndex : 0)
        case .highlighter:
            selection = .highlighter(palette.highlighters.indices.contains(lastHighlighterIndex) ? lastHighlighterIndex : 0)
        case .eraser: selection = .eraser
        case .lasso: selection = .lasso
        case .laser: selection = .laser
        }
    }

    /// Ouvre la palette rapide près du crayon, dans le volet donné.
    func showQuickPalette(in pane: NoteEditorModel, anchor: CGPoint?) {
        activate(pane)
        quickPalette = quickPalette == nil ? QuickPaletteRequest(paneID: pane.id, anchor: anchor) : nil
    }

    /// Ouvre les réglages complets de l'outil actif dans la barre d'outils.
    func openToolSettings() {
        quickPalette = nil
        switch selection {
        case .pen, .highlighter, .eraser:
            if isFocusMode { toggleFocus() }
            requestedToolSettings = selection
        default:
            break
        }
    }

    func finishScreenshot() {
        selection = lastDrawingSelection
    }

    // MARK: - Captures

    func capture(in pane: NoteEditorModel, viewRect: CGRect?) {
        let result = viewRect.map { pane.capture(viewRect: $0) } ?? pane.captureVisibleArea()
        finishScreenshot()
        if let result { capture = result }
    }

    func pane(withID id: UUID) -> NoteEditorModel? {
        panes.first { $0.id == id }
    }
}
