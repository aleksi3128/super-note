import PencilKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Sélection au lasso

/// Cadre de la sélection : on la déplace ; on change sa largeur (bord droit),
/// sa hauteur (bord bas) ou les deux (coin), indépendamment l'une de l'autre
/// sauf si les proportions sont verrouillées. Une barre propose couleur,
/// épaisseur, duplication, conversion en texte…
/// Seuls le cadre et la barre captent les touchers : on peut défiler autour.
struct LassoSelectionOverlay: View {
    let model: NoteEditorModel
    var canSend = false
    var otherTitle: String?
    var onSend: () -> Void = {}
    var onRecognize: () -> Void = {}

    @State private var startBounds: CGRect?
    @State private var isPickingColor = false
    /// Dernière couleur appliquée depuis le nuancier (ajoutée aux récentes à sa fermeture).
    @State private var recolorChoice: RGBAColor?
    @Environment(ToolPalette.self) private var palette
    @State private var barWidth: CGFloat = 400
    @State private var containerSize: CGSize = .zero
    /// Proportions verrouillées : largeur et hauteur changent ensemble.
    @AppStorage("lassoKeepsProportions") private var keepsProportions = false

    private enum Resize { case corner, width, height }

    private var zoom: CGFloat { max(model.viewport.zoom, 0.01) }

