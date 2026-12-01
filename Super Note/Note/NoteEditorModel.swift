import Observation
import PencilKit
import SwiftUI

struct CapturedImage: Identifiable {
    let id = UUID()
    let image: UIImage
    let title: String
    /// Volet d'où vient la capture.
    let sourceID: UUID
}

/// Action demandée par l'Apple Pencil (double-tap, ou pression sur le
/// Pencil Pro), selon le réglage choisi dans Réglages > Apple Pencil.
enum PencilAction: Equatable {
    /// Gomme ↔ outil en cours.
    case switchEraser
    /// Retour à l'outil précédent.
    case switchPrevious
    /// Palette d'outils ou de couleurs ; `anchor` : position du Pencil en
    /// survol dans le volet (même repère que `NoteCanvas`), si connue.
    case showPalette(anchor: CGPoint?)
}

/// État d'une note ouverte dans un volet : canvas PencilKit, pages, images,
/// historique d'annulation, sauvegarde automatique.
@Observable
final class NoteEditorModel: NSObject, PKCanvasViewDelegate {
    let id = UUID()
    private(set) var url: URL
    var title: String

    var paper: PaperStyle {
        didSet {
            guard paper != oldValue else { return }
            refreshPages()
            markChanged()
        }
    }

    private(set) var pages: [NotePage]
    private(set) var images: [NoteImage] {
        didSet { underlay.setImages(images) }
    }

    var selectedImageID: UUID? {
        didSet { if selectedImageID != nil { publishViewport() } }
    }

    /// Formule manuscrite en cours de lecture, affichée près de l'encre.
    var formula: FormulaReading?

    struct FormulaReading: Equatable, Identifiable {
        let id = UUID()
        /// Encre lue, en coordonnées de la note.
        var bounds: CGRect
        var latex: String?
        var error: String?
        var isReading: Bool { latex == nil && error == nil }
    }

    /// Courbe de fonction en cours de modification.
    private(set) var curveSelection: CurveSelection? {
        didSet { if curveSelection != nil { publishViewport() } }
    }

    struct CurveSelection: Equatable {
        var strokeIndex: Int
        var curve: FunctionCurve
        /// Transformation du trait (repère du tracé → note).
        var transform: CGAffineTransform
    }

    /// Traits et images entourés au lasso.
    private(set) var lassoSelection: LassoSelection? {
        didSet { if lassoSelection != nil { publishViewport() } }
    }
    /// Pendant un déplacement / redimensionnement de la sélection : son image.
    private(set) var selectionPreview: SelectionPreview?

    struct LassoSelection: Equatable {
        var strokeIndices: [Int]
        var imageIDs: Set<UUID>
        var bounds: CGRect
        var isEmpty: Bool { strokeIndices.isEmpty && imageIDs.isEmpty }
    }

    struct SelectionPreview {
        var image: UIImage
        var bounds: CGRect
    }

    enum InputMode { case draw, lasso, laser }

    enum SaveState: Equatable { case saved, pending, failed }
    private(set) var saveState: SaveState = .saved
    private(set) var lastSaveDate: Date?

    private(set) var canUndo = false
    private(set) var canRedo = false
    /// Le presse-papiers contient de l'encre de Super Note ou une image.
    private(set) var canPaste = false
    /// Le presse-papiers contient de l'encre de Super Note (recollable modifiable).
    private(set) var hasInkOnPasteboard = false
    private(set) var currentPage = 0
    /// Décalage et zoom du canvas, publiés quand une image est sélectionnée.
    private(set) var viewport = Viewport()

    var isRulerActive = false {
        didSet { canvas.isRulerActive = isRulerActive }
    }

    let canvas = NoteCanvasView()
    let underlay = PageUnderlayView()

    struct Viewport: Equatable {
        var offset: CGPoint = .zero
        var zoom: CGFloat = 1
    }

    // Branchements avec l'espace de travail.
    @ObservationIgnored var onActivate: (() -> Void)?
    /// Double-tap ou pression de l'Apple Pencil (réglage du système respecté).
    @ObservationIgnored var onPencilAction: ((PencilAction) -> Void)?
    /// Ancien branchement (gomme seulement) : appelé pour `.switchEraser`
    /// tant que `onPencilAction` n'est pas branché.
    @ObservationIgnored var onPencilDoubleTap: (() -> Void)?
    @ObservationIgnored var onRenamed: (() -> Void)?
    /// Premier contact d'un doigt ou du crayon (type de toucher).
    @ObservationIgnored var onTouchDown: ((UITouch.TouchType) -> Void)?
    @ObservationIgnored var onToggleFocus: (() -> Void)?
    /// Ce volet est le volet actif (il répond au Pencil survolant l'en-tête).
    @ObservationIgnored var isActivePane: () -> Bool = { true }

    /// Zoom absolu en pourcentage : 100 % = un point de la note par point
    /// d'écran, quelle que soit la largeur du volet (partage d'écran compris).
    private(set) var zoomPercent = 100
    /// Zoom du premier affichage (celui de la note voisine) ; sinon la page
    /// s'ajuste à la largeur du volet.
    @ObservationIgnored var initialZoomScale: CGFloat?
    /// Là où l'on en était à la dernière fermeture : coin haut gauche visible
    /// (coordonnées de la note) et zoom absolu.
    struct SavedViewport: Codable, Equatable {
        var x: Double
        var y: Double
        var zoom: Double
    }
    @ObservationIgnored private var savedViewport: SavedViewport?
    /// Retour visuel du tap à deux doigts (annuler).
    var gestureFeedback: GestureFeedback?

    struct GestureFeedback: Equatable {
        let id = UUID()
        let text: String
        let symbol: String
    }

    /// Marge autour de la page à 100 %.
    static let pageMargin: CGFloat = 24
    /// Paliers du zoom (boutons − / +), en zoom absolu.
    static let zoomSteps = [25, 33, 50, 67, 75, 90, 100, 110, 125, 150, 175, 200, 250, 300, 400]
    /// Limites du zoom absolu (400 % au plus).
    static let zoomRange: ClosedRange<CGFloat> = 0.25...4
    /// Espace libre autour des pages, en part de la taille du volet.
    private static let freeSpace: CGFloat = 0.4

    private struct Snapshot {
        var drawing: PKDrawing
        var images: [NoteImage]
        var pages: [NotePage]
        /// Paramètres des courbes de fonctions (voir `NoteFunctionCurve`).
        var curves: [NoteFunctionCurve] = []
    }

    @ObservationIgnored private weak var store: LibraryStore?
    @ObservationIgnored private var documents: [Data]
    @ObservationIgnored private var sources: [PDFSource?]
    @ObservationIgnored private var documentText: String
    @ObservationIgnored private var handwrittenText: String
    @ObservationIgnored private var handwritingSignature: String

    @ObservationIgnored private var current: Snapshot
    @ObservationIgnored private var undoStack: [Snapshot] = []
    @ObservationIgnored private var redoStack: [Snapshot] = []
    @ObservationIgnored private var isApplyingProgrammaticChange = false
    @ObservationIgnored private var evensWidth = false
    @ObservationIgnored private var imageEditStart: Snapshot?
    @ObservationIgnored private var curveEditStart: Snapshot?
    /// Date de création du trait pendant une modification de courbe : une
    /// copie du trait (même date) garde ainsi ses propres paramètres.
    @ObservationIgnored private var curveEditDate: Date?

    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var recognitionTask: Task<Void, Never>?
    @ObservationIgnored private var hasUnsavedChanges = false
    @ObservationIgnored private var fittedWidth: CGFloat = 0
    @ObservationIgnored private var fitScale: CGFloat = 1
    @ObservationIgnored private(set) var inputMode: InputMode = .draw
    /// Petits points d'encre récents : un double tap au doigt peut en laisser.
    @ObservationIgnored private var recentDots: [Date] = []
    /// Texte déjà reconnu par page (clé : empreinte de l'encre de la page) :
    /// seules les pages modifiées repassent dans Vision.
    @ObservationIgnored private var recognitionCache: [String: [String]] = [:]
    /// Type du dernier contact posé sur le canvas (doigt ou crayon).
    @ObservationIgnored var lastTouchType: UITouch.TouchType = .pencil
    /// Dernière activité du crayon (contact, début ou fin de trait).
    @ObservationIgnored var lastPencilActivity: Date?

    /// Un trait au crayon est en cours (pour le journal des taps).
    var isPencilDrawing: Bool {
        let state = canvas.drawingGestureRecognizer.state
        return lastTouchType == .pencil && (state == .began || state == .changed)
    }
    /// Moment où un trait en cours a été remplacé par une forme.
    @ObservationIgnored private var shapeSnapDate: Date?
    @ObservationIgnored private var zoomBeforeFit: Int?
    @ObservationIgnored private var inkRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var transformStart: TransformStart?
    /// Retire l'aperçu de la sélection une fois l'encre remise en place.
    @ObservationIgnored private var previewClearTask: Task<Void, Never>?
    /// La note était vide à l'ouverture (et bien lue) : si elle l'est encore à
    /// la fermeture, avec son titre par défaut, son fichier est supprimé.
    @ObservationIgnored private let wasBlankAtOpen: Bool
    /// Date de modification du fichier à l'ouverture, puis après chacune de nos
    /// écritures : si elle change, quelqu'un d'autre (une autre fenêtre) a écrit.
    @ObservationIgnored private var knownModificationDate: Date?
    /// `close()` a été appelé : plus de renommage ni de reconnaissance.
    @ObservationIgnored private var isClosed = false
    /// Collages successifs au même endroit : chaque copie est décalée.
    @ObservationIgnored private var pasteCascade: (changeCount: Int, center: CGPoint, count: Int)?
    /// `changeCount` du presse-papiers lors du dernier calcul de `canPaste`.
    @ObservationIgnored private var pasteboardChangeCount: Int?

    private struct TransformStart {
        var snapshot: Snapshot
        var strokes: [PKStroke]
        var remaining: [PKStroke]
        var imageFrames: [UUID: CGRect]
        var bounds: CGRect
    }

