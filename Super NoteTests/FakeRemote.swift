import Foundation
@testable import Super_Note

/// Faux serveur Nextcloud en mémoire. Comme Nextcloud, l'ETag du dossier
/// racine change dès que quelque chose change à l'intérieur.
final class FakeRemote: RemoteFileStore {
    struct Item {
        var isFolder: Bool
        var data = Data()
        var etag = UUID().uuidString
        var modified = Date()
    }

    var items: [String: Item] = [:]
    var baseExists = false
    private(set) var rootTag = UUID().uuidString
    private(set) var listCount = 0
    private(set) var uploadCount = 0

    private func touch() { rootTag = UUID().uuidString }

    // MARK: - Manipulations « depuis un autre appareil »

    func putFolder(_ path: String) {
        items[path] = Item(isFolder: true)
        touch()
    }

    func putFile(_ path: String, _ data: Data) {
        items[path] = Item(isFolder: false, data: data)
        touch()
    }

    func remove(_ path: String) {
        items = items.filter { $0.key != path && !$0.key.hasPrefix(path + "/") }
        touch()
    }

    var favorites: [String]? {
        items[SyncEngine.favoritesPath].flatMap { try? JSONDecoder().decode(FavoritesFile.self, from: $0.data).paths }
    }

    // MARK: - RemoteFileStore

    func rootETag() async throws -> String? { baseExists ? rootTag : nil }

    func ensureBaseFolder() async throws { baseExists = true }

    func listAll() async throws -> [RemoteEntry] {
        listCount += 1
        return items.compactMap { path, item in
            let name = path.split(separator: "/").last.map(String.init) ?? path
            guard RemoteEntry.isListed(name: name, isFolder: item.isFolder) else { return nil }
            return RemoteEntry(path: path, isFolder: item.isFolder, etag: item.etag, modified: item.modified, size: Int64(item.data.count))
        }
    }

    func makeFolder(_ path: String) async throws {
        if items[path] == nil { putFolder(path) }
    }

    func upload(_ data: Data, to path: String, modified: Date) async throws -> String? {
        uploadCount += 1
        let item = Item(isFolder: false, data: data, modified: modified)
        items[path] = item
        touch()
        return item.etag
    }

    func download(_ path: String) async throws -> Data {
        guard let item = items[path] else { throw URLError(.fileDoesNotExist) }
        return item.data
    }

    func downloadIfExists(_ path: String) async throws -> Data? {
        items[path]?.data
    }

    func delete(_ path: String, isFolder: Bool) async throws {
        remove(path)
    }
}