    var body: some View {
        if let selection = model.lassoSelection {
            let rect = model.viewRect(for: selection.bounds)
            ZStack(alignment: .topLeading) {
                if let preview = model.selectionPreview {
                    let previewRect = model.viewRect(for: preview.bounds)
                    Image(uiImage: preview.image)
                        .resizable()
                        .frame(width: previewRect.width, height: previewRect.height)
                        .offset(x: previewRect.minX, y: previewRect.minY)
                        .allowsHitTesting(false)
                }

                Rectangle()
                    .fill(Color.accentColor.opacity(0.05))
                    .overlay(Rectangle().strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
                    .frame(width: max(rect.width, 24), height: max(rect.height, 24))
                    .contentShape(Rectangle())
                    .gesture(
                        // Repère global : la vue se déplace avec la sélection,
                        // une translation mesurée dans son propre repère saccaderait.
                        DragGesture(minimumDistance: 2, coordinateSpace: .global)
                            .onChanged { value in
                                begin(selection.bounds)
                                model.updateSelectionTransform(
                                    CGAffineTransform(translationX: value.translation.width / zoom, y: value.translation.height / zoom)
                                )
                            }
                            .onEnded { value in
                                end(CGAffineTransform(translationX: value.translation.width / zoom, y: value.translation.height / zoom))
                            }
                    )
                    .offset(x: rect.minX, y: rect.minY)
                    .accessibilityLabel("Sélection : glissez pour la déplacer")

                let frame = CGRect(x: rect.minX, y: rect.minY, width: max(rect.width, 24), height: max(rect.height, 24))
                if frame.height >= 48 {
                    resizeHandle(.width, bounds: selection.bounds)
                        .offset(x: frame.maxX - 6, y: frame.midY - 14)
                }
                if frame.width >= 48 {
                    resizeHandle(.height, bounds: selection.bounds)
                        .offset(x: frame.midX - 14, y: frame.maxY - 6)
                }
                resizeHandle(.corner, bounds: selection.bounds)
                    .offset(x: frame.maxX - 12, y: frame.maxY - 12)

                if model.selectionPreview == nil && startBounds == nil {
                    ViewThatFits(in: .horizontal) {
                        actionBar(hasInk: !selection.strokeIndices.isEmpty, showsTitles: true)
                        actionBar(hasInk: !selection.strokeIndices.isEmpty, showsTitles: false)
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { barWidth = $0 }
                    .frame(width: max(containerSize.width - 16, 100), alignment: .leading)
                    .offset(
                        x: min(max(8, rect.minX), max(8, containerSize.width - barWidth - 8)),
                        y: rect.minY > 70 ? rect.minY - 60 : min(rect.maxY + 14, containerSize.height - 60)
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { containerSize = $0 }
            // Le modèle des formules se charge pendant qu'on choisit l'action.
            .onAppear { MathRecognizer.shared.warmUp() }
        }
    }

    private func actionBar(hasInk: Bool, showsTitles: Bool) -> some View {
        HStack(spacing: 0) {
            if hasInk {
                barButton("Couleur", systemImage: "paintpalette", showsTitle: showsTitles) {
                    recolorChoice = nil
                    isPickingColor = true
                }
                    .popover(isPresented: $isPickingColor) {
                        colorGrid.presentationCompactAdaptation(.popover)
                    }
                // Le menu reste ouvert : on affine ou épaissit en plusieurs touchers.
                Menu {
                    Button { model.scaleSelectionThickness(by: 1.33) } label: {
                        Label("Plus épais", systemImage: "plus")
                    }
                    Button { model.scaleSelectionThickness(by: 0.75) } label: {
                        Label("Plus fin", systemImage: "minus")
                    }
                } label: {
                    barLabel("Épaisseur", systemImage: "lineweight", showsTitle: showsTitles)
                }
                .menuActionDismissBehavior(.disabled)
                .menuIndicator(.hidden)
                .tint(.primary)
                .accessibilityLabel("Épaisseur du trait")
                if model.lassoCurveStrokeIndex != nil {
                    barButton("Courbe", systemImage: "function", showsTitle: showsTitles,
                              accessibilityTitle: "Modifier la courbe") { model.editLassoCurve() }
                }
                separator
            }
            barButton(keepsProportions ? "Proportions" : "Libre", systemImage: keepsProportions ? "lock" : "lock.open",
                      showsTitle: showsTitles,
                      accessibilityTitle: keepsProportions ? "Proportions verrouillées" : "Largeur et hauteur indépendantes") {
                keepsProportions.toggle()
            }
            barButton("Copier", systemImage: "doc.on.doc", showsTitle: showsTitles) { model.copySelection() }
            barButton("Couper", systemImage: "scissors", showsTitle: showsTitles) { model.cutSelection() }
            if model.hasInkOnPasteboard {
                barButton("Coller", systemImage: "doc.on.clipboard", showsTitle: showsTitles) { model.paste() }
            }
            barButton("Dupliquer", systemImage: "plus.square.on.square", showsTitle: showsTitles) { model.duplicateSelection() }
            if hasInk {
                barButton("Texte", systemImage: "character.cursor.ibeam", showsTitle: showsTitles,
                          accessibilityTitle: "Convertir en texte", action: onRecognize)
                barButton("Formule", systemImage: "x.squareroot", showsTitle: showsTitles,
                          accessibilityTitle: "Lire la formule") { model.readSelectedFormula() }
            }
            if canSend {
                barButton("Vers « \(otherTitle ?? "l'autre note") »", systemImage: "arrow.right.doc.on.clipboard",
                          showsTitle: showsTitles, accessibilityTitle: "Copier dans « \(otherTitle ?? "l'autre note") »",
                          action: onSend)
            }
            separator
            barButton("Supprimer", systemImage: "trash", showsTitle: false, tint: .red) { model.deleteSelection() }
            barButton("Terminé", systemImage: "checkmark", showsTitle: false) { model.clearLassoSelection() }
        }
        .font(.subheadline.weight(.medium))
        .lineLimit(1)
        .padding(.horizontal, 6)
        .glassEffect(.regular, in: .capsule)
        .fixedSize()
    }

    /// Bouton simple (la capsule de verre fait déjà office de fond), zone
    /// tactile d'au moins 44 points.
    private func barButton(
        _ title: String, systemImage: String, showsTitle: Bool, accessibilityTitle: String? = nil,
        tint: Color = .primary, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            barLabel(title, systemImage: systemImage, showsTitle: showsTitle)
        }
        .buttonStyle(.plain)
        .foregroundStyle(tint)
        .accessibilityLabel(accessibilityTitle ?? title)
    }

    private func barLabel(_ title: String, systemImage: String, showsTitle: Bool) -> some View {
        Label(title, systemImage: systemImage)
            .labelStyle(SelectionLabelStyle(showsTitle: showsTitle))
            .padding(.horizontal, showsTitle ? 10 : 0)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Capsule())
    }

    private var separator: some View {
        Divider()
            .frame(height: 22)
            .padding(.horizontal, 4)
    }

    private var colorGrid: some View {
        SystemColorPicker(color: Binding(
            get: { recolorChoice ?? model.selectionInkColor ?? RGBAColor(UIColor.black) },
            set: { color in
                recolorChoice = color
                model.recolorSelection(color)
            }
        ))
        .compactPicker()
        .padding(8)
        .onDisappear {
            if let recolorChoice { palette.addRecent(recolorChoice) }
        }
    }

    /// Poignée de redimensionnement : rond au coin, barrette sur les bords.
    private func resizeHandle(_ resize: Resize, bounds: CGRect) -> some View {
        let size: CGSize = switch resize {
        case .corner: CGSize(width: 24, height: 24)
        case .width: CGSize(width: 12, height: 28)
        case .height: CGSize(width: 28, height: 12)
        }
        return RoundedRectangle(cornerRadius: min(size.width, size.height) / 2)
            .fill(.white)
            .overlay(RoundedRectangle(cornerRadius: min(size.width, size.height) / 2).strokeBorder(Color.accentColor, lineWidth: 2.5))
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle().inset(by: -14))
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = begin(bounds)
                        model.updateSelectionTransform(scale(start, by: value.translation, resize))
                    }
                    .onEnded { value in
                        if let start = startBounds { end(scale(start, by: value.translation, resize)) }
                    }
            )
            .accessibilityLabel(resize == .corner ? "Redimensionner la sélection"
                                : resize == .width ? "Changer la largeur" : "Changer la hauteur")
    }

