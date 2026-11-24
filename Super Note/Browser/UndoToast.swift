import SwiftUI

/// Message « Déplacé dans Récemment supprimés » avec un bouton « Annuler »,
/// en bas de l'écran. Sa durée de vie est gérée par `TrashUndoTimer`.
struct TrashUndoToast: ViewModifier {
    @Environment(LibraryStore.self) private var store

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let undo = store.trashUndo {
                HStack(spacing: 14) {
                    Image(systemName: "trash")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(undo.message)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(2)
                    Button("Annuler") {
                        withAnimation(.snappy) { store.undoTrash() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
                    .hoverEffect(.highlight)
                }
                .padding(.leading, 18)
                .padding(.trailing, 20)
                .padding(.vertical, 12)
                .glassEffect(.regular.interactive(), in: .capsule)
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityElement(children: .combine)
                .accessibilityAction(named: "Annuler") { store.undoTrash() }
                .id(undo.id)
            }
        }
        .animation(.snappy, value: store.trashUndo)
    }
}

/// Fait disparaître le message après quelques secondes (plus longtemps avec
/// VoiceOver) et l'annonce à VoiceOver.
struct TrashUndoTimer: ViewModifier {
    @Environment(LibraryStore.self) private var store

    func body(content: Content) -> some View {
        content.task(id: store.trashUndo?.id) {
            guard let undo = store.trashUndo else { return }
            AccessibilityNotification.Announcement("\(undo.message). Action Annuler disponible.").post()
            let voiceOver = UIAccessibility.isVoiceOverRunning
            try? await Task.sleep(for: .seconds(voiceOver ? 10 : 5))
            guard !Task.isCancelled, store.trashUndo?.id == undo.id else { return }
            store.trashUndo = nil
        }
    }
}
