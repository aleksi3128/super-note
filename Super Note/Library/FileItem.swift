import SwiftUI

/// Un élément de la bibliothèque : un dossier ou une note.
struct FileItem: Identifiable, Hashable {
    let url: URL
    let isFolder: Bool
    let name: String
    let modificationDate: Date
    let creationDate: Date
    let size: Int64
    let childCount: Int
    var isFavorite: Bool
    var trashInfo: TrashInfo?
    var folderColor: FolderColor = .blue
    /// Extrait du texte (écriture reconnue ou PDF) qui correspond à la recherche.
    var snippet: String?

    var id: URL { url }

    var kindDescription: String { isFolder ? "Dossier" : "Note" }

    /// Contenu : « 3 éléments » pour un dossier, « 12 pages » pour une note
    /// (le nombre de pages est lu à part, voir `SearchIndex.pageCount`).
    func contentDescription(pageCount: Int?) -> String? {
        if isFolder {
            switch childCount {
            case 0: return "Vide"
            case 1: return "1 élément"
            default: return "\(childCount) éléments"
            }
        }
        guard let pageCount else { return nil }
        return pageCount == 1 ? "1 page" : "\(pageCount) pages"
    }

    /// Date courte : « 14:03 », « Hier », « Lundi », « 12 nov. », « 12 nov. 2025 » ;
    /// dans la corbeille, le temps restant avant l'effacement.
    var shortDateText: String {
        if let trashInfo { return trashInfo.remainingDescription }
        return modificationDate.shortDisplayString
    }

    /// Date complète pour la colonne « Date » de la liste.
    var subtitle: String {
        if let trashInfo {
            return "Supprimé " + trashInfo.date.fileDisplayString.lowercased()
        }
        return modificationDate.fileDisplayString
    }

    /// Libellé VoiceOver : « Note, Physique, modifiée hier, 12 pages ».
    func accessibilityDescription(pageCount: Int?) -> String {
        var parts = [kindDescription, name]
        if let trashInfo {
            parts.append((isFolder ? "supprimé " : "supprimée ") + trashInfo.date.spokenRelativeString)
            parts.append(trashInfo.remainingDescription.lowercased())
        } else {
            parts.append((isFolder ? "modifié " : "modifiée ") + modificationDate.spokenRelativeString)
        }
        if let content = contentDescription(pageCount: pageCount) { parts.append(content.lowercased()) }
        if isFavorite { parts.append("favori") }
        return parts.joined(separator: ", ")
    }
}

/// Couleurs proposées pour les dossiers.
enum FolderColor: String, CaseIterable, Identifiable, Sendable {
    case blue, teal, green, yellow, orange, red, purple, navy, gray

    var id: String { rawValue }

    var title: String { swatch.name }

    /// Couleurs Flat UI.
    var swatch: FlatUI.Swatch {
        switch self {
        case .blue: FlatUI.peterRiver
        case .teal: FlatUI.turquoise
        case .green: FlatUI.emerald
        case .yellow: FlatUI.sunFlower
        case .orange: FlatUI.carrot
        case .red: FlatUI.alizarin
        case .purple: FlatUI.amethyst
        case .navy: FlatUI.wetAsphalt
        case .gray: FlatUI.concrete
        }
    }

    var color: Color { swatch.color }
}

/// Informations conservées sur un élément placé dans « Récemment supprimés ».
nonisolated struct TrashInfo: Codable, Hashable, Sendable {
    /// Chemin du dossier d'origine, relatif à la racine de la bibliothèque.
    var originalParent: String
    var date: Date
    /// Nom d'origine (sans extension), si la corbeille a dû en choisir un
    /// autre (« Maths 2 ») : la restauration le reprend. Absent des infos
    /// enregistrées par les versions précédentes.
    var originalName: String? = nil

    /// « 29 jours restants », « 1 jour restant », « Moins d'un jour ».
    var remainingDescription: String {
        let days = Int(ceil((30 * 24 * 3600 - Date.now.timeIntervalSince(date)) / (24 * 3600)))
        switch days {
        case ...0: return "Moins d'un jour"
        case 1: return "1 jour restant"
        default: return "\(days) jours restants"
        }
    }
}

enum SortField: String, CaseIterable, Identifiable {
    case name, date, size, kind

    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: "Nom"
        case .date: "Date"
        case .size: "Taille"
        case .kind: "Type"
        }
    }

    /// Sens par défaut quand on choisit ce critère.
    var defaultAscending: Bool { self == .name || self == .kind }
}

extension Array where Element == FileItem {
    func sorted(by field: SortField, ascending: Bool) -> [FileItem] {
        sorted { a, b in
            let ordered: Bool
            switch field {
            case .name:
                ordered = a.name.localizedStandardCompare(b.name) == .orderedAscending
            case .date:
                ordered = a.modificationDate < b.modificationDate
            case .size:
                let sa = a.isFolder ? Int64(a.childCount) : a.size
                let sb = b.isFolder ? Int64(b.childCount) : b.size
                ordered = sa == sb ? a.name.localizedStandardCompare(b.name) == .orderedAscending : sa < sb
            case .kind:
                if a.isFolder != b.isFolder {
                    ordered = a.isFolder
                } else {
                    ordered = a.name.localizedStandardCompare(b.name) == .orderedAscending
                }
            }
            return ascending ? ordered : !ordered
        }
    }
}

extension Date {
    /// « Aujourd'hui à 14:03 », « Hier à 09:12 », « 12/11/2026 15:40 »…
    var fileDisplayString: String {
        let text = FileDateFormatter.shared.string(from: self)
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

extension Date {
    /// Date courte des cellules : « 14:03 » aujourd'hui, « Hier », le jour
    /// de la semaine dans les 7 derniers jours, sinon « 12 nov. » (avec
    /// l'année si ce n'est pas l'année en cours).
    var shortDisplayString: String {
        let calendar = Calendar.current
        let french = Locale(identifier: "fr_FR")
        if calendar.isDateInToday(self) {
            return formatted(Date.FormatStyle(time: .shortened).locale(french))
        }
        if calendar.isDateInYesterday(self) { return "Hier" }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: self), to: calendar.startOfDay(for: .now)).day,
           days > 0, days < 7 {
            let weekday = formatted(Date.FormatStyle().weekday(.wide).locale(french))
            return weekday.prefix(1).uppercased() + weekday.dropFirst()
        }
        if calendar.isDate(self, equalTo: .now, toGranularity: .year) {
            return formatted(Date.FormatStyle().day().month(.abbreviated).locale(french))
        }
        return formatted(Date.FormatStyle().day().month(.abbreviated).year().locale(french))
    }

    /// Pour VoiceOver : « aujourd'hui à 14:03 », « hier », « le 12 novembre 2026 ».
    var spokenRelativeString: String {
        let calendar = Calendar.current
        let french = Locale(identifier: "fr_FR")
        if calendar.isDateInToday(self) {
            return "aujourd'hui à " + formatted(Date.FormatStyle(time: .shortened).locale(french))
        }
        if calendar.isDateInYesterday(self) { return "hier" }
        return "le " + formatted(Date.FormatStyle(date: .long).locale(french))
    }
}

private enum FileDateFormatter {
    static let shared: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()
}