    init(url: URL, store: LibraryStore) {
        let loaded = try? NoteFile.load(from: url)
        var file = loaded ?? NoteFile()
        file.pruneDocuments()
        wasBlankAtOpen = loaded?.isBlank == true
        knownModificationDate = Self.modificationDate(of: url)
        let drawing = (try? PKDrawing(data: file.drawing)) ?? PKDrawing()
        savedViewport = url.extendedAttribute(FileAttributes.viewport)
            .flatMap { try? JSONDecoder().decode(SavedViewport.self, from: $0) }

        self.url = url
        self.title = url.deletingPathExtension().lastPathComponent
        self.store = store
        paper = file.paper
        pages = file.pages
        images = file.images
        documents = file.documents
        sources = file.documents.map { PDFSource(data: $0) }
        documentText = file.documentText
        handwrittenText = file.handwrittenText
        handwritingSignature = file.handwritingSignature
        current = Snapshot(drawing: drawing, images: file.images, pages: file.pages, curves: file.functionCurves)
        super.init()

        canvas.drawing = drawing
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.alwaysBounceVertical = true
        canvas.alwaysBounceHorizontal = true
        canvas.isDirectionalLockEnabled = true
        // Le pincement s'arrête net aux limites (pas d'effet élastique au-delà de 400 %).
        canvas.bouncesZoom = false
        canvas.delegate = self
        // Le papier reste blanc et l'encre n'est jamais inversée en mode sombre.
        canvas.overrideUserInterfaceStyle = .light
        underlay.overrideUserInterfaceStyle = .light
        canvas.historyUndoManager.model = self
        refreshPages()
        underlay.setImages(images)

        refreshPasteboardState()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(pasteboardDidChange), name: UIPasteboard.changedNotification, object: nil)
        center.addObserver(self, selector: #selector(pasteboardDidChange), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    var layout: NoteLayout { NoteLayout(pages: pages) }

    var displayTitle: String { title }

    // MARK: - Outils

    /// Applique l'outil choisi dans la barre. `evensWidth` : les traits sont
    /// rendus d'épaisseur constante (monoline).
    func apply(tool: PKTool?, evensWidth: Bool, mode: InputMode) {
        if let tool { canvas.tool = tool }
        self.evensWidth = evensWidth
        if mode != inputMode {
            inputMode = mode
            clearLassoSelection()
        }
        enforceInputMode()
    }

    /// PencilKit peut réactiver le dessin quand on change de politique
    /// (crayon seul / doigt) : avec le lasso ou le laser, il doit rester coupé.
    func enforceInputMode() {
        let enabled = inputMode == .draw
        if canvas.drawingGestureRecognizer.isEnabled != enabled {
            canvas.drawingGestureRecognizer.isEnabled = enabled
        }
    }

    func setDrawingPolicy(_ policy: PKCanvasViewDrawingPolicy) {
        if canvas.drawingPolicy != policy { canvas.drawingPolicy = policy }
        enforceInputMode()
    }

    var canSelectImages: Bool { !images.isEmpty }

    /// Transmet une action de l'Apple Pencil à l'espace de travail.
    func performPencilAction(_ action: PencilAction) {
        if let onPencilAction {
            onPencilAction(action)
        } else if action == .switchEraser {
            onPencilDoubleTap?()
        }
    }

    // MARK: - Annuler / rétablir

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        cancelStrokeInProgress()
        redoStack.append(current)
        restore(previous)
    }

    func redo() {
        TapLog.shared.noteRedo()
        guard let next = redoStack.popLast() else { return }
        cancelStrokeInProgress()
        undoStack.append(current)
        restore(next)
    }

    private func pushUndo(_ snapshot: Snapshot) {
        undoStack.append(snapshot)
        if undoStack.count > 100 { undoStack.removeFirst(undoStack.count - 100) }
        redoStack.removeAll()
        updateUndoState()
    }

    private func restore(_ snapshot: Snapshot) {
        selectedImageID = nil
        lassoSelection = nil
        curveSelection = nil
        recentDots.removeAll()
        setDrawing(snapshot.drawing)
        images = snapshot.images
        pages = snapshot.pages
        current = snapshot
        refreshPages()
        updateUndoState()
        markChanged()
    }

    /// Coupe un trait en cours : sinon PencilKit le terminerait sur l'ancien
    /// dessin et ferait réapparaître ce qu'on vient d'annuler.
    private func cancelStrokeInProgress() {
        let recognizer = canvas.drawingGestureRecognizer
        guard recognizer.isEnabled, recognizer.state == .began || recognizer.state == .changed else { return }
        recognizer.isEnabled = false
        enforceInputMode()
    }

    /// Tap à deux doigts : annule la dernière modification. Si le geste a
    /// laissé un petit point d'encre (dessin au doigt), il est retiré d'abord.
    func undoFromGesture() {
        discardRecentDots()
        let couldUndo = canUndo
        undo()
        gestureFeedback = couldUndo
            ? GestureFeedback(text: "Annulé", symbol: "arrow.uturn.backward")
            : GestureFeedback(text: "Rien à annuler", symbol: "arrow.uturn.backward")
    }

    /// Retire les petits points laissés par un geste au doigt (sans laisser de trace dans l'historique).
    private func discardRecentDots(within seconds: TimeInterval = 0.6) {
        while let last = recentDots.last, Date().timeIntervalSince(last) < seconds, canUndo {
            recentDots.removeLast()
            undo()
            if !redoStack.isEmpty { redoStack.removeLast() }
            updateUndoState()
        }
        recentDots.removeAll()
    }

    private func updateUndoState() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    /// Applique une modification (images, pages…) annulable en une fois.
    private func commit(_ change: (inout Snapshot) -> Void) {
        recentDots.removeAll()
        pushUndo(current)
        var snapshot = current
        snapshot.drawing = canvas.drawing
        change(&snapshot)
        if snapshot.drawing.dataRepresentation() != canvas.drawing.dataRepresentation() {
            setDrawing(snapshot.drawing)
        }
        images = snapshot.images
        pages = snapshot.pages
        current = snapshot
        refreshPages()
        markChanged()
    }

    /// Force PencilKit à redessiner toute l'encre.
    func refreshInk() {
        setDrawing(canvas.drawing)
    }

