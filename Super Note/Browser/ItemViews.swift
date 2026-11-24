import SwiftUI

extension Color {
    /// Le bleu des dossiers de l'app Fichiers.
    static let folderBlue = FlatUI.peterRiver.color
}

enum ListColumns {
    static let date: CGFloat = 170
    static let kind: CGFloat = 90
    static let content: CGFloat = 100
}

/// Nombre de pages d'une note, lu en arrière-plan (nil pour un dossier).
private struct PageCountLoader: ViewModifier {
    let item: FileItem
    @Binding var pageCount: Int?

    func body(content: Content) -> some View {
        content.task(id: "\(item.url.path(percentEncoded: false))|\(item.modificationDate.timeIntervalSince1970)") {
            guard !item.isFolder else { return }
            pageCount = await SearchIndex.shared.pageCount(of: item.url, modified: item.modificationDate)
        }
    }
}

struct ItemIcon: View {
    let item: FileItem
    var size: CGFloat

    var body: some View {
        if item.isFolder {
            Image(systemName: "folder.fill")
                .resizable()
                .scaledToFit()
                .foregroundStyle(item.folderColor.color.gradient)
                .frame(width: size, height: size * 0.82)
        } else {
            NoteThumbnail(url: item.url, modified: item.modificationDate, width: size * 0.74)
        }
    }
}

struct NoteThumbnail: View {
    let url: URL
    let modified: Date
    let width: CGFloat

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    private var height: CGFloat { width * Thumbnailer.aspectRatio }

    var body: some View {
        ZStack {
            Color.white
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: max(2, width * 0.05), style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: max(2, width * 0.05), style: .continuous)
                .strokeBorder(Color(uiColor: .separator), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
        .task(id: "\(url.path(percentEncoded: false))|\(modified.timeIntervalSince1970)") {
            image = await Thumbnailer.thumbnail(for: url, modified: modified, width: width, displayScale: displayScale)
        }
    }
}

struct SelectionMark: View {
    let isSelected: Bool

    var body: some View {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .symbolRenderingMode(.palette)
            .foregroundStyle(isSelected ? Color.white : Color.secondary, isSelected ? Color.accentColor : Color.clear)
            .background(Circle().fill(Color(.systemBackground)).padding(2))
    }
}

/// Taille des icônes dans la présentation « Icônes ».
enum BrowserIconSize: String, CaseIterable, Identifiable {
    case small, medium, large

    var id: String { rawValue }

    var title: String {
        switch self {
        case .small: "Petites"
        case .medium: "Moyennes"
        case .large: "Grandes"
        }
    }

    var icon: CGFloat {
        switch self {
        case .small: 76
        case .medium: 104
        case .large: 168
        }
    }

    /// Largeur minimale d'une cellule de la grille.
    var cellWidth: CGFloat { icon + 28 }
}

/// Cellule de la présentation « Icônes » : le nom, puis la date et le contenu
/// sur une seule ligne.
struct ItemGridCell: View {
    let item: FileItem
    let isSelecting: Bool
    let isSelected: Bool
    var iconSize: CGFloat = BrowserIconSize.medium.icon

    @State private var pageCount: Int?

    private var detail: String {
        [item.shortDateText, item.contentDescription(pageCount: pageCount)]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    var body: some View {
        VStack(spacing: 4) {
            ItemIcon(item: item, size: iconSize)
                .frame(height: iconSize * (item.isFolder ? 1.0 : 1.08) + 4, alignment: .bottom)
                .overlay(alignment: .bottomTrailing) {
                    if isSelecting {
                        SelectionMark(isSelected: isSelected).offset(x: 6, y: 6)
                    }
                }
                .padding(.bottom, 6)

            Text(item.name)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let snippet = item.snippet {
                Text("« \(snippet) »")
                    .font(.caption2)
                    .italic()
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.15) : .clear)
        )
        .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 14, style: .continuous))
        .hoverEffect(.highlight)
        .modifier(PageCountLoader(item: item, pageCount: $pageCount))
        .modifier(ItemAccessibility(item: item, pageCount: pageCount, isSelected: isSelected))
    }
}

