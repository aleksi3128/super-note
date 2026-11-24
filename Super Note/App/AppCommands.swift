import SwiftUI
import UIKit

// Raccourcis clavier (Magic Keyboard) et barre de menus iPadOS.
//
// Chaque écran publie ses actions avec `.focusedSceneValue(...)` ; les
// commandes ci-dessous les déclenchent. Une action à nil grise la commande.

/// Actions de la bibliothèque, publiées par l'écran de dossiers affiché.
struct LibraryCommandActions {
    var newNote: (() -> Void)?
    var newFolder: (() -> Void)?
    var importFile: (() -> Void)?
    var scanDocument: (() -> Void)?
    var search: (() -> Void)?
    var selectAll: (() -> Void)?
    var deleteSelection: (() -> Void)?
}

/// Actions de l'éditeur, publiées par l'éditeur plein écran (volet actif).
struct EditorCommandActions {
    var newNote: (() -> Void)?
    var undo: (() -> Void)?
    var redo: (() -> Void)?
    var canUndo = false
    var canRedo = false
    var zoomIn: (() -> Void)?
    var zoomOut: (() -> Void)?
    var actualSize: (() -> Void)?
    var fitToWidth: (() -> Void)?
    var deleteSelection: (() -> Void)?
    var copySelection: (() -> Void)?
    var cutSelection: (() -> Void)?
    var paste: (() -> Void)?
    var selectTool: ((EditorShortcutTool) -> Void)?
    var addPage: (() -> Void)?
    var showPages: (() -> Void)?
    var find: (() -> Void)?
    var toggleFocus: (() -> Void)?
    var close: (() -> Void)?
}

/// Outils accessibles au clavier (⌘1…⌘5 dans le menu Outils).
enum EditorShortcutTool: CaseIterable {
    case pen, highlighter, eraser, lasso, laser
}

extension FocusedValues {
    @Entry var libraryActions: LibraryCommandActions?
    @Entry var editorActions: EditorCommandActions?
}