    /// Après un changement de taille, de marges ou de zoom, PencilKit laisse
    /// parfois des morceaux d'encre non dessinés : on redessine tout peu après
    /// (jamais pendant un trait ou un déplacement au lasso).
    private func scheduleInkRefresh() {
        inkRefreshTask?.cancel()
        inkRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            let state = self.canvas.drawingGestureRecognizer.state
            if state == .began || state == .changed || self.transformStart != nil {
                self.scheduleInkRefresh()
                return
            }
            self.refreshInk()
        }
    }

    private func setDrawing(_ drawing: PKDrawing) {
        isApplyingProgrammaticChange = true
        canvas.drawing = drawing
        isApplyingProgrammaticChange = false
    }

    // MARK: - Mise en page

    private func refreshPages() {
        underlay.setPages(pages, paper: paper, sources: sources)
        updateContentSize()
        syncUnderlay()
    }

    /// Appelé par la vue conteneur à chaque mise en page.
    func layoutCanvas() {
        let size = canvas.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        if abs(size.width - fittedWidth) > 0.5 {
            // Nouvelle largeur (rotation, partage d'écran) : le zoom est absolu,
            // il ne change pas ; on garde le même endroit de la note à l'écran.
            let isFirstLayout = fittedWidth == 0
            let oldZoom = max(canvas.zoomScale, 0.01)
            let anchor = CGPoint(
                x: (canvas.contentOffset.x + fittedWidth / 2) / oldZoom,
                y: canvas.contentOffset.y / oldZoom
            )
            fittedWidth = size.width
            fitScale = Self.clampedZoom(max((size.width - 2 * Self.pageMargin) / NoteLayout.pageWidth, 0.05))
            canvas.minimumZoomScale = Self.zoomRange.lowerBound
            canvas.maximumZoomScale = Self.zoomRange.upperBound
            // Première ouverture : là où l'on en était, sinon le zoom de la note
            // voisine, sinon la page à la largeur du volet.
            let restored = isFirstLayout ? savedViewport : nil
            let zoom = Self.clampedZoom(isFirstLayout
                ? (restored.map { CGFloat($0.zoom) } ?? initialZoomScale ?? fitScale)
                : oldZoom)
            canvas.zoomScale = zoom
            updateInsets()
            updateContentSize()
            if let restored {
                canvas.contentOffset = clamped(CGPoint(x: CGFloat(restored.x) * zoom, y: CGFloat(restored.y) * zoom))
            } else {
                canvas.contentOffset = isFirstLayout
                    ? CGPoint(x: -Self.pageMargin, y: -Self.pageMargin)
                    : clamped(CGPoint(x: anchor.x * zoom - size.width / 2, y: anchor.y * zoom))
            }
            scheduleInkRefresh()
        } else {
            updateInsets()
            updateContentSize()
        }
        syncUnderlay()
    }

    /// Espace libre autour des pages, pour se promener au-delà des bords.
    private func updateInsets() {
        let size = canvas.bounds.size
        let horizontal = (size.width * Self.freeSpace).rounded()
        let vertical = (size.height * Self.freeSpace).rounded()
        let insets = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
        if canvas.contentInset != insets {
            canvas.contentInset = insets
            scheduleInkRefresh()
        }
    }

    private func updateContentSize() {
        let zoom = canvas.zoomScale
        guard zoom > 0 else { return }
        let size = CGSize(width: NoteLayout.pageWidth * zoom, height: layout.totalHeight * zoom)
        if canvas.contentSize != size { canvas.contentSize = size }
    }

    /// Garde un décalage dans les limites du défilement.
    private func clamped(_ offset: CGPoint) -> CGPoint {
        let insets = canvas.contentInset
        let size = canvas.bounds.size
        let content = canvas.contentSize
        let minX = -insets.left, maxX = max(minX, content.width + insets.right - size.width)
        let minY = -insets.top, maxY = max(minY, content.height + insets.bottom - size.height)
        return CGPoint(x: min(max(offset.x, minX), maxX), y: min(max(offset.y, minY), maxY))
    }

    private func syncUnderlay() {
        underlay.update(offset: canvas.contentOffset, zoomScale: canvas.zoomScale)
        let visibleMid = (canvas.contentOffset.y + canvas.bounds.height / 3) / max(canvas.zoomScale, 0.01)
        let page = layout.pageIndex(at: visibleMid)
        if page != currentPage { currentPage = page }
        let percent = Int((canvas.zoomScale * 100).rounded())
        if percent != zoomPercent { zoomPercent = percent }
        if selectedImageID != nil || lassoSelection != nil || curveSelection != nil || formula != nil { publishViewport() }
    }

    // MARK: - Zoom

    /// Zoome en gardant fixe le point indiqué (par défaut le centre de l'écran).
    func setZoom(percent: Int, around viewPoint: CGPoint? = nil) {
        guard fittedWidth > 0 else { return }
        let size = canvas.bounds.size
        let anchor = viewPoint ?? CGPoint(x: size.width / 2, y: size.height / 2)
        let oldZoom = max(canvas.zoomScale, 0.01)
        let content = CGPoint(
            x: (canvas.contentOffset.x + anchor.x) / oldZoom,
            y: (canvas.contentOffset.y + anchor.y) / oldZoom
        )
        let zoom = Self.clampedZoom(CGFloat(percent) / 100)
        canvas.zoomScale = zoom
        updateContentSize()
        canvas.contentOffset = clamped(CGPoint(x: content.x * zoom - anchor.x, y: content.y * zoom - anchor.y))
        syncUnderlay()
        scheduleInkRefresh()
    }

    /// Double tap au doigt : largeur du volet ↔ zoom précédent (deux fois
    /// plus grand par défaut), autour du doigt.
    func toggleZoom(atViewPoint point: CGPoint) {
        discardRecentDots()
        if abs(canvas.zoomScale - fitScale) > 0.02 {
            zoomBeforeFit = zoomPercent
            fitToWidth()
        } else {
            setZoom(percent: zoomBeforeFit ?? Int((fitScale * 200).rounded()), around: point)
        }
    }

    /// Retient sur le fichier là où l'on en est (attribut étendu : ne touche
    /// pas au contenu, donc ni à la synchronisation ni à la date de modification).
    private func storeViewport() {
        guard hasLaidOut, !isClosed else { return }
        let zoom = max(canvas.zoomScale, 0.01)
        let value = SavedViewport(
            x: Double(canvas.contentOffset.x / zoom),
            y: Double(canvas.contentOffset.y / zoom),
            zoom: Double(zoom)
        )
        guard value != savedViewport, let data = try? JSONEncoder().encode(value) else { return }
        savedViewport = value
        url.setExtendedAttribute(FileAttributes.viewport, data: data)
    }

    /// Le volet a déjà été mis en page (son zoom est significatif).
    var hasLaidOut: Bool { fittedWidth > 0 }

    static func clampedZoom(_ zoom: CGFloat) -> CGFloat {
        min(max(zoom, zoomRange.lowerBound), zoomRange.upperBound)
    }

    func zoomIn() {
        setZoom(percent: Self.zoomSteps.first { $0 > zoomPercent } ?? Self.zoomSteps.last ?? 400)
    }

    func zoomOut() {
        setZoom(percent: Self.zoomSteps.last { $0 < zoomPercent } ?? Self.zoomSteps.first ?? 25)
    }

    /// Page ajustée à la largeur du volet et recentrée.
    func fitToWidth() {
        guard fittedWidth > 0 else { return }
        let top = (canvas.contentOffset.y + Self.pageMargin) / max(canvas.zoomScale, 0.01)
        canvas.zoomScale = fitScale
        updateContentSize()
        canvas.contentOffset = clamped(CGPoint(x: -Self.pageMargin, y: top * fitScale - Self.pageMargin))
        syncUnderlay()
        scheduleInkRefresh()
    }

    private func publishViewport() {
        let value = Viewport(offset: canvas.contentOffset, zoom: canvas.zoomScale)
        if value != viewport { viewport = value }
    }

    /// Centre de la zone visible, en coordonnées de la note.
    private var visibleCenter: CGPoint {
        let zoom = max(canvas.zoomScale, 0.01)
        return CGPoint(
            x: (canvas.contentOffset.x + canvas.bounds.width / 2) / zoom,
            y: (canvas.contentOffset.y + canvas.bounds.height / 2) / zoom
        )
    }

    func scrollToPage(_ index: Int) {
        guard layout.frames.indices.contains(index) else { return }
        let y = layout.frames[index].minY * canvas.zoomScale - Self.pageMargin
        canvas.setContentOffset(clamped(CGPoint(x: canvas.contentOffset.x, y: y)), animated: true)
    }

    // MARK: - PKCanvasViewDelegate

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        if lastTouchType == .pencil { lastPencilActivity = Date() }
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        if lastTouchType == .pencil { lastPencilActivity = Date() }
        selectedImageID = nil
        lassoSelection = nil
        curveSelection = nil
        onActivate?()
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !isApplyingProgrammaticChange else { return }
        // Rien n'a vraiment changé (dessin réaffiché pour le rafraîchir).
        if Self.sameStrokes(canvas.drawing, current.drawing) { return }
        // Le trait qui vient de devenir une forme ne doit pas réapparaître.
        if let date = shapeSnapDate, Date().timeIntervalSince(date) < 2,
           canvas.drawing.strokes.count == current.drawing.strokes.count + 1 {
            shapeSnapDate = nil
            setDrawing(current.drawing)
            return
        }
        // PencilKit a parfois ajouté le nouveau trait à une ancienne version du
        // dessin (juste après une annulation) : on ne garde que le nouveau trait.
        if inputMode == .draw, canvas.tool is PKInkingTool {
            let known = Set(current.drawing.strokes.map(\.path.creationDate))
            let fresh = canvas.drawing.strokes.filter { !known.contains($0.path.creationDate) }
            let stale = fresh.count > 1 || canvas.drawing.strokes.count != current.drawing.strokes.count + fresh.count
            if stale, let newest = fresh.max(by: { $0.path.creationDate < $1.path.creationDate }) {
                setDrawing(PKDrawing(strokes: current.drawing.strokes + [newest]))
            }
        }
        if inputMode != .draw {
            // Le lasso ou le laser n'écrivent jamais : on retire tout trait parasite.
            enforceInputMode()
            if canvas.drawing.strokes.count != current.drawing.strokes.count {
                setDrawing(current.drawing)
            }
            return
        }
        let previous = current
        pushUndo(previous)
        current.drawing = canvas.drawing

        lassoSelection = nil
        let addedOneStroke = canvas.drawing.strokes.count == previous.drawing.strokes.count + 1
        // Seuls les petits points laissés par un doigt sont parasites : un
        // point sur un i ou un accent au crayon ne doit jamais être retiré.
        if addedOneStroke, lastTouchType == .direct, let stroke = canvas.drawing.strokes.last,
           max(stroke.renderBounds.width, stroke.renderBounds.height) < 14 {
            recentDots.append(Date())
        } else {
            recentDots.removeAll()
        }

        // Monoline : même épaisseur quelle que soit l'inclinaison ou la pression.
        // On garde l'épaisseur vue pendant le tracé (taille médiane du trait),
        // pour que le trait ne change pas de taille quand on lève le crayon.
        if evensWidth,
           canvas.drawing.strokes.count == previous.drawing.strokes.count + 1,
           let stroke = canvas.drawing.strokes.last,
           stroke.ink.inkType == .monoline,
           let even = Self.evened(stroke) {
            var strokes = canvas.drawing.strokes
            strokes[strokes.count - 1] = even
            let drawing = PKDrawing(strokes: strokes)
            setDrawing(drawing)
            current.drawing = drawing
        }
        if addedOneStroke, let tool = canvas.tool as? PKInkingTool, let stroke = canvas.drawing.strokes.last {
            rememberPointSize(of: stroke, tool: tool)
        }

        addPageIfWritingOnLastPage()
        markChanged()
    }

    /// Le trait avec la même taille en chaque point (la taille médiane de ses
    /// points), ou nil s'il est déjà uniforme : on évite alors de redessiner.
    /// Mêmes traits, au même endroit (comparaison rapide, sans tout encoder).
    static func sameStrokes(_ a: PKDrawing, _ b: PKDrawing) -> Bool {
        guard a.strokes.count == b.strokes.count else { return false }
        return zip(a.strokes, b.strokes).allSatisfy { x, y in
            x.path.creationDate == y.path.creationDate && x.path.count == y.path.count && x.renderBounds == y.renderBounds
                && x.ink.inkType == y.ink.inkType && x.ink.color == y.ink.color
        }
    }

    static func evened(_ stroke: PKStroke) -> PKStroke? {
        let sizes = stroke.path.map(\.size)
        guard sizes.count >= 2 else { return nil }
        let widths = sizes.map(\.width).sorted()
        let heights = sizes.map(\.height).sorted()
        let median = CGSize(width: widths[widths.count / 2], height: heights[heights.count / 2])
        guard median.width > 0 else { return nil }
        let spread = sizes.map { abs($0.width - median.width) }.max() ?? 0
        guard spread / median.width > 0.02 else { return nil }
        let points = stroke.path.map { point in
            PKStrokePoint(
                location: point.location, timeOffset: point.timeOffset, size: median,
                opacity: point.opacity, force: point.force, azimuth: point.azimuth, altitude: point.altitude
            )
        }
        let path = PKStrokePath(controlPoints: points, creationDate: stroke.path.creationDate)
        return PKStroke(ink: stroke.ink, path: path, transform: stroke.transform, mask: stroke.mask)
    }

    /// Comme dans un cahier : écrire en bas de la dernière page en ajoute une nouvelle.
    private func addPageIfWritingOnLastPage() {
        guard let last = pages.last, last.isPaper, let lastFrame = layout.frames.last else { return }
        let bounds = canvas.drawing.bounds
        guard !bounds.isNull, bounds.maxY > lastFrame.minY + lastFrame.height * 0.66 else { return }
        pages.append(.paper)
        current.pages = pages
        refreshPages()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { syncUnderlay() }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { syncUnderlay() }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        updateContentSize()
        syncUnderlay()
        storeViewport()
    }

    // Fin d'un défilement : on retient l'endroit (survit à une fermeture forcée).
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { storeViewport() }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { storeViewport() }
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { storeViewport() }

    // MARK: - Images

    private func contentPoint(fromViewPoint point: CGPoint) -> CGPoint {
        let zoom = max(canvas.zoomScale, 0.01)
        return CGPoint(x: (point.x + canvas.contentOffset.x) / zoom, y: (point.y + canvas.contentOffset.y) / zoom)
    }

    func image(atViewPoint point: CGPoint) -> UUID? {
        let p = contentPoint(fromViewPoint: point)
        return images.last { $0.frame.contains(p) }?.id
    }

    func selectImage(atViewPoint point: CGPoint) {
        selectedImageID = image(atViewPoint: point)
        if selectedImageID != nil { curveSelection = nil }
    }

    /// Rectangle d'une image dans le repère du volet.
    func viewRect(for frame: CGRect) -> CGRect {
        CGRect(
            x: frame.minX * viewport.zoom - viewport.offset.x,
            y: frame.minY * viewport.zoom - viewport.offset.y,
            width: frame.width * viewport.zoom,
            height: frame.height * viewport.zoom
        )
    }

    var selectedImage: NoteImage? {
        selectedImageID.flatMap { id in images.first { $0.id == id } }
    }

    /// Insère une image centrée sur `center` (coordonnées de la note), par
    /// défaut au centre de l'écran.
    func insertImage(_ image: UIImage, at center: CGPoint? = nil) {
        guard image.size.width > 0, image.size.height > 0 else { return }
        let hasAlpha = image.cgImage.map { cg in
            ![.none, .noneSkipFirst, .noneSkipLast].contains(cg.alphaInfo)
        } ?? true
        guard let data = hasAlpha ? image.pngData() : image.jpegData(compressionQuality: 0.88) else { return }

        let maxWidth = NoteLayout.pageWidth * 0.7
        let maxHeight: CGFloat = 700
        let factor = min(1, maxWidth / image.size.width, maxHeight / image.size.height)
        let size = CGSize(width: image.size.width * factor, height: image.size.height * factor)
        let center = center ?? visibleCenter
        let x = min(max(center.x - size.width / 2, 0), NoteLayout.pageWidth - size.width)
        let item = NoteImage(data: data, frame: CGRect(origin: CGPoint(x: x, y: center.y - size.height / 2), size: size))
        commit { $0.images.append(item) }
        selectedImageID = item.id
    }

    func beginImageEdit() {
        imageEditStart = current
    }

    /// Déplacement / redimensionnement en direct ; `endImageEdit` l'enregistre.
    func setFrame(_ frame: CGRect, ofImage id: UUID) {
        guard let index = images.firstIndex(where: { $0.id == id }) else { return }
        images[index].frame = frame
        current.images = images
    }

    func endImageEdit() {
        if let start = imageEditStart, start.images != images {
            pushUndo(start)
            markChanged()
        }
        imageEditStart = nil
    }

    func deleteSelectedImage() {
        guard let id = selectedImageID else { return }
        selectedImageID = nil
        commit { $0.images.removeAll { $0.id == id } }
    }

    func copySelectedImage() {
        guard let item = selectedImage else { return }
        writeToPasteboard(InkClipboard(strokes: [], images: [item], bounds: item.frame),
                          image: (item.data, InkClipboard.imageTypeIdentifier(for: item.data)))
    }

    // MARK: - Pages

    func addPage(after index: Int? = nil) {
        let position = min((index ?? pages.count - 1) + 1, pages.count)
        insertPages([.paper], at: position)
        scrollToPage(position)
    }

    func insertPDF(_ data: Data) -> Bool {
        let documentIndex = documents.count
        guard let result = PDFImport.pages(for: data, documentIndex: documentIndex) else { return false }
        documents.append(data)
        sources.append(PDFSource(data: data))
        if !result.text.isEmpty {
            documentText += (documentText.isEmpty ? "" : "\n") + result.text
        }
        let isBlankNote = canvas.drawing.strokes.isEmpty && images.isEmpty && pages.allSatisfy(\.isPaper) && pages.count <= 2
        if isBlankNote {
            commit { $0.pages = result.pages }
            scrollToPage(0)
        } else {
            let position = min(currentPage + 1, pages.count)
            insertPages(result.pages, at: position)
            scrollToPage(position)
        }
        return true
    }

    /// Insère des pages et décale vers le bas l'encre et les images qui suivent.
    private func insertPages(_ newPages: [NotePage], at position: Int) {
        let layout = layout
        let top = position < layout.frames.count ? layout.frames[position].minY : layout.totalHeight + NoteLayout.gap
        let shift = newPages.reduce(0) { $0 + $1.height + NoteLayout.gap }
        commit { snapshot in
            snapshot.drawing = Self.shifting(snapshot.drawing, below: top - NoteLayout.gap / 2, by: shift)
            snapshot.images = snapshot.images.map { item in
                var item = item
                if item.frame.midY >= top - NoteLayout.gap / 2 { item.frame.origin.y += shift }
                return item
            }
            snapshot.pages.insert(contentsOf: newPages, at: position)
        }
    }

    func deletePage(_ index: Int) {
        guard pages.count > 1, layout.frames.indices.contains(index) else { return }
        let frame = layout.frames[index]
        let zone = frame.insetBy(dx: -10_000, dy: -NoteLayout.gap / 2)
        let shift = -(frame.height + NoteLayout.gap)
        commit { snapshot in
            let kept = snapshot.drawing.strokes.filter { !zone.contains(CGPoint(x: zone.midX, y: $0.renderBounds.midY)) }
            snapshot.drawing = Self.shifting(PKDrawing(strokes: kept), below: zone.maxY, by: shift)
            snapshot.images = snapshot.images
                .filter { !zone.contains(CGPoint(x: zone.midX, y: $0.frame.midY)) }
                .map { item in
                    var item = item
                    if item.frame.midY >= zone.maxY { item.frame.origin.y += shift }
                    return item
                }
            snapshot.pages.remove(at: index)
        }
    }

    private static func shifting(_ drawing: PKDrawing, below y: CGFloat, by dy: CGFloat) -> PKDrawing {
        let strokes = drawing.strokes.map { stroke -> PKStroke in
            guard stroke.renderBounds.midY >= y else { return stroke }
            var moved = stroke
            moved.transform = stroke.transform.concatenating(CGAffineTransform(translationX: 0, y: dy))
            return moved
        }
        return PKDrawing(strokes: strokes)
    }

    // MARK: - Capture d'écran

    /// Capture une zone exprimée dans le repère du volet.
    func capture(viewRect: CGRect) -> CapturedImage? {
        let zoom = max(canvas.zoomScale, 0.01)
        let offset = canvas.contentOffset
        let contentRect = CGRect(
            x: (viewRect.minX + offset.x) / zoom,
            y: (viewRect.minY + offset.y) / zoom,
            width: viewRect.width / zoom,
            height: viewRect.height / zoom
        ).intersection(CGRect(x: 0, y: -10_000, width: NoteLayout.pageWidth, height: 10_000_000))
        guard !contentRect.isNull, contentRect.width >= 1, contentRect.height >= 1 else { return nil }
        let scale = max(2, zoom * canvas.traitCollection.displayScale)
        let image = renderer.image(of: contentRect, scale: scale)
        return CapturedImage(image: image, title: "Capture – \(title)", sourceID: id)
    }

    func captureVisibleArea() -> CapturedImage? {
        capture(viewRect: canvas.bounds.inset(by: UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)))
    }

    var renderer: NoteRenderer {
        NoteRenderer(file: makeFile(drawingData: Data()), drawing: canvas.drawing, sources: sources)
    }

    // MARK: - Sauvegarde

    private func markChanged() {
        hasUnsavedChanges = true
        if saveState != .pending { saveState = .pending }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            // Le fichier entier (PDF compris) est réécrit : on attend une vraie
            // pause. La fermeture et le passage en arrière-plan enregistrent tout de suite.
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    private func makeFile(drawingData: Data) -> NoteFile {
        var file = NoteFile()
        file.paper = paper
        file.drawing = drawingData
        file.pages = pages
        file.images = images
        file.documents = documents
        file.documentText = documentText
        file.handwrittenText = handwrittenText
        file.handwritingSignature = handwritingSignature
        // Seules les courbes dont le trait existe encore (ni effacé, ni gommé).
        let strokes = canvas.drawing.strokes
        file.functionCurves = current.curves.filter { record in strokes.contains(where: record.matches) }
        return file
    }

    func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        defer { storeViewport() }
        guard hasUnsavedChanges else {
            if saveState == .pending { saveState = .saved }
            return
        }
        let drawingData = canvas.drawing.dataRepresentation()
        do {
            try makeFile(drawingData: drawingData).write(to: url)
            knownModificationDate = Self.modificationDate(of: url)
            hasUnsavedChanges = false
            saveState = .saved
            lastSaveDate = .now
        } catch {
            saveState = .failed
            store?.report("La note n'a pas pu être enregistrée", error: error)
        }
        scheduleRecognition(drawingData: drawingData)
    }

    /// Reconnaît l'écriture quelques secondes après la dernière modification.
    private func scheduleRecognition(drawingData: Data) {
        // Note fermée : `close()` s'occupe de la dernière reconnaissance.
        guard !isClosed else { return }
        let signature = HandwritingRecognizer.signature(of: drawingData)
        guard signature != handwritingSignature else { return }
        recognitionTask?.cancel()
        let drawing = canvas.drawing
        let layout = layout
        let cache = recognitionCache
        recognitionTask = Task { [weak self] in
            // Sert à la recherche, pas pendant l'écriture : on attend une longue
            // pause (la fermeture de la note fait de toute façon un dernier passage).
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            let (text, newCache) = await HandwritingRecognizer.recognize(drawing: drawing, layout: layout, cache: cache)
            guard !Task.isCancelled, let self else { return }
            self.recognitionCache = newCache
            self.handwrittenText = text
            self.handwritingSignature = signature
            self.hasUnsavedChanges = true
            self.saveNow()
        }
    }

    func commitTitle() {
        // Idempotent : après la fermeture (titre déjà validé par `close()`,
        // fichier renommé ou jeté), la perte du focus ne renomme plus rien.
        guard !isClosed else { return }
        let current = url.deletingPathExtension().lastPathComponent
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            title = current
            return
        }
        if trimmed != title { title = trimmed }
        guard title != current else { return }
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            title = current
            return
        }
        saveNow()
        if let store, let newURL = store.rename(url, to: title) {
            url = newURL
            title = newURL.deletingPathExtension().lastPathComponent
            onRenamed?()
        } else {
            title = current
        }
    }

    /// Rien dans la note : ni encre, ni image, ni PDF, une seule feuille.
    var isBlank: Bool {
        canvas.drawing.strokes.isEmpty && images.isEmpty && documents.isEmpty
            && pages.count == 1 && pages[0].isPaper
    }

    func close() {
        guard !isClosed else { return }
        // Titre tapé mais pas encore validé (⌘W, bouton retour) : il compte
        // avant de décider de jeter la note ou de lui donner un titre automatique.
        // L'espace de travail met à jour `editingURLs` après la fermeture.
        onRenamed = nil
        if title != url.deletingPathExtension().lastPathComponent { commitTitle() }
        storeViewport()
        isClosed = true
        recognitionTask?.cancel()
        NotificationCenter.default.removeObserver(self)
        undoStack.removeAll()
        redoStack.removeAll()

        // Ouverte puis fermée sans rien écrire : on ne la garde pas.
        let name = url.deletingPathExtension().lastPathComponent
        if wasBlankAtOpen, isBlank, NoteFile.isDefaultTitle(name) {
            saveTask?.cancel()
            saveTask = nil
            // Une autre fenêtre a pu écrire dans la même note : on relit le
            // fichier, et on n'y touche pas (pas même pour y écrire du vide)
            // s'il a changé depuis notre dernière lecture ou écriture.
            guard Self.modificationDate(of: url) == knownModificationDate else {
                hasUnsavedChanges = false
                return
            }
            // Encre écrite puis annulée : le fichier contient encore l'ancien état.
            if hasUnsavedChanges { saveNow() }
            hasUnsavedChanges = false
            if Self.canDiscardBlankNote(at: url, knownModificationDate: knownModificationDate) {
                // À la corbeille (récupérable), sans message.
                store?.moveToTrash([url])
            }
            return
        }

        saveNow()
        let drawingData = canvas.drawing.dataRepresentation()
        let signature = HandwritingRecognizer.signature(of: drawingData)
        if signature == handwritingSignature {
            Self.autoTitle(url: url, recognizedText: handwrittenText, store: store)
        } else {
            // Dernière reconnaissance après la fermeture, sans bloquer
            // l'interface ; le titre automatique attend son résultat.
            let url = url
            let drawing = canvas.drawing
            let layout = layout
            let cache = recognitionCache
            Task(priority: .utility) { [weak store] in
                guard let result = await Self.recognize(url: url, drawing: drawing, layout: layout, signature: signature, cache: cache)
                else { return }
                // Écriture finale sur le thread principal, sauf si la note a été
                // rouverte ou modifiée entre-temps (ses traits seraient écrasés).
                let reopened = store?.editingURLs.contains { $0.standardizedFileURL == url.standardizedFileURL } ?? false
                guard !reopened, Self.modificationDate(of: url) == result.modificationDate else { return }
                var file = result.file
                file.handwrittenText = result.text
                file.handwritingSignature = signature
                try? file.write(to: url)
                Self.autoTitle(url: url, recognizedText: result.text, store: store)
            }
        }
    }

    /// Date de modification lue sur le disque (sans cache).
    nonisolated static func modificationDate(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)))?[.modificationDate] as? Date
    }

    /// Une note vide à la fermeture peut être jetée seulement si le fichier
    /// sur le disque est toujours vide et que personne d'autre n'y a écrit
    /// (même date de modification que notre dernière lecture ou écriture).
    nonisolated static func canDiscardBlankNote(file: NoteFile?, modificationDate: Date?, knownModificationDate: Date?) -> Bool {
        guard let file, let modificationDate, let knownModificationDate else { return false }
        return file.isBlank && modificationDate == knownModificationDate
    }

    nonisolated static func canDiscardBlankNote(at url: URL, knownModificationDate: Date?) -> Bool {
        canDiscardBlankNote(
            file: try? NoteFile.load(from: url),
            modificationDate: modificationDate(of: url),
            knownModificationDate: knownModificationDate
        )
    }

    /// Note fermée encore « Note sans titre… » : elle prend pour titre les
    /// premiers mots reconnus (sans écraser une autre note).
    private static func autoTitle(url: URL, recognizedText: String, store: LibraryStore?) {
        guard let store,
              NoteFile.isDefaultTitle(url.deletingPathExtension().lastPathComponent),
              !store.editingURLs.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }),
              FileManager.default.fileExists(atPath: url.path(percentEncoded: false)),
              let title = NoteFile.suggestedTitle(fromRecognizedText: recognizedText)
        else { return }
        let name = NoteFile.availableName(title, in: url.deletingLastPathComponent())
        store.rename(url, to: name)
    }

    /// Reconnaît l'écriture et relit le fichier (hors du thread principal) ;
    /// renvoie le texte, le fichier lu et sa date de modification, ou nil si
    /// la note a changé entre-temps. L'écriture se fait ensuite sur le MainActor.
    @concurrent
    nonisolated private static func recognize(
        url: URL, drawing: PKDrawing, layout: NoteLayout, signature: String, cache: [String: [String]]
    ) async -> (text: String, file: NoteFile, modificationDate: Date?)? {
        let (text, _) = await HandwritingRecognizer.recognize(drawing: drawing, layout: layout, cache: cache)
        let date = modificationDate(of: url)
        guard let file = try? NoteFile.load(from: url),
              HandwritingRecognizer.signature(of: file.drawing) == signature
        else { return nil }
        return (text, file, date)
    }
}

