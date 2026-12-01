import PencilKit
import SwiftUI

/// Calque d'une page (papier ou PDF), dessiné par tuiles pour rester net
/// quel que soit le zoom.
nonisolated final class PageTileLayer: CATiledLayer {
    nonisolated(unsafe) var paper: PaperStyle = .grid
    nonisolated(unsafe) var source: PDFSource?
    nonisolated(unsafe) var pdfPage = 0

    override init() {
        super.init()
        tileSize = CGSize(width: 512, height: 512)
        levelsOfDetail = 4
        levelsOfDetailBias = 3
        backgroundColor = UIColor.white.cgColor
        needsDisplayOnBoundsChange = true
    }

    override init(layer: Any) {
        super.init(layer: layer)
        if let other = layer as? PageTileLayer {
            paper = other.paper
            source = other.source
            pdfPage = other.pdfPage
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override class func fadeDuration() -> CFTimeInterval { 0.05 }

    override func draw(in ctx: CGContext) {
        let size = bounds.size
        let clip = ctx.boundingBoxOfClipPath
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(clip)
        if let source {
            source.draw(page: pdfPage, in: ctx, size: size)
        } else {
            PaperRenderer.draw(paper, in: ctx, rect: clip, pageSize: size)
        }
    }
}

/// Ce qui est sous l'encre : le bureau gris, les pages et les images.
/// Suit le défilement et le zoom du canvas.
final class PageUnderlayView: UIView {
    /// Fond derrière les pages (Flat UI « Clouds », un peu assombri pour détacher la feuille).
    static let deskColor = UIColor(red: 0xE1 / 255.0, green: 0xE6 / 255.0, blue: 0xE9 / 255.0, alpha: 1)

    /// Vue en coordonnées de la note, transformée selon le zoom et le défilement.
    private let content = UIView()
    private let pagesLayer = CALayer()
    private var tiles: [PageTileLayer] = []
    private var shadows: [CALayer] = []
    private var imageViews: [UUID: UIImageView] = [:]
    private var imageData: [UUID: Data] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Self.deskColor
        isUserInteractionEnabled = false
        clipsToBounds = true
        content.layer.anchorPoint = .zero
        content.layer.addSublayer(pagesLayer)
        addSubview(content)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setPages(_ pages: [NotePage], paper: PaperStyle, sources: [PDFSource?]) {
        let layout = NoteLayout(pages: pages)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        while tiles.count < pages.count {
            let shadow = CALayer()
            shadow.backgroundColor = UIColor.white.cgColor
            shadow.shadowColor = UIColor.black.cgColor
            shadow.shadowOpacity = 0.14
            shadow.shadowRadius = 5
            shadow.shadowOffset = CGSize(width: 0, height: 2)
            let tile = PageTileLayer()
            tile.contentsScale = traitCollection.displayScale
            pagesLayer.addSublayer(shadow)
            pagesLayer.addSublayer(tile)
            shadows.append(shadow)
            tiles.append(tile)
        }
        while tiles.count > pages.count {
            tiles.removeLast().removeFromSuperlayer()
            shadows.removeLast().removeFromSuperlayer()
        }

        for (index, page) in pages.enumerated() {
            let tile = tiles[index]
            let frame = layout.frames[index]
            let source = page.pdfDocument.flatMap { sources.indices.contains($0) ? sources[$0] : nil }
            let changed = tile.paper != paper || tile.source !== source
                || tile.pdfPage != (page.pdfPage ?? 0) || tile.frame != frame
            tile.paper = paper
            tile.source = source
            tile.pdfPage = page.pdfPage ?? 0
            tile.frame = frame
            shadows[index].frame = frame
            shadows[index].shadowPath = UIBezierPath(rect: CGRect(origin: .zero, size: frame.size)).cgPath
            if changed { tile.setNeedsDisplay() }
        }
        content.bounds = CGRect(x: 0, y: 0, width: NoteLayout.pageWidth, height: max(layout.totalHeight, 1))
        pagesLayer.frame = content.bounds
    }

    func setImages(_ images: [NoteImage]) {
        let ids = Set(images.map(\.id))
        for (id, view) in imageViews where !ids.contains(id) {
            view.removeFromSuperview()
            imageViews[id] = nil
            imageData[id] = nil
        }
        for item in images {
            let view = imageViews[item.id] ?? {
                let view = UIImageView()
                view.contentMode = .scaleToFill
                content.addSubview(view)
                imageViews[item.id] = view
                return view
            }()
            if imageData[item.id] != item.data {
                view.image = UIImage(data: item.data)
                imageData[item.id] = item.data
            }
            view.frame = item.frame
            content.bringSubviewToFront(view)
        }
    }

    func update(offset: CGPoint, zoomScale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.transform = CGAffineTransform(scaleX: zoomScale, y: zoomScale)
        content.layer.position = CGPoint(x: -offset.x, y: -offset.y)
        CATransaction.commit()
    }
}

/// Canvas PencilKit dont l'annulation est gérée par la note elle-même
/// (pour inclure images et pages dans l'historique).
///
/// PencilKit reçoit un UndoManager inerte : il l'appelle lui-même (par
/// exemple pour retirer le trait en cours quand une forme le remplace), et
/// ces appels ne doivent jamais atteindre l'historique de la note.
/// L'historique n'est exposé qu'au conteneur, pour les gestes du système.
final class NoteCanvasView: PKCanvasView {
    let historyUndoManager = NoteHistoryUndoManager()

    private let inertUndoManager: UndoManager = {
        let manager = UndoManager()
        manager.disableUndoRegistration()
        return manager
    }()

    override var undoManager: UndoManager? { inertUndoManager }
}

/// Relaie les gestes d'annulation du système (balayage à trois doigts,
/// secouer) vers l'historique de la note. Rien n'y est jamais enregistré :
/// PencilKit ne peut donc pas annuler un trait de son côté. ⌘Z passe par la
/// commande du menu (AppCommands), qui appelle directement le modèle.
final class NoteHistoryUndoManager: UndoManager {
    weak var model: NoteEditorModel?

    override init() {
        super.init()
        groupsByEvent = false
        disableUndoRegistration()
    }

    override var canUndo: Bool { model?.canUndo ?? false }
    override var canRedo: Bool { model?.canRedo ?? false }
    override func undo() { model?.undo() }
    override func redo() { model?.redo() }
    override func undoNestedGroup() { model?.undo() }
    override var undoActionName: String { "" }
    override var redoActionName: String { "" }
    override var undoMenuItemTitle: String { "Annuler" }
    override var redoMenuItemTitle: String { "Rétablir" }
}

/// Conteneur UIKit : pages et images sous le canvas PencilKit transparent,
/// plus les gestes propres à l'app (lasso, laser, formes, zoom, annuler).
final class CanvasContainerView: UIView, UIPencilInteractionDelegate {
    private let model: NoteEditorModel
    private let gestureDelegate: CanvasGestureDelegate
    private let laserView = LaserTrailView()
    private let lassoLayer = CAShapeLayer()
    private var lassoPoints: [CGPoint] = []
    private lazy var feedback = UICanvasFeedbackGenerator(view: self)

    init(model: NoteEditorModel) {
        self.model = model
        gestureDelegate = CanvasGestureDelegate(model: model)
        super.init(frame: .zero)
        overrideUserInterfaceStyle = .light
        backgroundColor = PageUnderlayView.deskColor
        clipsToBounds = true
        addSubview(model.underlay)
        addSubview(model.canvas)
        addSubview(laserView)

        lassoLayer.fillColor = FlatUI.peterRiver.uiColor.withAlphaComponent(0.08).cgColor
        lassoLayer.strokeColor = FlatUI.peterRiver.uiColor.cgColor
        lassoLayer.lineWidth = 1.5
        lassoLayer.lineDashPattern = [6, 4]
        layer.addSublayer(lassoLayer)

        let pencil = UIPencilInteraction()
        pencil.delegate = self
        addInteraction(pencil)
        Self.instances.add(self)

        let canvas = model.canvas

        // Toucher une image (au doigt, ou avec le lasso) la sélectionne ;
        // toucher ailleurs retire la sélection du lasso.
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = gestureDelegate
        gestureDelegate.imageTap = tap
        canvas.addGestureRecognizer(tap)

        // Un tap à deux doigts : annuler (détection tolérante, voir plus bas).
        let undoTap = TwoFingerTapRecognizer(target: self, action: #selector(handleUndoTap))
        undoTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        undoTap.delegate = gestureDelegate
        canvas.addGestureRecognizer(undoTap)

        // Journal des contacts à plusieurs doigts (réglage du tap à deux doigts).
        let touchLog = TouchLogRecognizer()
        touchLog.pencilState = { [weak model] in
            guard let model else { return (false, nil) }
            return (model.isPencilDrawing, model.lastPencilActivity.map { Date().timeIntervalSince($0) })
        }
        canvas.addGestureRecognizer(touchLog)

        // Un doigt, deux fois : 100 % ↔ zoom précédent.
        let zoomTap = UITapGestureRecognizer(target: self, action: #selector(handleZoomTap(_:)))
        zoomTap.numberOfTapsRequired = 2
        zoomTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        zoomTap.delegate = gestureDelegate
        canvas.addGestureRecognizer(zoomTap)
        tap.require(toFail: zoomTap)

        // Trois doigts : mode focus (on ne garde que la feuille).
        let focusTap = UITapGestureRecognizer(target: self, action: #selector(handleFocusTap))
        focusTap.numberOfTouchesRequired = 3
        focusTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        focusTap.delegate = gestureDelegate
        canvas.addGestureRecognizer(focusTap)

        // Lasso et pointeur laser : suit le crayon dès qu'il touche l'écran
        // (aucun point perdu au départ, et la page ne défile pas pendant le tracé).
        let pointer = PointerTracker(target: self, action: #selector(handlePointer(_:)))
        pointer.coordinateView = self
        pointer.delegate = gestureDelegate
        gestureDelegate.pointerPan = pointer
        canvas.addGestureRecognizer(pointer)

        // Crayon tenu immobile : le trait devient tout de suite une forme parfaite.
        let hold = HoldDetector()
        hold.coordinateView = self
        hold.delegate = gestureDelegate
        hold.onHold = { [weak self] points in self?.snapShape(points) ?? false }
        canvas.addGestureRecognizer(hold)

        // Tout contact sur ce volet en fait le volet actif.
        let touch = TouchDownRecognizer { [weak self, weak model] type in
            model?.lastTouchType = type
            if type == .pencil { model?.lastPencilActivity = Date() }
            self?.claimFirstResponder()
            model?.onActivate?()
            model?.onTouchDown?(type)
        }
        touch.cancelsTouchesInView = false
        touch.delaysTouchesBegan = false
        touch.delegate = gestureDelegate
        addGestureRecognizer(touch)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // Premier répondeur au toucher : les gestes d'annulation du système
    // (balayage à trois doigts, secouer) trouvent ainsi l'historique de la note.
    override var canBecomeFirstResponder: Bool { true }
    override var undoManager: UndoManager? { model.canvas.historyUndoManager }

    fileprivate func claimFirstResponder() {
        if window != nil, !isFirstResponder { becomeFirstResponder() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        model.underlay.frame = bounds
        model.canvas.frame = bounds
        laserView.frame = bounds
        lassoLayer.frame = bounds
        model.layoutCanvas()
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        // Repère du volet (sans le défilement, que le modèle ajoute lui-même).
        let point = recognizer.location(in: self)
        if model.lassoSelection != nil {
            model.clearLassoSelection()
        }
        // Une courbe de fonction touchée s'ouvre en modification ; sinon une image.
        if !model.selectCurve(atViewPoint: point) {
            model.selectImage(atViewPoint: point)
        }
    }

    @objc private func handleUndoTap() {
        TapLog.shared.noteGestureUndo()
        model.onActivate?()
        model.undoFromGesture()
        feedback.alignmentOccurred(at: center)
    }

    @objc private func handleZoomTap(_ recognizer: UITapGestureRecognizer) {
        model.toggleZoom(atViewPoint: recognizer.location(in: self))
    }

    @objc private func handleFocusTap() {
        model.onToggleFocus?()
    }

    @objc private func handlePointer(_ recognizer: PointerTracker) {
        let points = recognizer.points
        guard let point = points.last else { return }
        switch model.inputMode {
        case .laser:
            switch recognizer.state {
            case .began:
                laserView.beginTrail(at: point)
            case .changed:
                for p in recognizer.newPoints { laserView.extendTrail(to: p) }
            default:
                laserView.endTrail()
            }
        case .lasso:
            switch recognizer.state {
            case .began, .changed:
                lassoPoints = points
            case .ended:
                lassoPoints = []
                if recognizer.travelled < 8 {
                    // Simple toucher : choisir une courbe ou une image, ou tout désélectionner.
                    model.clearLassoSelection()
                    if !model.selectCurve(atViewPoint: point) {
                        model.selectImage(atViewPoint: point)
                    }
                } else {
                    model.selectWithLasso(viewPolygon: points)
                    if model.lassoSelection != nil { feedback.pathCompleted(at: point) }
                }
            default:
                lassoPoints = []
            }
            if recognizer.state == .began { model.clearLassoSelection() }
            let path = UIBezierPath()
            if let first = lassoPoints.first {
                path.move(to: first)
                lassoPoints.dropFirst().forEach(path.addLine(to:))
                path.close()
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            lassoLayer.path = lassoPoints.count > 1 ? path.cgPath : nil
            CATransaction.commit()
        case .draw:
            break
        }
    }

    private func snapShape(_ points: [CGPoint]) -> Bool {
        guard model.inputMode == .draw, model.canvas.tool is PKInkingTool,
              model.snapShapeNow(viewPoints: points) else { return false }
        if let last = points.last { feedback.pathCompleted(at: last) }
        return true
    }

    // MARK: - Apple Pencil

    /// Dernier geste du Pencil traité : chaque volet a sa propre interaction,
    /// mais un geste ne doit agir qu'une fois.
    private static var lastPencilEvent: TimeInterval = -1
    /// Conteneurs existants (un par volet), pour savoir lequel le Pencil survole.
    private static let instances = NSHashTable<CanvasContainerView>.weakObjects()

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        handlePencil(UIPencilInteraction.preferredTapAction, hoverPose: tap.hoverPose, timestamp: tap.timestamp)
    }

    /// Pression sur l'Apple Pencil Pro : l'action part quand on relâche.
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended else { return }
        handlePencil(UIPencilInteraction.preferredSqueezeAction, hoverPose: squeeze.hoverPose, timestamp: squeeze.timestamp)
    }

    private func handlePencil(_ preferred: UIPencilPreferredAction, hoverPose: UIPencilHoverPose?, timestamp: TimeInterval) {
        guard let window else { return }
        var anchor = hoverPose?.location
        if let location = anchor, !bounds.contains(location) {
            // Le Pencil survole l'autre volet : c'est lui qui répond.
            let point = convert(location, to: nil)
            let others = Self.instances.allObjects.filter { $0 !== self && $0.window === window }
            if others.contains(where: { $0.bounds.contains($0.convert(point, from: nil)) }) { return }
            // Ailleurs (en-tête, barre d'outils…) : le volet actif répond,
            // sans position (la palette se place en haut du volet).
            guard model.isActivePane() else { return }
            anchor = nil
        }
        guard timestamp != Self.lastPencilEvent else { return }
        guard let action = Self.pencilAction(for: preferred, anchor: anchor) else { return }
        Self.lastPencilEvent = timestamp
        model.performPencilAction(action)
    }

    /// Traduit le réglage du système ; nil : rien à faire (ou raccourci géré par le système).
    static func pencilAction(for preferred: UIPencilPreferredAction, anchor: CGPoint?) -> PencilAction? {
        switch preferred {
        case .switchEraser: .switchEraser
        case .switchPrevious: .switchPrevious
        case .showColorPalette, .showInkAttributes, .showContextualPalette: .showPalette(anchor: anchor)
        case .ignore, .runSystemShortcut: nil
        @unknown default: nil
        }
    }
}

/// Règle qui reçoit quoi.
private final class CanvasGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    private weak var model: NoteEditorModel?
    weak var imageTap: UIGestureRecognizer?
    weak var pointerPan: PointerTracker?

    init(model: NoteEditorModel) {
        self.model = model
    }

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard let model else { return false }
        if recognizer === pointerPan {
            return model.inputMode != .draw
        }
        if recognizer === imageTap {
            let point = recognizer.location(in: model.canvas.superview)
            return model.lassoSelection != nil
                || (model.canSelectImages && model.image(atViewPoint: point) != nil)
                || model.curveStroke(atViewPoint: point) != nil
        }
        return true
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        recognizer !== pointerPan
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let model else { return false }
        let fingersDraw = model.canvas.drawingPolicy == .anyInput
        if recognizer === pointerPan {
            return model.inputMode != .draw && (touch.type == .pencil || fingersDraw)
        }
        if recognizer is HoldDetector {
            return touch.type == .pencil || fingersDraw
        }
        if recognizer === imageTap {
            // Au crayon, on écrit par-dessus les images (sauf avec le lasso).
            return touch.type != .pencil || model.inputMode == .lasso
        }
        return true
    }
}

/// Suit un seul contact dès qu'il se pose (lasso, laser) : contrairement à un
/// geste de glissement, il ne perd pas le début du tracé et empêche la page
/// de défiler sous le crayon. Les points intermédiaires (coalescés) sont gardés
/// pour un tracé fluide.
final class PointerTracker: UIGestureRecognizer {
    weak var coordinateView: UIView?
    private(set) var points: [CGPoint] = []
    /// Points ajoutés depuis le dernier appel de l'action.
    private(set) var newPoints: [CGPoint] = []
    private(set) var travelled: CGFloat = 0
    private var tracked: UITouch?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if tracked != nil {
            // Un deuxième doigt : c'est un pincement ou un défilement.
            state = .cancelled
            return
        }
        guard touches.count == 1, let touch = touches.first else {
            state = .failed
            return
        }
        tracked = touch
        let point = touch.location(in: coordinateView ?? view)
        points = [point]
        newPoints = [point]
        travelled = 0
        state = .began
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let tracked, touches.contains(tracked) else { return }
        let samples = event.coalescedTouches(for: tracked) ?? [tracked]
        newPoints = samples.map { $0.location(in: coordinateView ?? view) }
        for point in newPoints {
            if let last = points.last { travelled += hypot(point.x - last.x, point.y - last.y) }
            points.append(point)
        }
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let tracked, touches.contains(tracked) else { return }
        newPoints = []
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let tracked, touches.contains(tracked) else { return }
        state = .cancelled
    }

    override func reset() {
        super.reset()
        tracked = nil
        points = []
        newPoints = []
        travelled = 0
    }
}

/// Reconnaît le simple fait de poser le doigt ou le crayon, sans rien bloquer.
private final class TouchDownRecognizer: UIGestureRecognizer {
    private let action: (UITouch.TouchType) -> Void

    init(action: @escaping (UITouch.TouchType) -> Void) {
        self.action = action
        super.init(target: nil, action: nil)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        action(touches.first?.type ?? .direct)
        state = .failed
    }
}

/// Suit le tracé en cours ; si le contact reste immobile une demi-seconde
/// après avoir tracé quelque chose, propose le tracé comme forme (une seule
/// fois par trait). Ne bloque jamais le dessin.
private final class HoldDetector: UIGestureRecognizer {
    weak var coordinateView: UIView?
    /// Renvoie vrai si le tracé est devenu une forme.
    var onHold: (([CGPoint]) -> Bool)?

    private var points: [CGPoint] = []
    private var anchor: CGPoint = .zero
    private var travelled: CGFloat = 0
    private var isDone = false
    private var timer: Task<Void, Never>?
    private var tracked: UITouch?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    convenience init() { self.init(target: nil, action: nil) }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard tracked == nil, touches.count == 1, let touch = touches.first else {
            state = .failed
            return
        }
        tracked = touch
        anchor = touch.location(in: coordinateView ?? view)
        points = [anchor]
        travelled = 0
        isDone = false
        restartTimer()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let tracked, touches.contains(tracked), !isDone else { return }
        for sample in event.coalescedTouches(for: tracked) ?? [tracked] {
            let point = sample.location(in: coordinateView ?? view)
            if let last = points.last { travelled += hypot(point.x - last.x, point.y - last.y) }
            points.append(point)
        }
        let current = points.last ?? anchor
        // On ne relance l'attente que si le crayon a vraiment bougé.
        if hypot(current.x - anchor.x, current.y - anchor.y) > 3 {
            anchor = current
            restartTimer()
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        timer?.cancel()
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        timer?.cancel()
        state = .failed
    }

    override func reset() {
        super.reset()
        timer?.cancel()
        timer = nil
        tracked = nil
        points = []
        travelled = 0
        isDone = false
    }

    private func restartTimer() {
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let self, !self.isDone, self.travelled > 20 else { return }
            if self.onHold?(self.points) == true { self.isDone = true }
        }
    }
}

/// Un tap à deux doigts — avec de la tolérance : les doigts peuvent se poser
/// à quelques centièmes de seconde d'écart. Un contact long ou qui bouge
/// (défilement, pincement) ne compte pas.
private final class TwoFingerTapRecognizer: UIGestureRecognizer {
    /// Tap bref, presque immobile, deux doigts posés ensemble : un début de
    /// pincement, un défilement ou une paume qui frôle l'écran ne comptent pas.
    private static let maxTapDuration: TimeInterval = 0.25
    private static let maxMovement: CGFloat = 10
    private static let maxStagger: TimeInterval = 0.08
    /// Réglé sur le journal des taps (TapLog) : les vrais taps mesurent 31 pt
    /// de rayon et ne sont jamais annulés par iPadOS ; la paume mesure 63 à
    /// 115 pt et iPadOS l'annule (rejet de la paume).
    private static let maxTouchRadius: CGFloat = 45

    private var starts: [ObjectIdentifier: CGPoint] = [:]
    private var activeCount = 0
    private var fingers = 0
    private var tapStart: TimeInterval = 0

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        // Le crayon n'annule jamais.
        if touches.contains(where: { $0.type != .direct }) {
            state = .failed
            return
        }
        if touches.contains(where: { $0.majorRadius > Self.maxTouchRadius }) {
            state = .failed
            return
        }
        if fingers == 0 {
            tapStart = event.timestamp
        } else if event.timestamp - tapStart > Self.maxStagger {
            state = .failed
            return
        }
        for touch in touches {
            starts[ObjectIdentifier(touch)] = touch.location(in: view)
        }
        activeCount += touches.count
        fingers += touches.count
        if fingers > 2 { state = .failed }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches {
            if touch.majorRadius > Self.maxTouchRadius {
                state = .failed
                return
            }
            guard let start = starts[ObjectIdentifier(touch)] else { continue }
            let point = touch.location(in: view)
            if hypot(point.x - start.x, point.y - start.y) > Self.maxMovement {
                state = .failed
                return
            }
        }
        if event.timestamp - tapStart > Self.maxTapDuration { state = .failed }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(touches, at: event.timestamp)
    }

    /// Contact annulé par iPadOS : c'est le rejet de la paume (d'après le
    /// journal, un vrai tap n'est jamais annulé). Jamais compté comme un tap.
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .failed
    }

    private func finish(_ touches: Set<UITouch>, at timestamp: TimeInterval) {
        guard state == .possible else { return }
        activeCount = max(0, activeCount - touches.count)
        guard activeCount == 0 else { return }
        state = fingers == 2 && timestamp - tapStart <= Self.maxTapDuration ? .recognized : .failed
    }

    override func reset() {
        super.reset()
        starts = [:]
        activeCount = 0
        fingers = 0
    }
}

/// Pointeur laser : une traînée rouge lumineuse qui s'efface toute seule.
private final class LaserTrailView: UIView {
    private struct Point { let location: CGPoint; let time: CFTimeInterval }
    private var trails: [[Point]] = []
    private var displayLink: CADisplayLink?
    private static let lifetime: CFTimeInterval = 0.7

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func beginTrail(at point: CGPoint) {
        trails.append([Point(location: point, time: CACurrentMediaTime())])
        startAnimating()
    }

    func extendTrail(to point: CGPoint) {
        if trails.isEmpty { trails.append([]) }
        trails[trails.count - 1].append(Point(location: point, time: CACurrentMediaTime()))
        setNeedsDisplay()
    }

    func endTrail() {}

    private func startAnimating() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        trails = trails.map { $0.filter { now - $0.time < Self.lifetime } }.filter { !$0.isEmpty }
        setNeedsDisplay()
        if trails.isEmpty {
            displayLink?.invalidate()
            displayLink = nil
        }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let now = CACurrentMediaTime()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for trail in trails {
            for (a, b) in zip(trail, trail.dropFirst()) {
                let life = max(0, 1 - (now - b.time) / Self.lifetime)
                ctx.setShadow(offset: .zero, blur: 10, color: FlatUI.alizarin.uiColor.withAlphaComponent(0.8 * life).cgColor)
                ctx.setStrokeColor(FlatUI.alizarin.uiColor.withAlphaComponent(life).cgColor)
                ctx.setLineWidth(4 + 2 * life)
                ctx.move(to: a.location)
                ctx.addLine(to: b.location)
                ctx.strokePath()
            }
            if let last = trail.last {
                let life = max(0, 1 - (now - last.time) / Self.lifetime)
                ctx.setShadow(offset: .zero, blur: 14, color: FlatUI.alizarin.uiColor.withAlphaComponent(life).cgColor)
                ctx.setFillColor(FlatUI.alizarin.uiColor.withAlphaComponent(life).cgColor)
                ctx.fillEllipse(in: CGRect(x: last.location.x - 6, y: last.location.y - 6, width: 12, height: 12))
            }
        }
    }
}

struct NoteCanvas: UIViewRepresentable {
    let model: NoteEditorModel

    func makeUIView(context: Context) -> CanvasContainerView {
        CanvasContainerView(model: model)
    }

    func updateUIView(_ uiView: CanvasContainerView, context: Context) {}
}