struct AppCommands: Commands {
    @FocusedValue(\.libraryActions) private var library
    @FocusedValue(\.editorActions) private var editor

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Nouvelle note") { (editor?.newNote ?? library?.newNote)?() }
                .keyboardShortcut("n")
                .disabled((editor?.newNote ?? library?.newNote) == nil)
            Button("Nouveau dossier") { library?.newFolder?() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(library?.newFolder == nil)
            Divider()
            Button("Importer…") { library?.importFile?() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(library?.importFile == nil)
            Button("Scanner un document…") { library?.scanDocument?() }
                .disabled(library?.scanDocument == nil)
            Divider()
            Button("Fermer la note") { editor?.close?() }
                .keyboardShortcut("w")
                .disabled(editor?.close == nil)
        }

        // Sans action de l'éditeur (bibliothèque, saisie d'un titre…), les
        // commandes standard repartent dans la chaîne des répondeurs : les
        // champs texte gardent ⌘Z, ⌘X, ⌘C, ⌘V et ⌘A. Un champ texte actif
        // (recherche, alerte…) les garde aussi, même si l'écran publie ses actions.
        CommandGroup(replacing: .undoRedo) {
            Button("Annuler") { Responder.perform(editor?.undo, standard: "undo:") }
                .keyboardShortcut("z")
                .disabled(editor?.undo != nil && editor?.canUndo != true && !Responder.isEditingText)
            Button("Rétablir") { Responder.perform(editor?.redo, standard: "redo:") }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(editor?.redo != nil && editor?.canRedo != true && !Responder.isEditingText)
        }

        CommandGroup(replacing: .pasteboard) {
            Button("Couper") { Responder.perform(editor?.cutSelection, standard: "cut:") }
                .keyboardShortcut("x")
            Button("Copier") { Responder.perform(editor?.copySelection, standard: "copy:") }
                .keyboardShortcut("c")
            Button("Coller") { Responder.perform(editor?.paste, standard: "paste:") }
                .keyboardShortcut("v")
            // Suppr sans modificateur : actif seulement quand il y a une
            // sélection à supprimer, pour ne jamais voler la touche à la saisie.
            Button("Supprimer") {
                if let field = Responder.textField {
                    (field as? UIKeyInput)?.deleteBackward()
                } else {
                    (editor?.deleteSelection ?? library?.deleteSelection)?()
                }
            }
            .keyboardShortcut(.delete, modifiers: [])
            .disabled((editor?.deleteSelection ?? library?.deleteSelection) == nil)
            Button("Tout sélectionner") { Responder.perform(library?.selectAll, standard: "selectAll:") }
                .keyboardShortcut("a")
        }

        // Remplace le groupe Rechercher du système (qui réservait déjà ⌘F).
        CommandGroup(replacing: .textEditing) {
            Button("Rechercher") { (editor?.find ?? library?.search)?() }
                .keyboardShortcut("f")
                .disabled((editor?.find ?? library?.search) == nil)
        }

        CommandGroup(before: .toolbar) {
            Button("Zoom avant") { editor?.zoomIn?() }
                .keyboardShortcut("+")
                .disabled(editor?.zoomIn == nil)
            Button("Zoom arrière") { editor?.zoomOut?() }
                .keyboardShortcut("-")
                .disabled(editor?.zoomOut == nil)
            Button("Taille réelle") { editor?.actualSize?() }
                .keyboardShortcut("0")
                .disabled(editor?.actualSize == nil)
            Button("Ajuster à la largeur") { editor?.fitToWidth?() }
                .keyboardShortcut("9")
                .disabled(editor?.fitToWidth == nil)
            Divider()
            Button("Mode focus") { editor?.toggleFocus?() }
                .keyboardShortcut("f", modifiers: [.command, .control])
                .disabled(editor?.toggleFocus == nil)
            Button("Vue d'ensemble des pages") { editor?.showPages?() }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(editor?.showPages == nil)
        }

        CommandMenu("Outils") {
            Button("Stylo") { editor?.selectTool?(.pen) }
                .keyboardShortcut("1")
            Button("Surligneur") { editor?.selectTool?(.highlighter) }
                .keyboardShortcut("2")
            Button("Gomme") { editor?.selectTool?(.eraser) }
                .keyboardShortcut("3")
            Button("Lasso") { editor?.selectTool?(.lasso) }
                .keyboardShortcut("4")
            Button("Pointeur laser") { editor?.selectTool?(.laser) }
                .keyboardShortcut("5")
            Divider()
            Button("Ajouter une page") { editor?.addPage?() }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(editor?.addPage == nil)
        }
    }
}

/// Envoie une action standard (copy:, undo:…) au premier répondeur.
private enum Responder {
    static func send(_ action: String) {
        UIApplication.shared.sendAction(Selector(action), to: nil, from: nil, for: nil)
    }

    /// Action de l'app, sauf si un champ texte a le focus (ou s'il n'y en a
    /// pas) : l'action standard part alors vers le premier répondeur.
    static func perform(_ action: (() -> Void)?, standard: String) {
        if let action, !isEditingText {
            action()
        } else {
            send(standard)
        }
    }

    /// Champ texte qui a le focus clavier (UITextField, UITextView, recherche…).
    static var textField: UIResponder? {
        let responder = UIResponder.currentFirstResponder
        return responder is UITextInput ? responder : nil
    }

    static var isEditingText: Bool { textField != nil }
}

extension UIResponder {
    private static weak var foundFirstResponder: UIResponder?

    /// Premier répondeur de l'app : une action envoyée sans cible arrive à
    /// lui en premier, et il se signale.
    static var currentFirstResponder: UIResponder? {
        foundFirstResponder = nil
        UIApplication.shared.sendAction(#selector(UIResponder.findFirstResponder(_:)), to: nil, from: nil, for: nil)
        defer { foundFirstResponder = nil }
        return foundFirstResponder
    }

    @objc private func findFirstResponder(_ sender: Any?) {
        UIResponder.foundFirstResponder = self
    }
}
