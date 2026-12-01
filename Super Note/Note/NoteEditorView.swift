import PhotosUI
import SwiftUI
import TipKit
import UniformTypeIdentifiers

/// Éditeur plein écran : barre d'outils commune et une ou deux notes côte à
/// côte, séparées par une barre verticale qu'on fait glisser pour redimensionner.
struct NoteEditorView: View {
    @State private var workspace: EditorWorkspace
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var isPickingNote = false
    @State private var tips = EditorTips.makeGroup()

    /// Hauteur réservée en bas pour la barre d'outils (posée par défaut en bas).
    static let toolbarClearance: CGFloat = 76

    init(url: URL, store: LibraryStore, palette: ToolPalette) {
        _workspace = State(initialValue: EditorWorkspace(url: url, store: store, palette: palette))
    }

    var body: some View {
        GeometryReader { geometry in
            panes(in: geometry.size)
                .overlay {
                    if !workspace.isFocusMode {
                        FloatingToolBar(workspace: workspace, container: geometry.size)
                            .transition(.opacity)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if workspace.isFocusMode {
                        FocusExitButton { workspace.toggleFocus() }
                            .padding(10)
                            .transition(.opacity)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    // Une astuce à la fois, jamais en même temps qu'un message ;
                    // au-dessus de la barre d'outils, posée par défaut en bas.
                    if !workspace.isFocusMode && workspace.notice == nil {
                        EditorTipBanner(group: tips)
                            .padding(.bottom, Self.toolbarClearance)
                    }
                }
                .overlay(alignment: .top) {
                    // Messages brefs : sous l'en-tête, loin de la barre d'outils.
                    if let notice = workspace.notice {
                        NoticeView(text: notice.text, symbol: notice.symbol)
                            .padding(.top, workspace.isFocusMode ? 12 : NotePaneView.headerHeight + 12)
                            .id(notice.id)
                            .transition(.move(edge: .top).combined(with: .opacity))
                            .task(id: notice.id) {
                                try? await Task.sleep(for: .seconds(2.6))
                                withAnimation(.easeOut(duration: 0.25)) {
                                    if workspace.notice == notice { workspace.notice = nil }
                                }
                            }
                    }
                }
                .animation(.snappy(duration: 0.25), value: workspace.notice)
        }
        .statusBarHidden(workspace.isFocusMode)
        .background(Color(PageUnderlayView.deskColor).ignoresSafeArea())
        .animation(.easeInOut(duration: 0.2), value: workspace.selection == .screenshot)
        // Échap annule la capture d'écran en cours (et jamais ne ferme l'éditeur).
        .onEscape(enabled: workspace.selection == .screenshot) { workspace.finishScreenshot() }
        // … et fait sortir du mode focus (sauf si la palette rapide est ouverte : elle se ferme d'abord).
        .onEscape(enabled: workspace.isFocusMode && workspace.quickPalette == nil) { workspace.toggleFocus() }
        .focusedSceneValue(\.editorActions, commandActions)
        .sheet(item: $workspace.capture) { capture in
            ScreenshotResultView(capture: capture, targets: insertTargets(for: capture))
                .closesOnEscape()
        }
        .sheet(isPresented: $isPickingNote) {
            NotePickerView(excluded: workspace.panes.map(\.url)) { url in
                workspace.open(url, beside: true)
            }
            .environment(workspace.store)
        }
        // Les erreurs (enregistrement, renommage, export…) : l'alerte de la
        // bibliothèque ne peut pas s'afficher par-dessus l'éditeur.
        .alert(workspace.store.error?.title ?? "", isPresented: Binding(
            get: { workspace.store.error != nil },
            set: { if !$0 { workspace.store.error = nil } }
        ), presenting: workspace.store.error) { _ in
            Button("OK", role: .cancel) {}
        } message: { error in
            if !error.message.isEmpty { Text(error.message) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { workspace.saveAll() }
        }
        .task {
            // Plusieurs minutes d'écriture comptent pour l'astuce « Mode focus ».
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(300))
                if !Task.isCancelled { workspace.noteLongWritingSession() }
            }
        }
    }

    // MARK: - Raccourcis clavier

    /// Actions du menu et du clavier, pour le volet actif. Construites à chaque
    /// rendu à partir de l'état observé, pour que le menu suive (annuler, sélection…).
    private var commandActions: EditorCommandActions {
        let workspace = workspace
        var actions = EditorCommandActions()
        guard let pane = workspace.active else { return actions }
        // Une feuille est ouverte par-dessus l'éditeur : rien ne vise la note.
        if workspace.capture != nil || isPickingNote || workspace.pageOverviewPaneID != nil {
            return actions
        }

        actions.newNote = { workspace.openNewNote() }
        actions.close = {
            if workspace.isSplit {
                workspace.closePane(pane)
            } else {
                workspace.closeAll()
                dismiss()
            }
        }
        actions.toggleFocus = { workspace.toggleFocus() }
        actions.selectTool = { workspace.select($0) }
        actions.zoomIn = { pane.zoomIn() }
        actions.zoomOut = { pane.zoomOut() }
        actions.actualSize = { pane.setZoom(percent: 100) }
        actions.fitToWidth = { pane.fitToWidth() }
        actions.addPage = { pane.addPage(after: pane.currentPage) }
        actions.showPages = { workspace.pageOverviewPaneID = pane.id }
        // Pas encore de recherche dans la note : la commande reste grisée.
        actions.find = nil

        // Pendant la saisie du titre, annuler, copier, coller… vont au champ texte.
        guard !workspace.isEditingTitle else { return actions }
        actions.undo = { pane.undo() }
        actions.redo = { pane.redo() }
        actions.canUndo = pane.canUndo
        actions.canRedo = pane.canRedo
        if pane.hasSelection {
            actions.deleteSelection = { pane.deleteSelection() }
            actions.copySelection = { pane.copySelection() }
            actions.cutSelection = { pane.cutSelection() }
        }
        // Toujours publié : une copie faite dans une autre app (Split View)
        // ne prévient pas l'éditeur, et `paste()` ne fait rien s'il n'y a
        // rien à coller.
        actions.paste = { pane.paste(atViewPoint: nil) }
        return actions
    }

    // MARK: - Volets

    @ViewBuilder private func panes(in size: CGSize) -> some View {
        // Le séparateur ne prend qu'un point ; sa zone tactile déborde sur les volets.
        let dividerWidth: CGFloat = 1
        let available = max(size.width - (workspace.isSplit ? dividerWidth : 0), 1)
        HStack(spacing: 0) {
            ForEach(Array(workspace.panes.enumerated()), id: \.element.id) { index, pane in
                if index == 1 {
                    SplitDivider(fraction: $workspace.splitFraction, totalWidth: size.width)
                        .frame(width: dividerWidth)
                        .zIndex(1)
                }
                NotePaneView(
                    model: pane,
                    workspace: workspace,
                    isFirst: index == 0,
                    isLast: index == workspace.panes.count - 1,
                    onBack: {
                        workspace.closeAll()
                        dismiss()
                    },
                    onPickNote: { isPickingNote = true }
                )
                .frame(width: workspace.isSplit
                        ? available * (index == 0 ? workspace.splitFraction : 1 - workspace.splitFraction)
                        : available)
            }
        }
        .ignoresSafeArea(.container, edges: .bottom)
    }

    private func insertTargets(for capture: CapturedImage) -> [ScreenshotResultView.Target] {
        let ordered = workspace.panes.sorted { a, _ in a.id == capture.sourceID }
        return ordered.map { pane in
            let label = workspace.isSplit
                ? (pane.id == capture.sourceID ? "Insérer ici" : "Insérer dans « \(pane.title) »")
                : "Insérer dans la note"
            return ScreenshotResultView.Target(title: label) { [weak pane] image in
                pane?.insertImage(image)
            }
        }
    }
}

/// Bouton pour sortir du mode focus.
private struct FocusExitButton: View {
    let action: () -> Void
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 44

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.down.right.and.arrow.up.left")
                .font(.body.weight(.semibold))
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Quitter le mode focus")
    }
}