/// Ligne de la présentation « Liste » ; affiche des colonnes en largeur régulière.
struct ItemListRow: View {
    let item: FileItem
    let isSelecting: Bool
    let isSelected: Bool
    let showsColumns: Bool

    @State private var pageCount: Int?

    var body: some View {
        HStack(spacing: 12) {
            if isSelecting {
                SelectionMark(isSelected: isSelected)
            }
            ItemIcon(item: item, size: 34)
                .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(1)
                if let snippet = item.snippet {
                    Text("« \(snippet) »")
                        .font(.caption)
                        .italic()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if !showsColumns {
                    Text([item.shortDateText, item.contentDescription(pageCount: pageCount)].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if showsColumns {
                Group {
                    Text(item.subtitle).frame(width: ListColumns.date, alignment: .leading)
                    Text(item.kindDescription).frame(width: ListColumns.kind, alignment: .leading)
                    Text(item.contentDescription(pageCount: pageCount) ?? "").frame(width: ListColumns.content, alignment: .leading)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            } else if item.isFolder && !isSelecting {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
        .modifier(PageCountLoader(item: item, pageCount: $pageCount))
        .modifier(ItemAccessibility(item: item, pageCount: pageCount, isSelected: isSelected))
    }
}

/// Une cellule = un seul élément VoiceOver, avec un libellé utile.
private struct ItemAccessibility: ViewModifier {
    let item: FileItem
    let pageCount: Int?
    let isSelected: Bool

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.accessibilityDescription(pageCount: pageCount))
            .accessibilityValue(item.snippet.map { "Extrait : \($0)" } ?? "")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Couleurs des dossiers

extension FolderColor {
    /// Pastille ronde aux couleurs du dossier. Une `Image(uiImage:)` en rendu
    /// original : dans un menu iOS, une image SF teintée s'affiche en gris.
    var swatchImage: UIImage {
        if let cached = Self.swatchCache[self] { return cached }
        let size = CGSize(width: 22, height: 22)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2)
            swatch.uiColor.setFill()
            context.cgContext.fillEllipse(in: rect)
            UIColor.black.withAlphaComponent(0.12).setStroke()
            context.cgContext.setLineWidth(0.5)
            context.cgContext.strokeEllipse(in: rect.insetBy(dx: 0.25, dy: 0.25))
        }.withRenderingMode(.alwaysOriginal)
        Self.swatchCache[self] = image
        return image
    }

    private static var swatchCache: [FolderColor: UIImage] = [:]
}

/// Sous-menu « Couleur » : une pastille par couleur, coche sur la couleur actuelle.
struct FolderColorPicker: View {
    let current: FolderColor
    let onSelect: (FolderColor) -> Void

    var body: some View {
        Picker(selection: Binding(get: { current }, set: onSelect)) {
            ForEach(FolderColor.allCases) { color in
                Label {
                    Text(color.title)
                } icon: {
                    Image(uiImage: color.swatchImage)
                }
                .tag(color)
            }
        } label: {
            Label("Couleur", systemImage: "paintpalette")
        }
        .pickerStyle(.menu)
    }
}

/// Permet de déposer des éléments glissés sur un dossier pour les y déplacer.
struct FolderDropTarget: ViewModifier {
    let folder: URL
    var isEnabled = true
    var cornerRadius: CGFloat = 14

    @Environment(LibraryStore.self) private var store
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        if isEnabled {
            content
                .dropDestination(for: URL.self) { urls, _ in
                    store.move(urls, to: folder)
                    return true
                } isTargeted: { isTargeted = $0 }
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color.accentColor.opacity(isTargeted ? 0.2 : 0))
                )
        } else {
            content
        }
    }
}

struct DraggableItem: ViewModifier {
    let item: FileItem
    var isEnabled = true

    func body(content: Content) -> some View {
        if isEnabled {
            content.draggable(item.url) {
                ItemIcon(item: item, size: 64)
            }
        } else {
            content
        }
    }
}