// MARK: - Lasso

extension NoteEditorModel {
    /// Entoure des traits et des images (polygone en coordonnées du volet).
    func selectWithLasso(viewPolygon: [CGPoint]) {
        guard viewPolygon.count >= 3 else {
            lassoSelection = nil
            return
        }
        let polygon = CGMutablePath()
        polygon.addLines(between: viewPolygon.map(contentPoint(fromViewPoint:)))
        polygon.closeSubpath()

        // Tout ce que le lasso touche est pris, même en partie : un trait dont
        // un point est entouré ou qui croise le lasso, une image qui le chevauche.
        let lasso = viewPolygon.map(contentPoint(fromViewPoint:))
        let area = polygon.boundingBoxOfPath
        let strokes = canvas.drawing.strokes
        var indices: [Int] = []
        for (index, stroke) in strokes.enumerated() where stroke.renderBounds.intersects(area) {
            let points = stroke.path.map { $0.location.applying(stroke.transform) }
            if Self.touches(points, polygon: polygon, lasso: lasso) { indices.append(index) }
        }
        let imageIDs = Set(images.filter { item in
            let f = item.frame
            let corners = [CGPoint(x: f.minX, y: f.minY), CGPoint(x: f.maxX, y: f.minY), CGPoint(x: f.maxX, y: f.maxY), CGPoint(x: f.minX, y: f.maxY)]
            return f.intersects(area) && (lasso.contains(where: f.contains) || Self.touches(corners + [corners[0]], polygon: polygon, lasso: lasso))
        }.map(\.id))
        let selection = makeSelection(strokeIndices: indices, imageIDs: imageIDs)
        lassoSelection = selection.isEmpty ? nil : selection
        if lassoSelection != nil { curveSelection = nil }
    }