/// Filet fin entre les deux notes, avec une poignée centrale ; on le fait
/// glisser pour redimensionner. La zone tactile, transparente, déborde du filet.
struct SplitDivider: View {
    @Binding var fraction: CGFloat
    let totalWidth: CGFloat
    @State private var startFraction: CGFloat?
    @State private var isHovering = false

    /// Largeur de la zone qu'on peut saisir.
    private static let hitWidth: CGFloat = 24

    private var isDragging: Bool { startFraction != nil }

    var body: some View {
        Rectangle()
            .fill(Color(uiColor: .separator))
            .overlay {
                Capsule()
                    .fill(isDragging ? Color.accentColor : Color(uiColor: isHovering ? .secondaryLabel : .tertiaryLabel))
                    .frame(width: isDragging || isHovering ? 6 : 4, height: isDragging ? 72 : 48)
                    .animation(.snappy(duration: 0.2), value: isDragging)
                    .animation(.snappy(duration: 0.2), value: isHovering)
                    .frame(width: Self.hitWidth)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onHover { isHovering = $0 }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let start = startFraction ?? fraction
                                if startFraction == nil { startFraction = fraction }
                                let proposed = start + value.translation.width / max(totalWidth, 1)
                                fraction = min(max(proposed, 0.2), 0.8)
                            }
                            .onEnded { _ in startFraction = nil }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.snappy) { fraction = 0.5 }
                    }
                    .sensoryFeedback(.selection, trigger: isDragging)
                    .accessibilityElement()
                    .accessibilityLabel("Séparation entre les deux notes")
                    .accessibilityValue("\(Int(fraction * 100)) %")
                    .accessibilityHint("Faites glisser pour redimensionner. Touchez deux fois pour partager à parts égales.")
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: fraction = min(fraction + 0.05, 0.8)
                        case .decrement: fraction = max(fraction - 0.05, 0.2)
                        @unknown default: break
                        }
                    }
            }
    }
}