    /// Étirement depuis le coin haut gauche : largeur et hauteur
    /// indépendantes, ou ensemble si les proportions sont verrouillées.
    private func scale(_ start: CGRect, by translation: CGSize, _ resize: Resize) -> CGAffineTransform {
        let width = max(start.width, 1), height = max(start.height, 1)
        var sx = max(0.15, (width + translation.width / zoom) / width)
        var sy = max(0.15, (height + translation.height / zoom) / height)
        switch resize {
        case .corner: if keepsProportions { sy = sx }
        case .width: sy = keepsProportions ? sx : 1
        case .height: sx = keepsProportions ? sy : 1
        }
        return CGAffineTransform(translationX: -start.minX, y: -start.minY)
            .concatenating(CGAffineTransform(scaleX: sx, y: sy))
            .concatenating(CGAffineTransform(translationX: start.minX, y: start.minY))
    }

    @discardableResult
    private func begin(_ bounds: CGRect) -> CGRect {
        if let startBounds { return startBounds }
        startBounds = bounds
        model.beginSelectionTransform()
        return bounds
    }

    private func end(_ transform: CGAffineTransform) {
        model.endSelectionTransform(transform)
        startBounds = nil
    }
}

/// Titres affichés s'il y a la place, sinon seulement les icônes.
private struct SelectionLabelStyle: LabelStyle {
    let showsTitle: Bool

    func makeBody(configuration: Configuration) -> some View {
        if showsTitle {
            HStack(spacing: 6) {
                configuration.icon
                configuration.title
            }
        } else {
            configuration.icon
        }
    }
}

// MARK: - Texte reconnu

struct RecognizedText: Identifiable {
    let id = UUID()
    /// nil pendant la reconnaissance.
    var text: String?
}

/// Résultat de « Texte » : l'écriture sélectionnée, convertie et modifiable.
struct RecognizedTextView: View {
    let item: RecognizedText
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var didCopy = false

    var body: some View {
        NavigationStack {
            Group {
                if item.text == nil {
                    ProgressView("Reconnaissance de l'écriture…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if text.isEmpty && item.text?.isEmpty == true {
                    ContentUnavailableView(
                        "Aucun texte reconnu",
                        systemImage: "character.cursor.ibeam",
                        description: Text("Essayez d'entourer des mots écrits plus nettement.")
                    )
                } else {
                    TextEditor(text: $text)
                        .font(.body)
                        .padding(12)
                }
            }
            .navigationTitle("Texte reconnu")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(didCopy ? "Copié" : "Copier") {
                        UIPasteboard.general.string = text
                        didCopy = true
                    }
                    .disabled(text.isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { text = item.text ?? "" }
        .onChange(of: item.text) { text = item.text ?? "" }
    }
}

// MARK: - Vue d'ensemble des pages

/// Toutes les pages en miniatures : toucher pour y aller, glisser pour
/// réorganiser, menu pour dupliquer, insérer ou supprimer.
struct PageOverviewView: View {
    let model: NoteEditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var version = 0
    @State private var renderer: NoteRenderer?
    @State private var dropTarget: Int?
    @State private var draggedPage: Int?
    @State private var pageToDelete: Int?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 18)], spacing: 22) {
                    ForEach(model.pages.indices, id: \.self) { index in
                        cell(index)
                    }
                }
                .padding(20)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("\(model.pages.count) page\(model.pages.count > 1 ? "s" : "")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        model.addPage()
                        refresh()
                    } label: {
                        Label("Ajouter une page", systemImage: "plus")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Text("Maintenez puis glissez une page pour la déplacer.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
            .confirmationDialog(
                "Supprimer la page \((pageToDelete ?? 0) + 1) ?",
                isPresented: Binding(get: { pageToDelete != nil }, set: { if !$0 { pageToDelete = nil } }),
                titleVisibility: .visible
            ) {
                Button("Supprimer la page", role: .destructive) {
                    if let page = pageToDelete {
                        model.deletePage(page)
                        refresh()
                    }
                }
            } message: {
                Text("Son contenu sera effacé. Vous pourrez annuler.")
            }
        }
        .task(id: version) { renderer = model.renderer }
    }