    /// Une ligne brisée touche le lasso : un de ses points est dedans, ou
    /// un de ses segments croise le contour du lasso.
    nonisolated static func touches(_ points: [CGPoint], polygon: CGPath, lasso: [CGPoint]) -> Bool {
        if points.contains(where: { polygon.contains($0) }) { return true }
        guard lasso.count >= 2 else { return false }
        let edges = zip(lasso, lasso.dropFirst() + [lasso[0]])
        for (a, b) in zip(points, points.dropFirst()) {
            for (c, d) in edges where segmentsIntersect(a, b, c, d) { return true }
        }
        return false
    }

    nonisolated private static func segmentsIntersect(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> Bool {
        func cross(_ o: CGPoint, _ p: CGPoint, _ q: CGPoint) -> CGFloat { (p.x - o.x) * (q.y - o.y) - (p.y - o.y) * (q.x - o.x) }
        guard max(a.x, b.x) >= min(c.x, d.x), max(c.x, d.x) >= min(a.x, b.x),
              max(a.y, b.y) >= min(c.y, d.y), max(c.y, d.y) >= min(a.y, b.y) else { return false }
        let d1 = cross(c, d, a), d2 = cross(c, d, b), d3 = cross(a, b, c), d4 = cross(a, b, d)
        return d1 * d2 <= 0 && d3 * d4 <= 0
    }

    func clearLassoSelection() {
        if lassoSelection != nil { lassoSelection = nil }
    }

    private func makeSelection(strokeIndices: [Int], imageIDs: Set<UUID>) -> LassoSelection {
        let strokes = canvas.drawing.strokes
        var bounds = CGRect.null
        for index in strokeIndices where strokes.indices.contains(index) {
            bounds = bounds.union(strokes[index].renderBounds)
        }
        for item in images where imageIDs.contains(item.id) {
            bounds = bounds.union(item.frame)
        }
        return LassoSelection(strokeIndices: strokeIndices, imageIDs: imageIDs, bounds: bounds.isNull ? .zero : bounds)
    }

    private var selectedStrokes: [PKStroke] {
        guard let selection = lassoSelection else { return [] }
        let strokes = canvas.drawing.strokes
        return selection.strokeIndices.filter(strokes.indices.contains).map { strokes[$0] }
    }

    private var selectedImages: [NoteImage] {
        guard let selection = lassoSelection else { return [] }
        return images.filter { selection.imageIDs.contains($0.id) }
    }

    /// Couleur de l'encre sélectionnée, si tous les traits ont la même.
    var selectionInkColor: RGBAColor? {
        let colors = selectedStrokes.map { RGBAColor($0.ink.color) }
        guard let first = colors.first, colors.allSatisfy({ $0.isClose(to: first) }) else { return nil }
        return first
    }

    /// Image de l'encre sélectionnée (pour l'aperçu, la copie ou la reconnaissance).
    func selectionInkImage(scale: CGFloat) -> UIImage? {
        guard let selection = lassoSelection, !selection.strokeIndices.isEmpty else { return nil }
        let rect = PKDrawing(strokes: selectedStrokes).bounds.insetBy(dx: -8, dy: -8)
        return NoteRenderer.inkImage(PKDrawing(strokes: selectedStrokes), rect: rect, scale: scale)
    }

    /// Toute la sélection (encre et images) sur fond blanc.
    func selectionImage(scale: CGFloat = 3) -> UIImage? {
        guard let selection = lassoSelection else { return nil }
        let rect = selection.bounds.insetBy(dx: -8, dy: -8)
        let ink = NoteRenderer.inkImage(PKDrawing(strokes: selectedStrokes), rect: rect, scale: scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: rect.size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: rect.size))
            for item in selectedImages {
                UIImage(data: item.data)?.draw(in: item.frame.offsetBy(dx: -rect.minX, dy: -rect.minY))
            }
            ink.draw(in: CGRect(origin: .zero, size: rect.size))
        }
    }

    // Déplacement et redimensionnement : l'encre sélectionnée est retirée du
    // canvas et montrée en image pendant le geste, puis remise en place.

    func beginSelectionTransform() {
        guard let selection = lassoSelection, transformStart == nil else { return }
        previewClearTask?.cancel()
        selectionPreview = nil
        let strokes = canvas.drawing.strokes
        let chosen = Set(selection.strokeIndices)
        let start = TransformStart(
            snapshot: current,
            strokes: selection.strokeIndices.filter(strokes.indices.contains).map { strokes[$0] },
            remaining: strokes.enumerated().filter { !chosen.contains($0.offset) }.map(\.element),
            imageFrames: Dictionary(uniqueKeysWithValues: selectedImages.map { ($0.id, $0.frame) }),
            bounds: selection.bounds
        )
        transformStart = start
        if !start.strokes.isEmpty {
            let scale = max(2, canvas.zoomScale * canvas.traitCollection.displayScale)
            let image = NoteRenderer.inkImage(PKDrawing(strokes: start.strokes), rect: start.bounds, scale: scale)
            selectionPreview = SelectionPreview(image: image, bounds: start.bounds)
            setDrawing(PKDrawing(strokes: start.remaining))
        }
    }

    /// `transform` : en coordonnées de la note, appliqué depuis le début du geste.
    func updateSelectionTransform(_ transform: CGAffineTransform) {
        guard let start = transformStart else { return }
        let bounds = start.bounds.applying(transform)
        if selectionPreview != nil { selectionPreview?.bounds = bounds }
        // Les images ne sont touchées que si la sélection en contient : les
        // réaffecter redessine toutes celles de la note à chaque mouvement.
        if !start.imageFrames.isEmpty {
            var updated = images
            for index in updated.indices {
                if let frame = start.imageFrames[updated[index].id] {
                    updated[index].frame = frame.applying(transform)
                }
            }
            images = updated
        }
        lassoSelection?.bounds = bounds
    }

    func endSelectionTransform(_ transform: CGAffineTransform) {
        guard let start = transformStart else { return }
        transformStart = nil
        // Agrandissement uniforme : la transformation du trait suffit (l'encre
        // s'épaissit avec). Étirement : les points sont recalculés, pour que
        // l'encre ne s'aplatisse pas dans un sens.
        var curves = start.snapshot.curves
        let stretched = !Self.isUniform(transform)
        let moved = start.strokes.enumerated().map { index, stroke -> PKStroke in
            guard stretched else {
                var stroke = stroke
                stroke.transform = stroke.transform.concatenating(transform)
                return stroke
            }
            return Self.stretched(stroke, by: transform, index: index, curves: &curves)
        }
        let drawing = PKDrawing(strokes: start.remaining + moved)
        setDrawing(drawing)
        updateSelectionTransform(transform)
        let changed = transform != .identity
        if changed {
            recentDots.removeAll()
            pushUndo(start.snapshot)
        }
        current.drawing = drawing
        current.images = images
        current.curves = curves
        let firstMoved = start.remaining.count
        lassoSelection = makeSelection(
            strokeIndices: Array(firstMoved..<(firstMoved + moved.count)),
            imageIDs: Set(start.imageFrames.keys)
        )
        if changed { markChanged() }
        // PencilKit dessine l'encre remise en place un peu plus tard : l'aperçu
        // reste jusque-là, sinon la sélection clignoterait.
        previewClearTask?.cancel()
        previewClearTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            self?.selectionPreview = nil
        }
    }

    /// Même agrandissement en largeur et en hauteur (sans rotation).
    nonisolated static func isUniform(_ t: CGAffineTransform) -> Bool {
        let sx = hypot(t.a, t.b), sy = hypot(t.c, t.d)
        return abs(sx - sy) <= max(sx, sy) * 1e-3
    }

    /// Le trait étiré par `transform` (en coordonnées de la note) : ses
    /// points sont recalculés dans son propre repère, l'épaisseur suit la
    /// moyenne des deux étirements. Une courbe de fonction reste une courbe
    /// de la même famille ; elle prend une nouvelle date de création (une
    /// copie non étirée garde ses propres paramètres).
    nonisolated static func stretched(_ stroke: PKStroke, by transform: CGAffineTransform, index: Int, curves: inout [NoteFunctionCurve]) -> PKStroke {
        let local = stroke.transform.concatenating(transform).concatenating(stroke.transform.inverted())
        let thickness = sqrt(hypot(transform.a, transform.b) * hypot(transform.c, transform.d))
        let points = stroke.path.map { point in
            PKStrokePoint(
                location: point.location.applying(local), timeOffset: point.timeOffset,
                size: CGSize(width: max(0.5, point.size.width * thickness), height: max(0.5, point.size.height * thickness)),
                opacity: point.opacity, force: point.force, azimuth: point.azimuth, altitude: point.altitude
            )
        }
        let record = curves.first { $0.matches(stroke) }
        let date = record == nil ? stroke.path.creationDate : Date().addingTimeInterval(Double(index) * 1e-3)
        let path = PKStrokePath(controlPoints: points, creationDate: date)
        let result = PKStroke(ink: stroke.ink, path: path, transform: stroke.transform, mask: stroke.mask)
        if let curve = record?.curve.transformed(by: local) {
            curves.append(NoteFunctionCurve(stroke: result, curve: curve))
        }
        return result
    }

    /// Remplace les traits sélectionnés (sans changer leur ordre).
    private func modifySelectedStrokes(_ change: (PKStroke) -> PKStroke) {
        guard let selection = lassoSelection, !selection.strokeIndices.isEmpty else { return }
        commit { snapshot in
            var strokes = snapshot.drawing.strokes
            for index in selection.strokeIndices where strokes.indices.contains(index) {
                strokes[index] = change(strokes[index])
            }
            snapshot.drawing = PKDrawing(strokes: strokes)
        }
        lassoSelection = makeSelection(strokeIndices: selection.strokeIndices, imageIDs: selection.imageIDs)
    }

    func recolorSelection(_ color: RGBAColor) {
        modifySelectedStrokes { stroke in
            var color = color
            if stroke.ink.inkType == .marker { color.alpha = stroke.ink.color.cgColor.alpha }
            return PKStroke(ink: PKInk(stroke.ink.inkType, color: color.uiColor), path: stroke.path, transform: stroke.transform, mask: stroke.mask)
        }
    }

    /// Épaisseur multipliée par `factor` (taille de chaque point).
    func scaleSelectionThickness(by factor: CGFloat) {
        modifySelectedStrokes { stroke in
            let points = stroke.path.map { point in
                PKStrokePoint(
                    location: point.location, timeOffset: point.timeOffset,
                    size: CGSize(width: max(0.5, point.size.width * factor), height: max(0.5, point.size.height * factor)),
                    opacity: point.opacity, force: point.force, azimuth: point.azimuth, altitude: point.altitude
                )
            }
            let path = PKStrokePath(controlPoints: points, creationDate: stroke.path.creationDate)
            return PKStroke(ink: stroke.ink, path: path, transform: stroke.transform, mask: stroke.mask)
        }
    }

    /// Une sélection au lasso ou une image sélectionnée.
    var hasSelection: Bool { lassoSelection != nil || selectedImageID != nil }

    /// Supprime la sélection du lasso, ou à défaut l'image sélectionnée.
    func deleteSelection() {
        guard let selection = lassoSelection else {
            deleteSelectedImage()
            return
        }
        let chosen = Set(selection.strokeIndices)
        lassoSelection = nil
        commit { snapshot in
            snapshot.drawing = PKDrawing(strokes: snapshot.drawing.strokes.enumerated().filter { !chosen.contains($0.offset) }.map(\.element))
            snapshot.images.removeAll { selection.imageIDs.contains($0.id) }
        }
    }

    func duplicateSelection() {
        guard let selection = lassoSelection else { return }
        insert(strokes: selectedStrokes, images: selectedImages, from: selection.bounds,
               at: CGPoint(x: selection.bounds.midX + 24, y: selection.bounds.midY + 24))
    }

    // MARK: Presse-papiers

    /// Copie la sélection (ou l'image sélectionnée) : encre modifiable pour
    /// Super Note, et image pour les autres apps.
    func copySelection() {
        if let selection = lassoSelection {
            let png = selectionImage()?.pngData()
            writeToPasteboard(InkClipboard(strokes: selectedStrokes, images: selectedImages, bounds: selection.bounds),
                              image: png.map { ($0, "public.png") })
        } else if selectedImageID != nil {
            copySelectedImage()
        } else {
            return
        }
        gestureFeedback = GestureFeedback(text: "Copié", symbol: "doc.on.doc")
    }

    func cutSelection() {
        guard hasSelection else { return }
        copySelection()
        deleteSelection()
        gestureFeedback = GestureFeedback(text: "Coupé", symbol: "scissors")
    }

    /// Colle l'encre de Super Note (sinon une image) centrée sur `point`
    /// (repère du volet), par défaut au centre de l'écran.
    func paste(atViewPoint point: CGPoint? = nil) {
        let board = UIPasteboard.general
        // Rien de collable (texte seul, vide…) : on ne lit rien, pas de demande d'autorisation.
        if board.contains(pasteboardTypes: [InkClipboard.pasteboardType]),
           let data = board.data(forPasteboardType: InkClipboard.pasteboardType),
           let clip = InkClipboard.decoded(from: data), !clip.isEmpty {
            selectedImageID = nil
            let center = point.map(contentPoint(fromViewPoint:)) ?? cascadedPasteCenter(changeCount: board.changeCount)
            insert(strokes: clip.strokes, images: clip.images, from: clip.bounds, at: center)
        } else if board.hasImages, let image = board.image {
            lassoSelection = nil
            let center = point.map(contentPoint(fromViewPoint:)) ?? cascadedPasteCenter(changeCount: board.changeCount)
            insertImage(image, at: center)
        }
    }

    /// Centre de l'écran, décalé à chaque nouveau collage du même contenu.
    private func cascadedPasteCenter(changeCount: Int) -> CGPoint {
        let center = visibleCenter
        var count = 0
        if let last = pasteCascade, last.changeCount == changeCount,
           hypot(last.center.x - center.x, last.center.y - center.y) < 1 {
            count = last.count + 1
        }
        pasteCascade = (changeCount, center, count)
        let step = CGFloat(count) * 24
        return CGPoint(x: center.x + step, y: center.y + step)
    }

    func writeToPasteboard(_ clip: InkClipboard, image: (data: Data, type: String)?) {
        var item: [String: Any] = [:]
        if let data = try? clip.encoded() { item[InkClipboard.pasteboardType] = data }
        if let image { item[image.type] = image.data }
        guard !item.isEmpty else { return }
        UIPasteboard.general.setItems([item])
        refreshPasteboardState()
    }

    @objc func pasteboardDidChange() {
        refreshPasteboardState()
    }

    /// Simple détection (sans lire le contenu, donc sans demande d'autorisation).
    func refreshPasteboardState() {
        let board = UIPasteboard.general
        pasteboardChangeCount = board.changeCount
        let hasInk = board.contains(pasteboardTypes: [InkClipboard.pasteboardType])
        let canPaste = hasInk || board.hasImages
        if hasInk != hasInkOnPasteboard { hasInkOnPasteboard = hasInk }
        if canPaste != self.canPaste { self.canPaste = canPaste }
    }

    /// `canPaste`, revérifié si le presse-papiers a changé depuis : une copie
    /// faite dans une autre app visible (Split View) n'envoie pas
    /// `changedNotification`. `changeCount`, `contains(pasteboardTypes:)` et
    /// `hasImages` ne lisent pas le contenu (pas de demande d'autorisation).
    var pasteboardCanPaste: Bool {
        let board = UIPasteboard.general
        guard board.changeCount != pasteboardChangeCount else { return canPaste }
        return board.contains(pasteboardTypes: [InkClipboard.pasteboardType]) || board.hasImages
    }

    /// Contenu de la sélection, pour l'envoyer dans une autre note.
    var selectionContent: (strokes: [PKStroke], images: [NoteImage], bounds: CGRect)? {
        guard let selection = lassoSelection else { return nil }
        return (selectedStrokes, selectedImages, selection.bounds)
    }

    /// Ajoute des traits et des images centrés sur `center` (par défaut le
    /// centre de l'écran), puis les sélectionne.
    func insert(strokes: [PKStroke], images newImages: [NoteImage], from bounds: CGRect, at center: CGPoint? = nil) {
        let target = center ?? visibleCenter
        let shift = CGAffineTransform(translationX: target.x - bounds.midX, y: target.y - bounds.midY)
        let moved = strokes.map { stroke -> PKStroke in
            var stroke = stroke
            stroke.transform = stroke.transform.concatenating(shift)
            return stroke
        }
        let copies = newImages.map { NoteImage(data: $0.data, frame: $0.frame.applying(shift)) }
        let first = canvas.drawing.strokes.count
        commit { snapshot in
            snapshot.drawing = PKDrawing(strokes: snapshot.drawing.strokes + moved)
            snapshot.images += copies
        }
        lassoSelection = makeSelection(strokeIndices: Array(first..<(first + moved.count)), imageIDs: Set(copies.map(\.id)))
    }

    /// Rectangle de la sélection dans le repère du volet.
    var selectionViewRect: CGRect? {
        lassoSelection.map { viewRect(for: $0.bounds) }
    }
}

