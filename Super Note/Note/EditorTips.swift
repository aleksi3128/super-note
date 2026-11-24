import SwiftUI
import TipKit

// Astuces TipKit de l'éditeur : elles font découvrir les gestes cachés, au
// bon moment, une seule à la fois (voir `EditorTips.group`).

enum EditorTips {
    /// Un trait vient d'être tracé (compté jusqu'à un plafond par session).
    static let strokeDrawn = Tips.Event(id: "editor.strokeDrawn")
    /// Une note a été ouverte, ou l'on écrit depuis plusieurs minutes.
    static let writingSession = Tips.Event(id: "editor.writingSession")

    /// Les astuces par ordre de priorité ; le groupe n'en montre qu'une à la fois.
    @MainActor static func makeGroup() -> TipGroup {
        TipGroup(.firstAvailable) {
            UndoGestureTip()
            ShapeHoldTip()
            ZoomTapTip()
            FocusModeTip()
            ToolbarGripTip()
        }
    }
}

/// Tap à deux doigts : annuler.
struct UndoGestureTip: Tip {
    var title: Text { Text("Annuler d'un geste") }
    var message: Text? { Text("Touchez l'écran avec deux doigts pour annuler le dernier trait.") }
    var image: Image? { Image(systemName: "arrow.uturn.backward") }
    var rules: [Rule] {
        #Rule(EditorTips.strokeDrawn) { $0.donations.count >= 8 }
    }
    var options: [any TipOption] { [Tips.MaxDisplayCount(3)] }
}

/// Crayon tenu immobile : la forme se redresse.
struct ShapeHoldTip: Tip {
    var title: Text { Text("Formes parfaites") }
    var message: Text? { Text("Tracez un cercle, un trait ou une flèche, puis gardez le crayon immobile un instant : la forme se redresse.") }
    var image: Image? { Image(systemName: "scribble.variable") }
    var rules: [Rule] {
        #Rule(EditorTips.strokeDrawn) { $0.donations.count >= 20 }
    }
    var options: [any TipOption] { [Tips.MaxDisplayCount(3)] }
}

/// Double tap d'un doigt : 100 % ↔ zoom précédent.
struct ZoomTapTip: Tip {
    var title: Text { Text("Zoom rapide") }
    var message: Text? { Text("Touchez deux fois la page avec un doigt pour passer à 100 %, puis revenir.") }
    var image: Image? { Image(systemName: "plus.magnifyingglass") }
    var rules: [Rule] {
        #Rule(EditorTips.strokeDrawn) { $0.donations.count >= 30 }
    }
    var options: [any TipOption] { [Tips.MaxDisplayCount(3)] }
}

/// Trois doigts : mode focus.
struct FocusModeTip: Tip {
    var title: Text { Text("Mode focus") }
    var message: Text? { Text("Touchez l'écran avec trois doigts pour ne garder que la feuille. Recommencez pour en sortir.") }
    var image: Image? { Image(systemName: "arrow.up.left.and.arrow.down.right") }
    var rules: [Rule] {
        #Rule(EditorTips.writingSession) { $0.donations.count >= 3 }
    }
    var options: [any TipOption] { [Tips.MaxDisplayCount(3)] }
}

/// Poignée de la barre d'outils : déplacer, remettre en place ; replier.
struct ToolbarGripTip: Tip {
    var title: Text { Text("Barre d'outils") }
    var message: Text? { Text("Faites-la glisser par sa poignée où vous voulez ; touchez deux fois la poignée pour la remettre en bas. Pour la replier, lancez-la vers le bas ou passez par le menu « ⋯ ».") }
    var image: Image? { Image(systemName: "line.3.horizontal") }
    var rules: [Rule] {
        #Rule(EditorTips.strokeDrawn) { $0.donations.count >= 40 }
    }
    var options: [any TipOption] { [Tips.MaxDisplayCount(3)] }
}

/// L'astuce du moment, en bas du volet, discrète et compacte.
struct EditorTipBanner: View {
    let group: TipGroup

    var body: some View {
        if let tip = group.currentTip {
            TipView(tip)
                .tipBackground(.regularMaterial)
                .frame(maxWidth: 380)
                .padding(16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
