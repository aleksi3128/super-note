import Foundation

/// Noms des attributs étendus (xattr) utilisés pour stocker les métadonnées
/// directement sur les fichiers.
/// Ils suivent automatiquement le fichier lors d'un déplacement ou d'un renommage.
nonisolated enum FileAttributes {
    static let favorite = "com.supernote.favorite"
    static let trash = "com.supernote.trash"
    /// Couleur d'un dossier (nom d'une `FolderColor`).
    static let folderColor = "com.supernote.color"

    /// Endroit où l'on en était dans une note (zoom et position), propre à cet appareil.
    static let viewport = "com.supernote.viewport"

    /// Attributs à conserver lors d'une réécriture atomique d'une note.
    static let preservedOnWrite = [favorite, viewport]
}

nonisolated extension URL {
    func extendedAttribute(_ name: String) -> Data? {
        withUnsafeFileSystemRepresentation { path -> Data? in
            guard let path else { return nil }
            let length = getxattr(path, name, nil, 0, 0, 0)
            guard length > 0 else { return nil }
            var data = Data(count: length)
            let result = data.withUnsafeMutableBytes { buffer in
                getxattr(path, name, buffer.baseAddress, length, 0, 0)
            }
            return result == length ? data : nil
        }
    }

    func setExtendedAttribute(_ name: String, data: Data?) {
        withUnsafeFileSystemRepresentation { path in
            guard let path else { return }
            if let data {
                _ = data.withUnsafeBytes { buffer in
                    setxattr(path, name, buffer.baseAddress, data.count, 0, 0)
                }
            } else {
                _ = removexattr(path, name, 0)
            }
        }
    }

    /// Lit un ensemble d'attributs pour pouvoir les réappliquer après une écriture.
    func extendedAttributes(_ names: [String]) -> [String: Data] {
        var result: [String: Data] = [:]
        for name in names {
            if let data = extendedAttribute(name) { result[name] = data }
        }
        return result
    }

    func restoreExtendedAttributes(_ attributes: [String: Data]) {
        for (name, data) in attributes {
            setExtendedAttribute(name, data: data)
        }
    }
}