// MARK: - Organisation des pages

extension NoteEditorModel {
    /// Recompose la note : `order` liste, pour chaque nouvelle page, l'index de
    /// la page d'origine (un index répété = page dupliquée, absent = supprimée).
    /// L'encre et les images suivent leur page.
    func reorderPages(_ order: [Int]) {
        let oldLayout = layout
        guard !order.isEmpty, order.allSatisfy(oldLayout.frames.indices.contains) else { return }
        let newPages = order.map { pages[$0] }
        let newLayout = NoteLayout(pages: newPages)

        let strokes = canvas.drawing.strokes
        let strokePage = strokes.map { oldLayout.pageIndex(at: $0.renderBounds.midY) }
        let imagePage = images.map { oldLayout.pageIndex(at: $0.frame.midY) }

        var newStrokes: [PKStroke] = []
        var newImages: [NoteImage] = []
        var used = Set<Int>()
        for (newIndex, oldIndex) in order.enumerated() {
            let dy = newLayout.frames[newIndex].minY - oldLayout.frames[oldIndex].minY
            let shift = CGAffineTransform(translationX: 0, y: dy)
            let isCopy = used.contains(oldIndex)
            used.insert(oldIndex)
            for (i, stroke) in strokes.enumerated() where strokePage[i] == oldIndex {
                var stroke = stroke
                stroke.transform = stroke.transform.concatenating(shift)
                newStrokes.append(stroke)
            }
            for (i, item) in images.enumerated() where imagePage[i] == oldIndex {
                let frame = item.frame.offsetBy(dx: 0, dy: dy)
                newImages.append(isCopy ? NoteImage(data: item.data, frame: frame) : NoteImage(id: item.id, data: item.data, frame: frame))
            }
        }
        lassoSelection = nil
        selectedImageID = nil
        curveSelection = nil
        commit { snapshot in
            snapshot.drawing = PKDrawing(strokes: newStrokes)
            snapshot.images = newImages
            snapshot.pages = newPages
        }
    }