/// Un volet : en-tête de la note et canvas.
struct NotePaneView: View {
    @Bindable var model: NoteEditorModel
    let workspace: EditorWorkspace
    /// Le premier volet porte le bouton retour, le dernier le menu de partage d'écran.
    var isFirst = true
    var isLast = true
    var onBack: () -> Void = {}
    var onPickNote: () -> Void = {}

    static let headerHeight: CGFloat = 58

    @State private var isPickingPhoto = false
    @State private var photoItem: PhotosPickerItem?
    @State private var isImportingPDF = false
    @State private var isPlottingFunction = false
    @State private var shareItem: ShareItem?
    @State private var isExporting = false
    @State private var pageToDelete: Int?
    @State private var recognized: RecognizedText?
    @State private var width: CGFloat = 1024
    @FocusState private var isTitleFocused: Bool
    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .body) private var controlSize: CGFloat = 40

    private var isActive: Bool { workspace.isActive(model) }
    /// Volet étroit (Split View, Slide Over, deux notes) : l'en-tête se resserre
    /// et les commandes secondaires passent dans le menu « … ».
    private var isCompact: Bool { width < 560 }

    var body: some View {
        VStack(spacing: 0) {
            if !workspace.isFocusMode {
                header
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            NoteCanvas(model: model)
                .overlay {
                    if model.selectedImage != nil {
                        ImageSelectionOverlay(model: model)
                    }
                }
                .overlay {
                    if model.curveSelection != nil {
                        FunctionCurveOverlay(model: model)
                    }
                }
                .overlay {
                    if model.formula != nil {
                        FormulaBubble(model: model)
                    }
                }
                .overlay {
                    if model.lassoSelection != nil {
                        LassoSelectionOverlay(
                            model: model,
                            canSend: workspace.isSplit,
                            otherTitle: workspace.panes.first { $0.id != model.id }?.title,
                            onSend: { workspace.sendSelection(from: model) },
                            onRecognize: recognizeSelection
                        )
                    }
                }
                .overlay(alignment: .bottom) {
                    if let feedback = model.gestureFeedback {
                        Label(feedback.text, systemImage: feedback.symbol)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .glassEffect(.regular, in: .capsule)
                            .padding(.bottom, NoteEditorView.toolbarClearance + 16)
                            .transition(.scale(scale: 0.8).combined(with: .opacity))
                            .id(feedback.id)
                            .task(id: feedback.id) {
                                try? await Task.sleep(for: .seconds(0.9))
                                withAnimation(.easeOut(duration: 0.2)) {
                                    if model.gestureFeedback == feedback { model.gestureFeedback = nil }
                                }
                            }
                            .allowsHitTesting(false)
                    }
                }
                .animation(.snappy(duration: 0.2), value: model.gestureFeedback)
                .overlay {
                    if let request = workspace.quickPalette, request.paneID == model.id {
                        EditorQuickPalette(workspace: workspace, anchor: request.anchor)
                            .id(request.id)
                            .transition(.scale(scale: 0.92).combined(with: .opacity))
                    }
                }
                .animation(.snappy(duration: 0.2), value: workspace.quickPalette)
                .overlay {
                    if workspace.selection == .screenshot {
                        ScreenshotOverlay(
                            onCapture: { rect in workspace.capture(in: model, viewRect: rect) },
                            onCaptureVisible: { workspace.capture(in: model, viewRect: nil) },
                            onCancel: { workspace.finishScreenshot() }
                        )
                        .transition(.opacity)
                    }
                }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: model.gestureFeedback) { _, feedback in
            // Le geste a été trouvé : son astuce n'a plus lieu d'être.
            switch feedback?.symbol {
            case "arrow.uturn.backward": UndoGestureTip().invalidate(reason: .actionPerformed)
            case "scribble.variable": ShapeHoldTip().invalidate(reason: .actionPerformed)
            default: break
            }
        }
        .onChange(of: isTitleFocused) { _, focused in
            workspace.isEditingTitle = focused
            if focused {
                workspace.activate(model)
            } else {
                commitTitle()
            }
        }
        .confirmationDialog(
            "Supprimer la page \((pageToDelete ?? 0) + 1) ?",
            isPresented: Binding(get: { pageToDelete != nil }, set: { if !$0 { pageToDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Supprimer la page", role: .destructive) {
                if let page = pageToDelete { model.deletePage(page) }
            }
        } message: {
            Text("Son contenu sera effacé. Vous pourrez annuler.")
        }
        .photosPicker(isPresented: $isPickingPhoto, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) {
            guard let item = photoItem else { return }
            photoItem = nil
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                    model.insertImage(image)
                } else {
                    workspace.store.report(
                        "Impossible d'insérer la photo",
                        "La photo n'a pas pu être chargée. Si elle est stockée dans iCloud, vérifiez votre connexion puis réessayez."
                    )
                }
            }
        }
        .fileImporter(isPresented: $isImportingPDF, allowedContentTypes: [.pdf]) { result in
            guard case .success(let url) = result else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url), model.insertPDF(data) else {
                workspace.store.report(
                    "Impossible d'importer ce PDF",
                    "Le fichier est peut-être endommagé ou protégé par un mot de passe."
                )
                return
            }
        }
        .sheet(isPresented: $isPlottingFunction) {
            PlotFunctionSheet(model: model)
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.url])
        }
        .sheet(isPresented: Binding(
            get: { workspace.pageOverviewPaneID == model.id },
            set: { if !$0, workspace.pageOverviewPaneID == model.id { workspace.pageOverviewPaneID = nil } }
        )) {
            PageOverviewView(model: model)
                .closesOnEscape()
        }
        .sheet(item: $recognized) { item in
            RecognizedTextView(item: item)
        }
    }

    /// Convertit l'écriture sélectionnée en texte (sur l'appareil).
    private func recognizeSelection() {
        guard let image = model.selectionImage(scale: 2)?.cgImage else { return }
        recognized = RecognizedText(text: nil)
        Task {
            let text = await HandwritingRecognizer.recognize(image: image)
            recognized = RecognizedText(text: text)
        }
    }

    // MARK: - En-tête

    private var header: some View {
        HStack(spacing: isCompact ? 8 : 12) {
            if isFirst {
                Button(action: onBack) {
                    Image(systemName: "chevron.backward")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: controlSize, height: controlSize)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Bibliothèque")
            }

            titleBlock
                .layoutPriority(1)

            if isExporting {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Export en cours")
            }

            actionGroup
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(minHeight: Self.headerHeight)
        .background(headerBackground)
        .overlay(alignment: .bottom) {
            if workspace.isSplit && isActive {
                Capsule().fill(Color.accentColor).frame(height: 3).padding(.horizontal, 14)
            } else {
                Rectangle().fill(Color(uiColor: .separator)).frame(height: 1 / displayScale)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { workspace.activate(model) }
    }

    /// Fond système (clair ou sombre) ; en Split View, le volet inactif est
    /// légèrement en retrait.
    private var headerBackground: some View {
        Color(uiColor: workspace.isSplit && !isActive ? .secondarySystemBackground : .systemBackground)
            .ignoresSafeArea(edges: .top)
    }

    /// Titre modifiable sur place et, dessous, la page et l'état d'enregistrement.
    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 1) {
            TextField("Titre", text: $model.title)
                .font(.headline)
                .foregroundStyle(workspace.isSplit && !isActive ? .secondary : .primary)
                .textFieldStyle(.plain)
                .submitLabel(.done)
                .autocorrectionDisabled()
                .focused($isTitleFocused)
                .onSubmit { isTitleFocused = false }
                .onKeyPress(.escape) {
                    // Échap annule la saisie, sans fermer l'éditeur.
                    model.title = savedTitle
                    isTitleFocused = false
                    return .handled
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(uiColor: .tertiarySystemFill))
                        .opacity(isTitleFocused ? 1 : 0)
                )
                .padding(.horizontal, -6)
                .accessibilityLabel("Titre de la note")
                .accessibilityHint("Modifiez le texte pour renommer la note.")

            HStack(spacing: 8) {
                Button {
                    workspace.pageOverviewPaneID = model.id
                } label: {
                    ViewThatFits(in: .horizontal) {
                        Text("Page \(model.currentPage + 1) sur \(model.pages.count)")
                        Text("\(model.currentPage + 1)/\(model.pages.count)")
                    }
                    .monospacedDigit()
                    .lineLimit(1)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Page \(model.currentPage + 1) sur \(model.pages.count)")
                .accessibilityHint("Affiche toutes les pages.")

                SaveStatusIndicator(model: model)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    /// Nom actuel du fichier (le titre avant modification).
    private var savedTitle: String {
        model.url.deletingPathExtension().lastPathComponent
    }

    /// Valide le titre saisi (Retour ou perte du focus). Vide : on garde l'ancien.
    private func commitTitle() {
        let trimmed = model.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            model.title = savedTitle
            return
        }
        if trimmed != model.title { model.title = trimmed }
        model.commitTitle()
    }

    /// Zoom, mode focus, deux notes côte à côte, options et fermeture du volet.
    private var actionGroup: some View {
        HStack(spacing: 0) {
            if !isCompact {
                zoomMenu
                Button {
                    workspace.toggleFocus()
                } label: {
                    headerIcon("arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Mode focus")

                if isLast {
                    splitMenu
                }
            }

            optionsMenu

            if workspace.isSplit {
                Button {
                    workspace.closePane(model)
                } label: {
                    headerIcon("xmark")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Fermer cette note")
            }
        }
        .padding(.horizontal, 4)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private func headerIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.body.weight(.semibold))
            .foregroundStyle(.primary)
            .frame(width: controlSize - 2, height: controlSize)
            .contentShape(Rectangle())
    }

    /// Le pourcentage seul ; un toucher ouvre les commandes de zoom.
    private var zoomMenu: some View {
        Menu {
            zoomItems
        } label: {
            Text("\(model.zoomPercent)\u{202F}%")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(.primary)
                .padding(.horizontal, 8)
                .frame(minWidth: 52, minHeight: controlSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Zoom")
        .accessibilityValue("\(model.zoomPercent) pour cent")
    }

    @ViewBuilder private var zoomItems: some View {
        Button(action: model.zoomIn) {
            Label("Zoom avant", systemImage: "plus.magnifyingglass")
        }
        .disabled(model.zoomPercent >= (NoteEditorModel.zoomSteps.last ?? 400))
        Button(action: model.zoomOut) {
            Label("Zoom arrière", systemImage: "minus.magnifyingglass")
        }
        .disabled(model.zoomPercent <= (NoteEditorModel.zoomSteps.first ?? 25))
        Button(action: model.fitToWidth) {
            Label("Ajuster à la largeur", systemImage: "arrow.left.and.right")
        }
        Section {
            ForEach([200, 150, 125, 100, 75, 50], id: \.self) { step in
                Button {
                    model.setZoom(percent: step)
                } label: {
                    if step == model.zoomPercent {
                        Label("\(step) %", systemImage: "checkmark")
                    } else {
                        Text("\(step) %")
                    }
                }
            }
        }
    }

    @ViewBuilder private var splitItems: some View {
        Button(action: onPickNote) {
            Label(workspace.isSplit ? "Remplacer l'autre note…" : "Ouvrir une note à côté…", systemImage: "rectangle.split.2x1")
        }
        Button {
            workspace.openNewNoteBeside()
        } label: {
            Label("Nouvelle note à côté", systemImage: "square.and.pencil")
        }
        if workspace.isSplit, let active = workspace.active {
            Divider()
            Button {
                for pane in workspace.panes where pane.id != active.id {
                    workspace.closePane(pane)
                }
            } label: {
                Label("Garder seulement « \(active.title) »", systemImage: "rectangle")
            }
        }
    }

    private var splitMenu: some View {
        Menu {
            splitItems
        } label: {
            headerIcon(workspace.isSplit ? "rectangle.split.2x1.fill" : "rectangle.split.2x1")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Deux notes côte à côte")
    }

    private var optionsMenu: some View {
        Menu {
            Button {
                focusTitle()
            } label: {
                Label("Renommer", systemImage: "pencil")
            }

            // En-tête étroit : ce qui ne tient plus dans la barre passe ici.
            if isCompact {
                Section {
                    Menu {
                        zoomItems
                    } label: {
                        Label("Zoom (\(model.zoomPercent) %)", systemImage: "plus.magnifyingglass")
                    }
                    Button {
                        workspace.toggleFocus()
                    } label: {
                        Label("Mode focus", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                    if isLast {
                        Menu {
                            splitItems
                        } label: {
                            Label("Deux notes côte à côte", systemImage: "rectangle.split.2x1")
                        }
                    }
                }
            }

            Picker(selection: $model.paper) {
                ForEach(PaperStyle.allCases) { style in
                    Label(style.title, systemImage: style.symbol).tag(style)
                }
            } label: {
                Label("Papier", systemImage: "doc.plaintext")
            }
            .pickerStyle(.menu)

            Section("Insérer") {
                Button {
                    model.paste(atViewPoint: nil)
                } label: {
                    Label("Coller", systemImage: "doc.on.clipboard")
                }
                .disabled(!model.pasteboardCanPaste)
                Button { isPickingPhoto = true } label: {
                    Label("Photo…", systemImage: "photo")
                }
                Button { isImportingPDF = true } label: {
                    Label("Pages d'un PDF…", systemImage: "doc.richtext")
                }
                Button { isPlottingFunction = true } label: {
                    Label("Tracer une fonction…", systemImage: "function")
                }
            }

            Section("Pages") {
                Button { workspace.pageOverviewPaneID = model.id } label: {
                    Label("Toutes les pages…", systemImage: "square.grid.2x2")
                }
                Button { model.addPage(after: model.currentPage) } label: {
                    Label("Ajouter une page après celle-ci", systemImage: "plus.rectangle.portrait")
                }
                Button { model.addPage() } label: {
                    Label("Ajouter une page à la fin", systemImage: "doc.badge.plus")
                }
                Button(role: .destructive) { pageToDelete = model.currentPage } label: {
                    Label("Supprimer la page \(model.currentPage + 1)", systemImage: "trash")
                }
                .disabled(model.pages.count <= 1)
            }

            Button {
                exportPDF()
            } label: {
                Label("Exporter en PDF…", systemImage: "square.and.arrow.up")
            }
            .disabled(isExporting)
        } label: {
            headerIcon("ellipsis")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Options de la note")
    }

    /// « Renommer » : met le focus sur le titre, une fois le menu refermé.
    private func focusTitle() {
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            isTitleFocused = true
        }
    }

    private func exportPDF() {
        model.saveNow()
        isExporting = true
        let url = model.url
        let title = model.title
        Task {
            defer { isExporting = false }
            do {
                shareItem = ShareItem(url: try await NoteExporter.exportPDF(of: [url], title: title))
            } catch {
                workspace.store.report("Impossible d'exporter la note", error: error)
            }
        }
    }
}

extension View {
    /// Feuille sans bouton « Annuler » : la touche Échap la ferme quand même.
    func closesOnEscape() -> some View {
        modifier(CloseOnEscape())
    }

    /// La touche Échap déclenche `action` tant que `enabled` est vrai.
    func onEscape(enabled: Bool = true, perform action: @escaping () -> Void) -> some View {
        background {
            if enabled {
                Button("Annuler", action: action)
                    .keyboardShortcut(.cancelAction)
                    .opacity(0)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct CloseOnEscape: ViewModifier {
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content.onEscape { dismiss() }
    }
}

/// Petit message en bas de l'écran.
struct NoticeView: View {
    let text: String
    let symbol: String

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
            .allowsHitTesting(false)
    }
}


/// Image sélectionnée : on la déplace, on la redimensionne par le coin, on la
/// copie ou on la supprime. Toucher ailleurs la désélectionne.
struct ImageSelectionOverlay: View {
    let model: NoteEditorModel
    @State private var startFrame: CGRect?

    var body: some View {
        if let item = model.selectedImage {
            let rect = model.viewRect(for: item.frame)
            let zoom = max(model.viewport.zoom, 0.01)
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture { model.selectedImageID = nil }

                Rectangle()
                    .fill(Color.accentColor.opacity(0.06))
                    .overlay(Rectangle().strokeBorder(Color.accentColor, lineWidth: 2))
                    .frame(width: rect.width, height: rect.height)
                    .contentShape(Rectangle())
                    .gesture(
                        // Repère global : l'image se déplace sous le doigt.
                        DragGesture(minimumDistance: 2, coordinateSpace: .global)
                            .onChanged { value in
                                let start = beginIfNeeded(item.frame)
                                let frame = start.offsetBy(dx: value.translation.width / zoom, dy: value.translation.height / zoom)
                                model.setFrame(frame, ofImage: item.id)
                            }
                            .onEnded { _ in end() }
                    )
                    .offset(x: rect.minX, y: rect.minY)

                Circle()
                    .fill(.white)
                    .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 2.5))
                    .frame(width: 26, height: 26)
                    .contentShape(Circle().inset(by: -12))
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let start = beginIfNeeded(item.frame)
                                let aspect = start.height / max(start.width, 1)
                                let width = max(40, start.width + value.translation.width / zoom)
                                model.setFrame(CGRect(x: start.minX, y: start.minY, width: width, height: width * aspect), ofImage: item.id)
                            }
                            .onEnded { _ in end() }
                    )
                    .offset(x: rect.maxX - 13, y: rect.maxY - 13)
                    .accessibilityLabel("Redimensionner l'image")
                    .accessibilityHint("Faites glisser pour agrandir ou réduire l'image.")

                HStack(spacing: 0) {
                    actionButton("Copier", symbol: "doc.on.doc") { model.copySelectedImage() }
                    actionButton("Supprimer", symbol: "trash", role: .destructive) { model.deleteSelectedImage() }
                    actionButton("OK", symbol: "checkmark") { model.selectedImageID = nil }
                }
                .padding(.horizontal, 4)
                .glassEffect(.regular.interactive(), in: .capsule)
                .fixedSize()
                .offset(x: max(8, rect.minX), y: max(8, rect.minY - 58))
            }
        }
    }

    /// Bouton simple dans la capsule (zone tactile d'au moins 44 pt).
    private func actionButton(_ title: String, symbol: String, role: ButtonRole? = nil, action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.titleAndIcon)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(role == .destructive ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func beginIfNeeded(_ frame: CGRect) -> CGRect {
        if let startFrame { return startFrame }
        startFrame = frame
        model.beginImageEdit()
        return frame
    }

    private func end() {
        startFrame = nil
        model.endImageEdit()
    }
}

struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

/// Feuille de partage iOS (Enregistrer dans Fichiers, AirDrop, Mail…).
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Choix de la note à ouvrir à côté : récentes, puis navigation dans les dossiers.
struct NotePickerView: View {
    let excluded: [URL]
    let onPick: (URL) -> Void

    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            NotePickerFolderList(folder: nil, excluded: excluded, pick: pick)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Annuler") { dismiss() }
                    }
                }
        }
    }

    private func pick(_ url: URL) {
        onPick(url)
        dismiss()
    }
}

private struct NotePickerFolderList: View {
    let folder: URL?
    let excluded: [URL]
    let pick: (URL) -> Void

    @Environment(LibraryStore.self) private var store
    @State private var folders: [FileItem] = []
    @State private var notes: [FileItem] = []
    @State private var recents: [FileItem] = []
    @State private var query = ""

    private func isExcluded(_ url: URL) -> Bool {
        excluded.contains { $0.standardizedFileURL == url.standardizedFileURL }
    }

    var body: some View {
        List {
            if folder == nil && query.isEmpty && !recents.isEmpty {
                Section("Récents") {
                    ForEach(recents) { noteRow($0) }
                }
            }
            if query.isEmpty && !folders.isEmpty {
                Section("Dossiers") {
                    ForEach(folders) { item in
                        NavigationLink {
                            NotePickerFolderList(folder: item.url, excluded: excluded, pick: pick)
                        } label: {
                            Label {
                                Text(item.name)
                            } icon: {
                                Image(systemName: "folder.fill").foregroundStyle(item.folderColor.color.gradient)
                            }
                        }
                    }
                }
            }
            Section(query.isEmpty ? "Notes" : "Résultats") {
                if notes.isEmpty {
                    Text(query.isEmpty ? "Aucune note ici." : "Aucune note trouvée.")
                        .foregroundStyle(.secondary)
                }
                ForEach(notes) { noteRow($0) }
            }
        }
        .navigationTitle(folder.map(store.displayName(of:)) ?? "Ouvrir à côté")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Rechercher une note")
        .task(id: query) { load() }
    }

    private func noteRow(_ item: FileItem) -> some View {
        Button {
            pick(item.url)
        } label: {
            HStack(spacing: 12) {
                NoteThumbnail(url: item.url, modified: item.modificationDate, width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).foregroundStyle(.primary)
                    Text(item.subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .disabled(isExcluded(item.url))
    }

    private func load() {
        let root = folder ?? store.rootURL
        if query.isEmpty {
            let items = store.items(in: root).sorted(by: .name, ascending: true)
            folders = items.filter(\.isFolder)
            notes = items.filter { !$0.isFolder }
            recents = folder == nil ? Array(store.recentNotes(limit: 6)) : []
        } else {
            notes = store.allItems(under: root)
                .filter { !$0.isFolder && $0.name.localizedStandardContains(query) }
                .sorted(by: .name, ascending: true)
        }
    }
}
