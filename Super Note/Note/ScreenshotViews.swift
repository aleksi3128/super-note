import Photos
import SwiftUI

/// Calque affiché quand l'outil capture est actif : on fait glisser pour
/// sélectionner une zone rectangulaire de la note.
struct ScreenshotOverlay: View {
    var onCapture: (CGRect) -> Void
    var onCaptureVisible: () -> Void
    var onCancel: () -> Void

    @State private var start: CGPoint?
    @State private var current: CGPoint?

    private var selection: CGRect? {
        guard let start, let current else { return nil }
        return CGRect(
            x: min(start.x, current.x), y: min(start.y, current.y),
            width: abs(current.x - start.x), height: abs(current.y - start.y)
        )
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: geometry.size))
                    if let selection { path.addRect(selection) }
                }
                .fill(Color.black.opacity(0.3), style: FillStyle(eoFill: true))

                if let selection {
                    Rectangle()
                        .strokeBorder(.white, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                        .frame(width: selection.width, height: selection.height)
                        .position(x: selection.midX, y: selection.midY)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        if start == nil { start = value.startLocation }
                        current = value.location
                    }
                    .onEnded { _ in
                        if let selection, selection.width > 12, selection.height > 12 {
                            onCapture(selection)
                        }
                        start = nil
                        current = nil
                    }
            )
        }
        .overlay(alignment: .bottom) {
            HStack(spacing: 14) {
                Label("Faites glisser pour capturer une zone", systemImage: "camera.viewfinder")
                    .font(.subheadline.weight(.medium))
                Button("Toute la vue", action: onCaptureVisible)
                    .buttonStyle(.borderedProminent)
                // Bouton simple : la capsule de verre sert déjà de fond.
                Button("Annuler", role: .cancel, action: onCancel)
                    .buttonStyle(.plain)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .hoverEffect(.highlight)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
            .padding(.bottom, 28)
        }
    }
}

/// Feuille affichée après une capture : insérer dans une note, copier,
/// enregistrer dans Photos, partager.
struct ScreenshotResultView: View {
    struct Target: Identifiable {
        let id = UUID()
        let title: String
        let insert: (UIImage) -> Void
    }

    let capture: CapturedImage
    var targets: [Target] = []
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var feedback: Feedback?
    @State private var isSavingToPhotos = false
    @State private var isPhotosAccessDenied = false

    private struct Feedback: Equatable {
        let id = UUID()
        let text: String
        var isError = false
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Image(uiImage: capture.image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.quaternary))
                    .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Aperçu de la capture")
                    .padding(.horizontal)

                if !targets.isEmpty {
                    HStack(spacing: 12) {
                        ForEach(targets) { target in
                            Button {
                                target.insert(capture.image)
                                dismiss()
                            } label: {
                                Label(target.title, systemImage: "photo.badge.plus")
                                    .lineLimit(1)
                                    .frame(maxWidth: 260)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                        }
                    }
                    .padding(.horizontal)
                }

                HStack(spacing: 12) {
                    actionButton("Copier", systemImage: "doc.on.doc") {
                        UIPasteboard.general.image = capture.image
                        show("Image copiée")
                    }
                    actionButton("Photos", systemImage: "photo.badge.arrow.down") {
                        saveToPhotos()
                    }
                    .disabled(isSavingToPhotos)
                    .accessibilityLabel("Enregistrer dans Photos")
                    ShareLink(
                        item: Image(uiImage: capture.image),
                        preview: SharePreview(capture.title, image: Image(uiImage: capture.image))
                    ) {
                        actionLabel("Partager", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.bottom)
            }
            .padding(.top)
            .navigationTitle("Capture")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }
                }
            }
            .overlay(alignment: .top) {
                if let feedback {
                    Label(feedback.text, systemImage: feedback.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(feedback.isError ? Color.red : Color.primary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glassEffect(.regular, in: .capsule)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
        }
        .presentationDetents([.medium, .large])
        .alert("Super Note n'a pas accès à Photos", isPresented: $isPhotosAccessDenied) {
            Button("Ouvrir Réglages") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Pour enregistrer vos captures, autorisez l'ajout de photos dans Réglages > Apps > Super Note > Photos.")
        }
    }

    /// Ajout seul (sans accès au reste de la photothèque) ; le succès n'est
    /// annoncé que si Photos a bien enregistré l'image.
    private func saveToPhotos() {
        guard let data = capture.image.pngData() else {
            show("L'image n'a pas pu être préparée", isError: true)
            return
        }
        isSavingToPhotos = true
        Task {
            defer { isSavingToPhotos = false }
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                isPhotosAccessDenied = true
                return
            }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
                }
                show("Enregistrée dans Photos")
            } catch {
                show("Échec de l'enregistrement dans Photos", isError: true)
            }
        }
    }

    private func actionButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            actionLabel(title, systemImage: systemImage)
        }
        .buttonStyle(.bordered)
    }

    private func actionLabel(_ title: String, systemImage: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: systemImage).font(.title3)
            Text(title).font(.caption.weight(.medium))
        }
        .frame(minWidth: 84, minHeight: 52)
    }

    private func show(_ message: String, isError: Bool = false) {
        let item = Feedback(text: message, isError: isError)
        withAnimation(.spring) { feedback = item }
        Task {
            try? await Task.sleep(for: .seconds(isError ? 2.6 : 1.6))
            withAnimation { if feedback == item { feedback = nil } }
        }
    }
}