    func movePage(from source: Int, to destination: Int) {
        var order = Array(pages.indices)
        guard order.indices.contains(source), source != destination else { return }
        let page = order.remove(at: source)
        order.insert(page, at: min(max(destination, 0), order.count))
        reorderPages(order)
    }

    func duplicatePage(_ index: Int) {
        var order = Array(pages.indices)
        guard order.indices.contains(index) else { return }
        order.insert(index, at: index + 1)
        reorderPages(order)
    }

    /// Miniature d'une page (fond, images et encre).
    func pageThumbnail(_ index: Int, width: CGFloat, using renderer: NoteRenderer) -> UIImage? {
        guard renderer.layout.frames.indices.contains(index) else { return nil }
        let frame = renderer.layout.frames[index]
        return renderer.image(of: frame, scale: width / frame.width)
    }
}

// MARK: - Formes parfaites

extension NoteEditorModel {
    /// Le crayon est tenu immobile : si le tracé en cours (en coordonnées du
    /// volet) ressemble à une forme, le trait est annulé et remplacé tout de
    /// suite par la forme nette.
    func snapShapeNow(viewPoints: [CGPoint]) -> Bool {
        guard inputMode == .draw, let tool = canvas.tool as? PKInkingTool, viewPoints.count >= 3 else { return false }
        let size = referencePointSize(for: tool)
        let points = viewPoints.enumerated().map { index, point in
            PKStrokePoint(
                location: contentPoint(fromViewPoint: point), timeOffset: Double(index) * 0.01, size: size,
                opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2
            )
        }
        let ink = PKInk(tool.inkType, color: tool.color)
        let raw = PKStroke(ink: ink, path: PKStrokePath(controlPoints: points, creationDate: .now))
        // Traits voisins : une pointe de flèche « > » s'accroche au bout de l'un d'eux.
        let area = raw.renderBounds.insetBy(dx: -40, dy: -40)
        let nearby = canvas.drawing.strokes.suffix(40).filter { $0.renderBounds.intersects(area) }
        guard let recognition = ShapeRecognizer.recognize(raw, nearby: nearby) else { return false }
        let (shape, snapped) = (recognition.shape, recognition.stroke)

        // Annule le trait en cours de PencilKit (le crayon est encore posé).
        shapeSnapDate = Date()
        canvas.drawingGestureRecognizer.isEnabled = false
        enforceInputMode()

        commit { snapshot in
            snapshot.drawing = PKDrawing(strokes: snapshot.drawing.strokes + [snapped])
            if let function = recognition.function {
                snapshot.curves.append(NoteFunctionCurve(stroke: snapped, curve: function))
            }
        }
        addPageIfWritingOnLastPage()
        // Une fonction s'annonce avec son équation (dans le repère de la courbe).
        let text = recognition.function.map { "\(shape.title) · \($0.equation)" } ?? shape.title
        gestureFeedback = GestureFeedback(text: text, symbol: shape.symbol)
        return true
    }

    /// Taille des points du trait : celle du dernier trait écrit à la main
    /// avec le même outil, sinon déduite de l'épaisseur choisie.
    ///
    /// En monoline, PencilKit trace une épaisseur de 2 × (taille − 2) : une
    /// taille sous 2 donne un fil invisible. On ignore donc les traits trop
    /// fins (une forme ratée ne doit pas servir de modèle aux suivantes), et
    /// on accepte l'encre « pen », que PencilKit renvoie à la relecture d'un
    /// trait monoline enregistré.
    ///
    /// Dans l'ordre : la taille relevée sur les traits déjà écrits avec ce
    /// stylo (même encre, même largeur, quelle que soit la couleur) ; celle du
    /// dernier trait écrit à la main de même encre et même couleur ; sinon
    /// celle que PencilKit donne à cette largeur. Une forme tracée dans une
    /// couleur pas encore utilisée garde ainsi l'épaisseur de l'écriture.
    private func referencePointSize(for tool: PKInkingTool) -> CGSize {
        let color = RGBAColor(tool.color)
        let isMonoline = tool.inkType == .monoline
        let minimumSize: CGFloat = isMonoline ? MonolineMetrics.pointSize(forThickness: 0.3) : 0
        if let size = Self.rememberedPointSize(for: tool), size >= minimumSize {
            return CGSize(width: size, height: size)
        }
        for stroke in canvas.drawing.strokes.reversed() where !Self.isSynthetic(stroke) {
            let sameInk = stroke.ink.inkType == tool.inkType || (isMonoline && stroke.ink.inkType == .pen)
            guard sameInk, RGBAColor(stroke.ink.color).isClose(to: color) else { continue }
            let sizes = stroke.path.map(\.size.width).sorted()
            guard !sizes.isEmpty else { continue }
            let scale = hypot(stroke.transform.a, stroke.transform.b)
            let size = sizes[sizes.count / 2] * max(scale, 0.01)
            if size >= minimumSize { return CGSize(width: size, height: size) }
        }
        let size = isMonoline ? MonolineMetrics.livePointSize(forToolWidth: tool.width) : tool.width
        return CGSize(width: size, height: size)
    }

    /// Trait produit par l'app (forme, courbe) : ses points sont tous
    /// verticaux et à pression 1, ce qu'un trait à la main n'est jamais.
    nonisolated static func isSynthetic(_ stroke: PKStroke) -> Bool {
        guard let first = stroke.path.first else { return false }
        return first.altitude == .pi / 2 && first.force == 1
    }

    private static func pointSizeKey(for tool: PKInkingTool) -> String {
        "inkPointSize.\(tool.inkType.rawValue).\(String(format: "%.3f", tool.width))"
    }

    /// Taille de point relevée sur le dernier trait écrit à la main avec ce stylo.
    static func rememberedPointSize(for tool: PKInkingTool) -> CGFloat? {
        let value = UserDefaults.standard.double(forKey: pointSizeKey(for: tool))
        return value > 0 ? CGFloat(value) : nil
    }

    /// Retient la taille des points que PencilKit vient de donner à un trait
    /// écrit à la main avec ce stylo.
    private func rememberPointSize(of stroke: PKStroke, tool: PKInkingTool) {
        guard !Self.isSynthetic(stroke), stroke.transform == .identity, stroke.path.count >= 3 else { return }
        let sizes = stroke.path.map(\.size.width).sorted()
        let size = sizes[sizes.count / 2]
        let key = Self.pointSizeKey(for: tool)
        if size > 0, abs(UserDefaults.standard.double(forKey: key) - Double(size)) > 1e-4 {
            UserDefaults.standard.set(Double(size), forKey: key)
        }
    }

    /// Épaisseur (en points) correspondant à une largeur d'outil monoline :
    /// l'inverse de `MonolineMetrics.toolWidth(forThickness:)`.
    static func monolineThickness(forToolWidth width: CGFloat) -> CGFloat {
        let lower = PKInkingTool.InkType.monoline.validWidthRange.lowerBound
        let millimeters = (width - lower) / 1.25 + 0.3
        return millimeters * NoteLayout.pointsPerMillimeter
    }
}

// MARK: - Courbes de fonctions

extension NoteEditorModel {
    var canSelectCurves: Bool { !current.curves.isEmpty }

    /// Paramètres de la courbe dont ce trait est le graphe.
    private func functionCurve(of stroke: PKStroke) -> FunctionCurve? {
        current.curves.last { $0.matches(stroke) }?.curve
    }

    /// Le trait d'une courbe de fonction sous ce point du volet (le plus haut).
    func curveStroke(atViewPoint point: CGPoint) -> Int? {
        guard canSelectCurves else { return nil }
        let p = contentPoint(fromViewPoint: point)
        let tolerance = 16 / max(canvas.zoomScale, 0.01)
        let strokes = canvas.drawing.strokes
        for index in strokes.indices.reversed() {
            let stroke = strokes[index]
            guard stroke.renderBounds.insetBy(dx: -tolerance, dy: -tolerance).contains(p),
                  functionCurve(of: stroke) != nil else { continue }
            if stroke.path.contains(where: { hypot($0.location.applying(stroke.transform).x - p.x,
                                                  $0.location.applying(stroke.transform).y - p.y) < tolerance }) {
                return index
            }
        }
        return nil
    }

    /// Toucher une courbe de fonction la sélectionne pour la modifier.
    @discardableResult
    func selectCurve(atViewPoint point: CGPoint) -> Bool {
        guard let index = curveStroke(atViewPoint: point) else {
            curveSelection = nil
            return false
        }
        return selectCurve(strokeIndex: index)
    }

    @discardableResult
    func selectCurve(strokeIndex index: Int) -> Bool {
        let strokes = canvas.drawing.strokes
        guard strokes.indices.contains(index), let curve = functionCurve(of: strokes[index]) else { return false }
        lassoSelection = nil
        selectedImageID = nil
        curveSelection = CurveSelection(strokeIndex: index, curve: curve, transform: strokes[index].transform)
        return true
    }

    func deselectCurve() {
        endCurveEdit()
        curveSelection = nil
    }