    private func cell(_ index: Int) -> some View {
        let isCurrent = index == model.currentPage
        return VStack(spacing: 6) {
            PageThumbnailView(model: model, renderer: renderer, index: index, version: version)
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isCurrent ? Color.accentColor : Color.primary.opacity(0.15),
                                      lineWidth: isCurrent ? 3 : 0.5)
                )
                .overlay(alignment: .leading) {
                    if dropTarget == index {
                        Capsule().fill(Color.accentColor).frame(width: 4).offset(x: -11)
                    }
                }
                .hoverEffect(.lift)
            Text("\(index + 1)")
                .font(.subheadline.weight(isCurrent ? .bold : .regular))
                .monospacedDigit()
        }
        .contentShape(Rectangle())
        .onTapGesture { go(to: index) }
        .contextMenu {
            Button { go(to: index) } label: {
                Label("Aller à cette page", systemImage: "arrow.right.circle")
            }
            Button { model.duplicatePage(index); refresh() } label: {
                Label("Dupliquer", systemImage: "plus.square.on.square")
            }
            Button { model.addPage(after: index); refresh() } label: {
                Label("Insérer une page vierge après", systemImage: "plus.rectangle.portrait")
            }
            Button(role: .destructive) { pageToDelete = index } label: {
                Label("Supprimer", systemImage: "trash")
            }
            .disabled(model.pages.count <= 1)
        }
        .onDrag {
            draggedPage = index
            return PageDrag.provider(noteID: model.id, page: index)
        } preview: {
            PageThumbnailView(model: model, renderer: renderer, index: index, version: version)
                .frame(width: 110)
        }
        .onDrop(of: [PageDrag.type], isTargeted: Binding(
            get: { dropTarget == index },
            set: { targeted in
                if targeted { dropTarget = index } else if dropTarget == index { dropTarget = nil }
            }
        )) { providers in
            defer { draggedPage = nil }
            guard let from = draggedPage, from != index,
                  providers.contains(where: { $0.hasItemConformingToTypeIdentifier(PageDrag.type.identifier) })
            else { return false }
            model.movePage(from: from, to: index)
            refresh()
            return true
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Page \(index + 1)\(isCurrent ? ", page affichée" : "")")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { go(to: index) }
        .accessibilityAction(named: "Dupliquer") { model.duplicatePage(index); refresh() }
        .accessibilityAction(named: "Déplacer avant") {
            guard index > 0 else { return }
            model.movePage(from: index, to: index - 1)
            refresh()
        }
        .accessibilityAction(named: "Déplacer après") {
            guard index < model.pages.count - 1 else { return }
            model.movePage(from: index, to: index + 1)
            refresh()
        }
        .accessibilityAction(named: "Supprimer") {
            if model.pages.count > 1 { pageToDelete = index }
        }
    }

    private func go(to index: Int) {
        model.scrollToPage(index)
        dismiss()
    }

    private func refresh() {
        version += 1
    }
}

/// Page glissée dans la vue d'ensemble : un type privé, visible seulement par
/// l'app (on ne peut pas déposer « 3 » dans une autre app).
private enum PageDrag {
    /// Type dynamique (aucune déclaration dans l'Info.plist n'est nécessaire).
    static let type = UTType(tag: "supernote-page", tagClass: .filenameExtension, conformingTo: .data)
        ?? UTType(exportedAs: "com.aleksiiiiiii.supernote.page", conformingTo: .data)

    static func provider(noteID: UUID, page: Int) -> NSItemProvider {
        let provider = NSItemProvider()
        let payload = Data("\(noteID.uuidString)#\(page)".utf8)
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { completion in
            completion(payload, nil)
            return nil
        }
        return provider
    }
}

private struct PageThumbnailView: View {
    let model: NoteEditorModel
    let renderer: NoteRenderer?
    let index: Int
    let version: Int
    @State private var image: UIImage?