    /// Le seul trait sélectionné au lasso, s'il est une courbe de fonction.
    var lassoCurveStrokeIndex: Int? {
        guard let selection = lassoSelection, selection.imageIDs.isEmpty, selection.strokeIndices.count == 1,
              let index = selection.strokeIndices.first, canvas.drawing.strokes.indices.contains(index),
              functionCurve(of: canvas.drawing.strokes[index]) != nil else { return nil }
        return index
    }

    func editLassoCurve() {
        guard let index = lassoCurveStrokeIndex else { return }
        selectCurve(strokeIndex: index)
    }

    // Modification en direct : `beginCurveEdit`, des `setSelectedCurve`,
    // puis `endCurveEdit` (une seule étape d'annulation).

    func beginCurveEdit() {
        guard curveSelection != nil, curveEditStart == nil else { return }
        curveEditStart = current
        curveEditDate = Date()
    }

    /// Redessine le trait de la courbe sélectionnée avec ces paramètres.
    func setSelectedCurve(_ curve: FunctionCurve) {
        guard var selection = curveSelection, curve.isValid else { return }
        let standalone = curveEditStart == nil
        if standalone { beginCurveEdit() }
        defer { if standalone { endCurveEdit() } }
        var strokes = canvas.drawing.strokes
        guard strokes.indices.contains(selection.strokeIndex) else { return }
        let old = strokes[selection.strokeIndex]
        guard let new = ShapeRecognizer.redrawn(old, as: curve, creationDate: curveEditDate ?? Date()) else { return }
        strokes[selection.strokeIndex] = new
        let drawing = PKDrawing(strokes: strokes)
        setDrawing(drawing)
        current.drawing = drawing
        // L'ancienne version n'a plus de trait (sauf une copie) : son
        // enregistrement disparaît.
        current.curves.removeAll { record in record.matches(old) && !strokes.contains(where: record.matches) }
        current.curves.append(NoteFunctionCurve(stroke: new, curve: curve))
        selection.curve = curve
        curveSelection = selection
    }

    func endCurveEdit() {
        guard let start = curveEditStart else { return }
        curveEditStart = nil
        curveEditDate = nil
        guard start.curves != current.curves else { return }
        recentDots.removeAll()
        pushUndo(start)
        markChanged()
    }

    /// Change le type de la courbe : la nouvelle famille est ajustée sur le
    /// tracé actuel.
    func changeSelectedCurveFamily(_ family: FunctionCurve.Family) {
        guard let selection = curveSelection, selection.curve.family != family else { return }
        let points = selection.curve.points(spacing: 2)
        guard var fit = FunctionFitter.fit(points, family: family, unit: selection.curve.unit)?.curve else {
            gestureFeedback = GestureFeedback(text: "Pas de \(family.title.lowercased()) pour cette courbe", symbol: "exclamationmark.triangle")
            return
        }
        fit.unit = selection.curve.unit
        setSelectedCurve(fit)
    }

    func deleteSelectedCurve() {
        guard let selection = curveSelection else { return }
        endCurveEdit()
        curveSelection = nil
        commit { snapshot in
            var strokes = snapshot.drawing.strokes
            guard strokes.indices.contains(selection.strokeIndex) else { return }
            strokes.remove(at: selection.strokeIndex)
            snapshot.drawing = PKDrawing(strokes: strokes)
        }
    }

    // Repères : tracé de la courbe ↔ volet.

    /// Point du volet correspondant à un point du tracé de la courbe.
    func viewPoint(ofCurvePoint p: CGPoint, transform: CGAffineTransform) -> CGPoint {
        let q = p.applying(transform)
        return CGPoint(x: q.x * viewport.zoom - viewport.offset.x, y: q.y * viewport.zoom - viewport.offset.y)
    }

    /// Abscisse locale (u) de la courbe sélectionnée sous un point du volet.
    func curveAbscissa(atViewPoint point: CGPoint) -> Double? {
        guard let selection = curveSelection else { return nil }
        let q = CGPoint(
            x: (point.x + viewport.offset.x) / max(viewport.zoom, 0.01),
            y: (point.y + viewport.offset.y) / max(viewport.zoom, 0.01)
        )
        return selection.curve.coordinates(of: q.applying(selection.transform.inverted())).u
    }
}

// MARK: - Tracer une fonction

extension NoteEditorModel {
    /// Trace y = f(x) pour x de `from` à `to` (en cm), origine au centre de
    /// l'écran, 1 unité = 1 cm, avec des axes gradués si demandé. Les
    /// morceaux séparés par une discontinuité (tan, 1/x) sont des traits
    /// distincts, chacun modifiable. Le plus long est ensuite sélectionné.
    @discardableResult
    func plotFunction(_ formula: MathExpression, from: Double, to: Double, axes: Bool, at origin: CGPoint? = nil) -> Bool {
        guard to > from else { return false }
        let tool = canvas.tool as? PKInkingTool ?? PKInkingTool(.monoline, color: .black, width: 0.75)
        let size = referencePointSize(for: tool)
        let template = PKStroke(
            ink: PKInk(tool.inkType, color: tool.color),
            path: PKStrokePath(controlPoints: [PKStrokePoint(location: .zero, timeOffset: 0, size: size, opacity: 1, force: 1,
                                                             azimuth: 0, altitude: .pi / 2)], creationDate: .now)
        )
        let center = origin ?? visibleCenter
        let curve = FunctionCurve(family: .expression, origin: center, amplitude: 1, formula: formula, start: from, end: to)
        // Hauteur tracée : au plus la moitié de l'écran visible de chaque côté, et 12 cm.
        let halfHeight = Double(canvas.bounds.height / max(canvas.zoomScale, 0.01) / 2 / curve.unit)
        let limit = max(1, min(12, halfHeight * 0.9))
        let pieces = curve.segments(limit: limit)
        guard !pieces.isEmpty else { return false }

        var strokes: [PKStroke] = []
        var records: [NoteFunctionCurve] = []
        var date = Date()
        for piece in pieces where piece.points.count >= 2 {
            var part = curve
            part.start = piece.start
            part.end = piece.end
            guard let stroke = ShapeRecognizer.redrawn(template, as: part, creationDate: date) else { continue }
            strokes.append(stroke)
            records.append(NoteFunctionCurve(stroke: stroke, curve: part))
            date = date.addingTimeInterval(1e-3)
        }
        guard !strokes.isEmpty else { return false }
        var axisStrokes: [PKStroke] = []
        if axes {
            let values = pieces.flatMap(\.points).map { curve.coordinates(of: $0).v }
            let low = min(values.min() ?? -1, 0) - 0.6, high = max(values.max() ?? 1, 0) + 0.6
            let step = curve.unit
            axisStrokes.append(ShapeRecognizer.axis(like: template, from: curve.location(u: min(from, 0) - 0.5, v: 0),
                                                    to: curve.location(u: max(to, 0) + 0.6, v: 0), zero: center, step: step))
            axisStrokes.append(ShapeRecognizer.axis(like: template, from: curve.location(u: 0, v: low),
                                                    to: curve.location(u: 0, v: high), zero: center, step: step))
        }
        let firstCurve = canvas.drawing.strokes.count + axisStrokes.count
        commit { snapshot in
            snapshot.drawing = PKDrawing(strokes: snapshot.drawing.strokes + axisStrokes + strokes)
            snapshot.curves += records
        }
        addPageIfWritingOnLastPage()
        let longest = pieces.indices.max { pieces[$0].points.count < pieces[$1].points.count } ?? 0
        selectCurve(strokeIndex: firstCurve + min(longest, strokes.count - 1))
        return true
    }

    /// Remplace l'expression de la courbe sélectionnée (famille « fonction »).
    func setSelectedCurveFormula(_ formula: MathExpression) {
        guard var curve = curveSelection?.curve else { return }
        curve.family = .expression
        curve.formula = formula
        curve.amplitude = 1
        setSelectedCurve(curve)
    }
}

// MARK: - Formules manuscrites

extension NoteEditorModel {
    /// Lit la formule entourée au lasso (sur l'appareil) ; le résultat
    /// s'affiche sous l'encre, qui reste telle quelle.
    func readSelectedFormula() {
        guard let selection = lassoSelection, !selection.strokeIndices.isEmpty else { return }
        let strokes = selection.strokeIndices.filter(canvas.drawing.strokes.indices.contains).map { canvas.drawing.strokes[$0] }
        // Encre noire sur blanc, quelle que soit sa couleur, avec une marge.
        let black = strokes.map { PKStroke(ink: PKInk($0.ink.inkType, color: .black), path: $0.path, transform: $0.transform, mask: $0.mask) }
        let drawing = PKDrawing(strokes: black)
        let bounds = drawing.bounds
        guard !bounds.isNull, bounds.width > 4 || bounds.height > 4 else { return }
        let margin = max(bounds.width, bounds.height) * 0.06 + 6
        let rect = bounds.insetBy(dx: -margin, dy: -margin)
        let scale = min(3, 900 / max(rect.width, rect.height))
        let ink = NoteRenderer.inkImage(drawing, rect: rect, scale: scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: rect.size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: rect.size))
            ink.draw(in: CGRect(origin: .zero, size: rect.size))
        }
        lassoSelection = nil
        let reading = FormulaReading(bounds: selection.bounds)
        formula = reading
        publishViewport()
        guard let cgImage = image.cgImage else {
            formula?.error = MathRecognizer.Failure.unreadableOutput.localizedDescription
            return
        }
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<String, Error> in
                Result { try MathRecognizer.shared.recognize(cgImage) }
            }.value
            guard let self, self.formula?.id == reading.id else { return }
            switch result {
            case .success(let latex) where !latex.isEmpty: self.formula?.latex = latex
            case .success: self.formula?.error = MathRecognizer.Failure.unreadableOutput.localizedDescription
            case .failure(let error): self.formula?.error = error.localizedDescription
            }
        }
    }

    func closeFormula() {
        formula = nil
    }

    /// Insère la formule mise en forme (image) juste sous l'encre lue.
    func insertFormulaImage(_ image: UIImage) {
        guard let reading = formula else { return }
        let center = CGPoint(x: reading.bounds.midX, y: reading.bounds.maxY + 12 + image.size.height / 2)
        formula = nil
        insertImage(image, at: center)
        selectedImageID = nil
    }

    /// Trace la fonction lue (« y = … ») à côté de l'encre.
    func plotFormula(_ expression: MathExpression) {
        guard let reading = formula else { return }
        formula = nil
        // Sous l'encre : l'origine à 6 cm sous la formule.
        let origin = CGPoint(x: reading.bounds.midX, y: reading.bounds.maxY + 6 * FunctionCurve.centimeter)
        plotFunction(expression, from: -5, to: 5, axes: true, at: origin)
    }

    /// Position de l'encre lue, en coordonnées du volet.
    func formulaViewRect() -> CGRect? {
        formula.map { viewRect(for: $0.bounds) }
    }
}