    var body: some View {
        let frame = model.layout.frames.indices.contains(index) ? model.layout.frames[index] : CGRect(x: 0, y: 0, width: 210, height: 297)
        ZStack {
            // Le papier reste blanc, même en mode sombre.
            Color.white
            if let image {
                Image(uiImage: image).resizable().interpolation(.high)
            }
        }
        .aspectRatio(frame.width / max(frame.height, 1), contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
        .task(id: "\(version)-\(index)-\(renderer == nil)") {
            guard let renderer else { return }
            image = model.pageThumbnail(index, width: 400, using: renderer)
        }
    }
}

// MARK: - État d'enregistrement

/// Problème d'enregistrement ou de synchronisation de la note, dans son
/// en-tête. N'affiche rien tant que tout va bien (l'enregistrement sur
/// l'iPad est automatique) ; en cas d'échec, un toucher explique et propose
/// de réessayer.
struct SaveStatusIndicator: View {
    let model: NoteEditorModel
    @Environment(SyncEngine.self) private var sync
    @State private var isShowingDetails = false

    /// Ce qui mérite d'être signalé (l'en-tête peut s'en servir pour masquer
    /// un séparateur quand il n'y a rien).
    enum Issue: Equatable {
        case saveFailed
        case offline
        case syncFailed(String)
    }

    static func issue(model: NoteEditorModel, sync: SyncEngine) -> Issue? {
        if model.saveState == .failed { return .saveFailed }
        guard sync.isConfigured, sync.isAutoSyncEnabled, case .failed(let message) = sync.status else { return nil }
        return message == "Pas de connexion Internet." ? .offline : .syncFailed(message)
    }

    private var issue: Issue? { Self.issue(model: model, sync: sync) }

    var body: some View {
        if let issue {
            Button { isShowingDetails = true } label: {
                Label(shortText(issue), systemImage: symbol(issue))
                    .labelStyle(.titleAndIcon)
                    .lineLimit(1)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(issue == .saveFailed ? Color.red : Color.orange)
            .popover(isPresented: $isShowingDetails) {
                details(issue)
                    .presentationCompactAdaptation(.popover)
            }
            .accessibilityLabel(title(issue))
            .accessibilityHint("Affiche les détails et permet de réessayer")
            .transition(.opacity)
        }
    }

    private func shortText(_ issue: Issue) -> String {
        switch issue {
        case .saveFailed: "Non enregistré"
        case .offline: "Hors ligne"
        case .syncFailed: "Synchro en échec"
        }
    }

    private func symbol(_ issue: Issue) -> String {
        switch issue {
        case .saveFailed: "exclamationmark.triangle.fill"
        case .offline: "wifi.slash"
        case .syncFailed: "exclamationmark.triangle"
        }
    }

    private func title(_ issue: Issue) -> String {
        switch issue {
        case .saveFailed: "La note n'a pas pu être enregistrée"
        case .offline: "Nextcloud injoignable"
        case .syncFailed: "Synchronisation Nextcloud impossible"
        }
    }

    private func details(_ issue: Issue) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title(issue), systemImage: symbol(issue))
                .font(.headline)
                .foregroundStyle(issue == .saveFailed ? Color.red : Color.orange)
            switch issue {
            case .saveFailed:
                Text("Vos dernières modifications ne sont pas encore écrites sur l'iPad. Gardez la note ouverte et réessayez ; si le problème persiste, vérifiez l'espace de stockage disponible.")
            case .offline, .syncFailed:
                if case .syncFailed(let message) = issue {
                    Text(message).foregroundStyle(.secondary)
                } else {
                    Text("Pas de connexion Internet.").foregroundStyle(.secondary)
                }
                Text("La note est bien enregistrée sur l'iPad. Une note en cours de modification est envoyée sur Nextcloud quand vous la fermez : elle le sera dès que la synchronisation refonctionnera.")
                if let date = sync.lastSyncDate {
                    Text("Dernière synchronisation réussie : \(date.formatted(.relative(presentation: .named))).")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                if issue != .saveFailed && sync.status == .syncing {
                    ProgressView()
                        .accessibilityLabel("Synchronisation en cours")
                }
                Button("Réessayer") { retry(issue) }
                    .buttonStyle(.borderedProminent)
                    .disabled(issue != .saveFailed && sync.status == .syncing)
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .frame(idealWidth: 340, maxWidth: 380)
    }

    private func retry(_ issue: Issue) {
        if issue == .saveFailed {
            model.saveNow()
        } else {
            Task { await sync.syncNow() }
        }
    }
}
