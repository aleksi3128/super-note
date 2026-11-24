import Foundation
import Observation
import Security

/// Stockage du mot de passe d'application dans le trousseau iOS.
enum Keychain {
    private static let service = "SuperNote.Nextcloud"

    static func set(_ value: String, account: String) {
        delete(account: account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: Data(value.utf8),
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    static func get(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// État d'un élément lors de la dernière synchronisation réussie.
nonisolated struct SyncRecord: Codable, Sendable {
    var isFolder: Bool
    var localDate: Date?
    var localSize: Int64
    var etag: String?

    static let folder = SyncRecord(isFolder: true, localDate: nil, localSize: 0, etag: nil)
}

/// Ce qui est mémorisé entre deux synchronisations.
nonisolated struct SyncState: Codable, Sendable {
    var records: [String: SyncRecord] = [:]
    /// Favoris au moment de la dernière synchronisation (pour fusionner les deux côtés).
    var favorites: [String]?
    /// ETag du dossier distant après la dernière synchronisation complète :
    /// s'il n'a pas changé et que rien n'a bougé ici, il n'y a rien à faire.
    var rootETag: String?
    /// PDF et images du serveur déjà pris en compte (chemin → ETag) : ceux
    /// qu'on a importés comme ceux qu'on a exportés nous-mêmes.
    var imports: [String: String]?
    /// Pour chaque note, ETag du PDF annoté qu'on a envoyé à côté.
    var exports: [String: String]?
    /// Notes tout juste importées d'un PDF : inutile de renvoyer le PDF tant
    /// qu'elles n'ont pas été annotées.
    var unannotatedImports: [String]?
    /// Version de l'organisation sur le serveur : si elle change, on refait
    /// un passage complet.
    var formatVersion: Int?
}

/// Fichier des favoris, à la racine du dossier distant.
nonisolated struct FavoritesFile: Codable, Sendable {
    var paths: [String]
}

/// Synchronisation bidirectionnelle entre la bibliothèque locale et un
/// dossier Nextcloud (WebDAV).
///
/// À chaque passage, on compare l'état local, l'état distant et l'état
/// mémorisé lors de la synchronisation précédente :
/// - modifié d'un seul côté → copié vers l'autre ;
/// - modifié des deux côtés → la version locale est conservée sous le nom
///   « … (conflit) » et la version distante est téléchargée ;
/// - supprimé d'un côté (et inchangé de l'autre) → supprimé de l'autre côté
///   (en local, il va dans « Récemment supprimés »).
/// Les favoris sont fusionnés de la même manière, via un petit fichier caché.
/// Si l'ETag du dossier distant n'a pas bougé et que rien n'a changé ici, le
/// passage s'arrête après une seule requête.
@Observable
final class SyncEngine {
    enum Status: Equatable {
        case notConfigured
        case idle
        case syncing
        case failed(String)
    }

    private(set) var status: Status = .notConfigured
    private(set) var lastSyncDate: Date?
    private(set) var config: NextcloudConfig?

    var isAutoSyncEnabled: Bool {
        didSet { defaults.set(isAutoSyncEnabled, forKey: Keys.autoSync) }
    }

    var isConfigured: Bool { config != nil }

    @ObservationIgnored private let store: LibraryStore
    @ObservationIgnored private var state = SyncState()
    private var records: [String: SyncRecord] {
        get { state.records }
        set { state.records = newValue }
    }
    @ObservationIgnored private let stateURL: URL
    @ObservationIgnored private let defaults: UserDefaults
    /// Le dernier passage a-t-il pu s'arrêter tôt (rien à faire) ? Utile aux tests.
    @ObservationIgnored private(set) var lastPassWasSkipped = false
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var needsAnotherPass = false
    @ObservationIgnored private var scheduledTask: Task<Void, Never>?
    @ObservationIgnored private var periodicTask: Task<Void, Never>?

    // État du passage en cours.
    @ObservationIgnored private var localEntries: [String: LocalEntry] = [:]
    @ObservationIgnored private var remoteEntries: [String: RemoteEntry] = [:]
    @ObservationIgnored private var modifiedRemote = false
    /// Chemin réel sur le serveur des données de chaque note.
    @ObservationIgnored private var remoteNotePaths: [String: String] = [:]
    /// PDF et images présents sur le serveur pendant ce passage.
    @ObservationIgnored private var remoteFiles: [String: RemoteEntry] = [:]
    @ObservationIgnored private var uploadedNotes: Set<String> = []
    @ObservationIgnored private var downloadedNotes: Set<String> = []

    /// 2 : sur le serveur, chaque note est un PDF annoté (« Nom.pdf ») et ses
    /// données modifiables sont cachées à côté (« .Nom.supernote »).
    static let formatVersion = 2

    static let favoritesPath = ".supernote-favoris.json"

    private enum Keys {
        static let config = "sync.nextcloud.config"
        static let autoSync = "sync.nextcloud.auto"
        static let lastSync = "sync.nextcloud.lastDate"
        static let password = "nextcloud-app-password"
    }

    private struct LocalEntry {
        let isFolder: Bool
        let date: Date
        let size: Int64
    }

    private struct Outcome {
        var record: SyncRecord?
        var changedLocally = false
        var skipChildren = false
    }

    private static var defaultStateURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "nextcloud-sync-state.json")
    }

    init(store: LibraryStore, stateURL: URL? = nil, defaults: UserDefaults = .standard) {
        self.store = store
        self.stateURL = stateURL ?? Self.defaultStateURL
        self.defaults = defaults
        isAutoSyncEnabled = defaults.object(forKey: Keys.autoSync) as? Bool ?? true
        if let data = defaults.data(forKey: Keys.config),
           let config = try? JSONDecoder().decode(NextcloudConfig.self, from: data),
           Keychain.get(account: Keys.password) != nil {
            self.config = config
            status = .idle
        }
        lastSyncDate = defaults.object(forKey: Keys.lastSync) as? Date
        if let data = try? Data(contentsOf: self.stateURL) {
            if let saved = try? JSONDecoder().decode(SyncState.self, from: data) {
                state = saved
            } else if let legacy = try? JSONDecoder().decode([String: SyncRecord].self, from: data) {
                state.records = legacy
            }
        }
    }

    // MARK: - Compte

    func connect(server: String, username: String, password: String, remoteFolder: String) async throws {
        let newConfig = NextcloudConfig(
            serverURL: NextcloudConfig.normalizedServer(server),
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            remoteFolder: NextcloudConfig.normalizedFolder(remoteFolder)
        )
        // Mot de passe laissé vide : on réutilise celui du trousseau.
        guard let password = password.isEmpty ? Keychain.get(account: Keys.password) : password else {
            throw WebDAVError.unauthorized
        }
        let client = try WebDAVClient(config: newConfig, password: password)
        try await client.checkCredentials()
        try await client.ensureBaseFolder()

        if newConfig != config {
            state = SyncState()
            saveRecords()
        }
        Keychain.set(password, account: Keys.password)
        config = newConfig
        defaults.set(try? JSONEncoder().encode(newConfig), forKey: Keys.config)
        status = .idle
        await syncNow()
    }

    func disconnect() {
        scheduledTask?.cancel()
        Keychain.delete(account: Keys.password)
        defaults.removeObject(forKey: Keys.config)
        defaults.removeObject(forKey: Keys.lastSync)
        config = nil
        state = SyncState()
        saveRecords()
        lastSyncDate = nil
        status = .notConfigured
    }

    // MARK: - Déclenchement

    /// Synchronise peu après une modification (regroupe les changements rapprochés).
    func scheduleSync(after delay: Duration = .seconds(2)) {
        guard isConfigured, isAutoSyncEnabled, !Self.isRunningTests else { return }
        scheduledTask?.cancel()
        scheduledTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            // Tâche indépendante : reprogrammer ne doit pas couper une synchro en cours.
            Task { await self?.syncNow() }
        }
    }

    /// Récupère régulièrement les changements faits sur les autres appareils.
    /// Toutes les minutes (5 min en mode économie d'énergie) ; après un échec
    /// (hors ligne, serveur injoignable), l'attente double jusqu'à 10 min.
    func startPeriodicSync(every interval: Duration = .seconds(60)) {
        guard !Self.isRunningTests else { return }
        periodicTask?.cancel()
        periodicTask = Task { [weak self] in
            var failures = 0
            while !Task.isCancelled {
                guard let self else { return }
                if self.isAutoSyncEnabled {
                    await Task { await self.syncNow() }.value
                }
                if case .failed = self.status { failures = min(failures + 1, 4) } else { failures = 0 }
                let base = ProcessInfo.processInfo.isLowPowerModeEnabled ? Duration.seconds(300) : interval
                let delay = min(base * (1 << failures), .seconds(600))
                try? await Task.sleep(for: delay)
            }
        }
    }

    /// Pendant les tests unitaires, l'app hôte ne synchronise pas toute seule.
    static let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    func stopPeriodicSync() {
        periodicTask?.cancel()
        periodicTask = nil
    }

    func syncNow() async {
        guard let config, let password = Keychain.get(account: Keys.password) else {
            status = .notConfigured
            return
        }
        do {
            let client = try WebDAVClient(config: config, password: password)
            await sync(using: client)
        } catch {
            status = .failed(Self.describe(error))
        }
    }

    /// Synchronise avec un serveur donné (le vrai, ou un faux dans les tests).
    func sync(using client: RemoteFileStore) async {
        if isRunning {
            needsAnotherPass = true
            return
        }
        isRunning = true
        status = .syncing
        defer { isRunning = false }

        var passes = 0
        repeat {
            needsAnotherPass = false
            passes += 1
            do {
                let (changedLocally, failures) = try await runPass(client: client)
                if changedLocally { store.refresh() }
                if let failure = failures.first {
                    status = .failed(failures.count == 1
                        ? failure
                        : "\(failures.count) éléments n'ont pas pu être synchronisés. \(failure)")
                } else {
                    lastSyncDate = .now
                    defaults.set(lastSyncDate, forKey: Keys.lastSync)
                    status = .idle
                }
            } catch let error as URLError where error.code == .cancelled {
                status = .idle
                return
            } catch {
                status = .failed(Self.describe(error))
                return
            }
        } while needsAnotherPass && passes < 3
    }

    /// Message compréhensible (réseau, mot de passe refusé, espace plein…).
    private static func describe(_ error: Error) -> String {
        LibraryError.known(error) ?? error.localizedDescription
    }

    // MARK: - Passage de synchronisation

    private func runPass(client: RemoteFileStore) async throws -> (changedLocally: Bool, failures: [String]) {
        lastPassWasSkipped = false
        modifiedRemote = false
        let rootETag = try await client.rootETag()
        if rootETag == nil { try await client.ensureBaseFolder() }

        localEntries = scanLocal()
        let openNotePaths = Set(store.editingURLs.compactMap { relativePath(of: $0) })
        let localFavorites = store.favoritePaths()

        uploadedNotes = []
        downloadedNotes = []

        // Rien n'a changé ni ici ni sur le serveur : une seule requête suffit.
        if state.formatVersion == Self.formatVersion,
           let rootETag, !rootETag.isEmpty, rootETag == state.rootETag,
           !hasLocalChanges(ignoring: openNotePaths),
           localFavorites == Set(state.favorites ?? []) {
            localEntries = [:]
            lastPassWasSkipped = true
            return (false, [])
        }

        remoteEntries = [:]
        remoteNotePaths = [:]
        remoteFiles = [:]
        var legacyNotes: [String: RemoteEntry] = [:]
        for entry in try await client.listAll() {
            if entry.isFolder {
                remoteEntries[entry.path] = entry
            } else if let notePath = Self.notePath(forRemoteData: entry.path) {
                remoteEntries[notePath] = entry.moved(to: notePath)
                remoteNotePaths[notePath] = entry.path
            } else if Self.isNote(entry.path) {
                legacyNotes[entry.path] = entry
            } else if Self.isImportable(entry.path) {
                remoteFiles[entry.path] = entry
            }
        }
        // Anciennes notes encore visibles (« Nom.supernote ») : utilisées tant
        // qu'elles n'ont pas été converties.
        for (path, entry) in legacyNotes where remoteEntries[path] == nil {
            remoteEntries[path] = entry
            remoteNotePaths[path] = path
        }
        let paths = Set(localEntries.keys).union(remoteEntries.keys).union(records.keys).sorted { a, b in
            let depthA = a.split(separator: "/").count
            let depthB = b.split(separator: "/").count
            return depthA == depthB ? a < b : depthA < depthB
        }

        var newRecords: [String: SyncRecord] = [:]
        var skippedPrefixes: [String] = []
        var changedLocally = false
        var failures: [String] = []

        for path in paths {
            if skippedPrefixes.contains(where: { path.hasPrefix($0 + "/") }) { continue }
            let old = records[path]
            // Une note ouverte est synchronisée à sa fermeture.
            if openNotePaths.contains(path) {
                if let old { newRecords[path] = old }
                continue
            }
            do {
                let outcome = try await reconcile(path, local: localEntries[path], remote: remoteEntries[path], old: old, client: client)
                if let record = outcome.record { newRecords[path] = record }
                if outcome.changedLocally { changedLocally = true }
                if outcome.skipChildren { skippedPrefixes.append(path) }
            } catch WebDAVError.unauthorized {
                throw WebDAVError.unauthorized
            } catch let error as URLError {
                records = newRecords.merging(records) { new, _ in new }
                saveRecords()
                throw error
            } catch {
                failures.append(Self.describe(error))
                if let old { newRecords[path] = old }
            }
        }

        records = newRecords

        try await convertLegacyNotes(legacyNotes, client: client, failures: &failures)

        // PDF supprimé sur le Mac ou le site : la note part à la corbeille.
        if try await removeNotesWithDeletedPDF(skipping: openNotePaths, client: client, failures: &failures) {
            changedLocally = true
        }

        // PDF et images déposés sur Nextcloud (depuis le Mac, le site…) : ils
        // deviennent des notes, envoyées au passage suivant.
        if try await importForeignFiles(Array(remoteFiles.values), client: client, failures: &failures) {
            changedLocally = true
            needsAnotherPass = true
        }

        // Chaque note modifiée est aussi envoyée en PDF annoté.
        try await exportAnnotatedPDFs(skipping: openNotePaths, client: client, failures: &failures)

        localEntries = [:]
        remoteEntries = [:]

        if try await syncFavorites(local: localFavorites, client: client) { changedLocally = true }

        // L'ETag n'est fiable que si on n'a rien changé nous-mêmes sur le serveur.
        state.rootETag = failures.isEmpty && !modifiedRemote && openNotePaths.isEmpty ? rootETag : nil
        state.formatVersion = Self.formatVersion
        saveRecords()
        return (changedLocally, failures)
    }

    /// Y a-t-il ici des changements pas encore envoyés ?
    private func hasLocalChanges(ignoring openPaths: Set<String>) -> Bool {
        for (path, entry) in localEntries where !openPaths.contains(path) {
            guard let record = records[path] else { return true }
            if !entry.isFolder && !matches(record, entry) { return true }
        }
        return records.keys.contains { localEntries[$0] == nil && !openPaths.contains($0) }
    }

    /// Fusionne les favoris d'ici et du serveur (ajouts et retraits des deux côtés).
    /// Renvoie vrai si les favoris locaux ont changé.
    private func syncFavorites(local: Set<String>, client: RemoteFileStore) async throws -> Bool {
        let remoteData = try await client.downloadIfExists(Self.favoritesPath)
        let remoteFile = remoteData.flatMap { try? JSONDecoder().decode(FavoritesFile.self, from: $0) }
        let remote = Set(remoteFile?.paths ?? [])
        let base = Set(state.favorites ?? [])

        var merged = base.intersection(local).intersection(remote)
            .union(local.subtracting(base))
            .union(remote.subtracting(base))
        let existing = Set(scanLocal().keys)
        merged = merged.intersection(existing)

        var changedLocally = false
        if merged != local {
            store.applyFavoritePaths(merged)
            changedLocally = true
        }
        if merged != remote || (remoteFile == nil && !merged.isEmpty) {
            let data = try JSONEncoder().encode(FavoritesFile(paths: merged.sorted()))
            _ = try await client.upload(data, to: Self.favoritesPath, modified: .now)
            modifiedRemote = true
        }
        state.favorites = merged.sorted()
        return changedLocally
    }

    private func reconcile(_ path: String, local: LocalEntry?, remote: RemoteEntry?, old: SyncRecord?, client: RemoteFileStore) async throws -> Outcome {
        switch (local, remote) {
        case let (local?, remote?):
            if local.isFolder && remote.isFolder { return Outcome(record: .folder) }
            if local.isFolder != remote.isFolder { return Outcome(record: old) }

            guard let old else {
                // Première rencontre : même fichier ? sinon le plus récent gagne.
                let remoteDate = remote.modified ?? .distantPast
                if local.size == remote.size && abs(remoteDate.timeIntervalSince(local.date)) < 2 {
                    return Outcome(record: SyncRecord(isFolder: false, localDate: local.date, localSize: local.size, etag: remote.etag))
                }
                return remoteDate > local.date
                    ? try await download(path, remote, client: client)
                    : try await upload(path, local, client: client)
            }

            let localChanged = !matches(old, local)
            let remoteChanged = old.etag != remote.etag
            switch (localChanged, remoteChanged) {
            case (false, false):
                return Outcome(record: old)
            case (true, false):
                return try await upload(path, local, client: client)
            case (false, true):
                return try await download(path, remote, client: client)
            case (true, true):
                try keepConflictCopy(of: path)
                needsAnotherPass = true
                return try await download(path, remote, client: client)
            }

        case let (local?, nil):
            guard let old else { return try await upload(path, local, client: client) }
            // Supprimé sur le serveur… sauf si on a modifié quelque chose ici entre-temps.
            if local.isFolder ? hasUnsyncedLocalChanges(under: path) : !matches(old, local) {
                return try await upload(path, local, client: client)
            }
            store.moveToTrash([localURL(path, isFolder: local.isFolder)])
            return Outcome(record: nil, changedLocally: true, skipChildren: local.isFolder)

        case let (nil, remote?):
            guard let old else { return try await download(path, remote, client: client) }
            // Supprimé ici… sauf si le serveur a une version plus récente.
            if remote.isFolder ? hasUnsyncedRemoteChanges(under: path) : old.etag != remote.etag {
                return try await download(path, remote, client: client)
            }
            if remote.isFolder {
                try await client.delete(path, isFolder: true)
            } else {
                try await deleteRemoteNote(path, client: client)
            }
            modifiedRemote = true
            return Outcome(record: nil, skipChildren: remote.isFolder)

        case (nil, nil):
            return Outcome(record: nil)
        }
    }

    private func upload(_ path: String, _ local: LocalEntry, client: RemoteFileStore) async throws -> Outcome {
        modifiedRemote = true
        if local.isFolder {
            try await client.makeFolder(path)
            return Outcome(record: .folder)
        }
        let data = try Data(contentsOf: localURL(path, isFolder: false))
        let remotePath = Self.remoteDataPath(forNote: path)
        let etag = try await client.upload(data, to: remotePath, modified: local.date)
        remoteNotePaths[path] = remotePath
        uploadedNotes.insert(path)
        return Outcome(record: SyncRecord(isFolder: false, localDate: local.date, localSize: local.size, etag: etag))
    }

    private func download(_ path: String, _ remote: RemoteEntry, client: RemoteFileStore) async throws -> Outcome {
        let url = localURL(path, isFolder: remote.isFolder)
        let fm = FileManager.default
        if remote.isFolder {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            return Outcome(record: .folder, changedLocally: true)
        }
        let data = try await client.download(remoteNotePaths[path] ?? Self.remoteDataPath(forNote: path))
        downloadedNotes.insert(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let preserved = url.extendedAttributes(FileAttributes.preservedOnWrite)
        try data.write(to: url, options: .atomic)
        url.restoreExtendedAttributes(preserved)

        let values = try url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let record = SyncRecord(
            isFolder: false,
            localDate: values.contentModificationDate,
            localSize: Int64(values.fileSize ?? data.count),
            etag: remote.etag
        )
        return Outcome(record: record, changedLocally: true)
    }

    /// Renomme la version locale en « Nom (conflit) » pour ne rien perdre.
    private func keepConflictCopy(of path: String) throws {
        let url = localURL(path, isFolder: false)
        let folder = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent + " (conflit)"
        var index = 1
        var target: URL
        repeat {
            let name = index == 1 ? base : "\(base) \(index)"
            target = folder.appending(path: "\(name).\(NoteFile.fileExtension)")
            index += 1
        } while FileManager.default.fileExists(atPath: target.path(percentEncoded: false))
        try FileManager.default.moveItem(at: url, to: target)
    }

    private func hasUnsyncedLocalChanges(under folder: String) -> Bool {
        localEntries.contains { path, entry in
            guard path.hasPrefix(folder + "/") else { return false }
            guard let record = records[path] else { return true }
            return !entry.isFolder && !matches(record, entry)
        }
    }

    private func hasUnsyncedRemoteChanges(under folder: String) -> Bool {
        remoteEntries.contains { path, entry in
            guard path.hasPrefix(folder + "/") else { return false }
            guard let record = records[path] else { return true }
            return !entry.isFolder && record.etag != entry.etag
        }
    }

    private func matches(_ record: SyncRecord, _ local: LocalEntry) -> Bool {
        guard let date = record.localDate else { return record.isFolder == local.isFolder }
        return abs(date.timeIntervalSince(local.date)) < 0.001 && record.localSize == local.size
    }

    // MARK: - PDF et images venus du serveur

    private static func isImportable(_ path: String) -> Bool {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        guard !name.hasPrefix("."), let dot = name.lastIndex(of: ".") else { return false }
        return LibraryStore.importableExtensions.contains(name[name.index(after: dot)...].lowercased())
    }

    /// « Cours/Chapitre 1.pdf » → « Cours/Chapitre 1.supernote ».
    private static func notePath(forImport path: String) -> String {
        guard let dot = path.lastIndex(of: "."), !path[dot...].contains("/") else { return path + "." + NoteFile.fileExtension }
        return String(path[..<dot]) + "." + NoteFile.fileExtension
    }

    /// « Cours/Maths.supernote » → « Cours/Maths.pdf » (le PDF annoté visible).
    static func exportPath(forNote path: String) -> String {
        String(path.dropLast(NoteFile.fileExtension.count)) + "pdf"
    }

    /// « Cours/Maths.supernote » → « Cours/.Maths.supernote » (données cachées).
    static func remoteDataPath(forNote path: String) -> String {
        var parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let name = parts.popLast() else { return path }
        return (parts + ["." + name]).joined(separator: "/")
    }

    /// Inverse de `remoteDataPath`, ou nil si ce n'est pas un fichier de données.
    static func notePath(forRemoteData path: String) -> String? {
        var parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let name = parts.popLast(), name.hasPrefix("."), isNote(name), name.count > NoteFile.fileExtension.count + 2 else { return nil }
        return (parts + [String(name.dropFirst())]).joined(separator: "/")
    }

    /// Supprime une note du serveur : ses données, et son PDF s'il est bien le nôtre.
    private func deleteRemoteNote(_ path: String, client: RemoteFileStore) async throws {
        try await client.delete(remoteNotePaths[path] ?? Self.remoteDataPath(forNote: path), isFolder: false)
        let pdfPath = Self.exportPath(forNote: path)
        if let pdf = remoteFiles[pdfPath], let exported = state.exports?[path], pdf.etag == exported {
            try await client.delete(pdfPath, isFolder: false)
            remoteFiles[pdfPath] = nil
        }
        state.exports?[path] = nil
        state.imports?[pdfPath] = nil
    }

    /// Notes envoyées par une ancienne version (« Nom.supernote » visible) :
    /// leurs données passent dans le fichier caché.
    private func convertLegacyNotes(_ legacy: [String: RemoteEntry], client: RemoteFileStore, failures: inout [String]) async throws {
        for (path, _) in legacy.sorted(by: { $0.key < $1.key }) {
            do {
                if remoteNotePaths[path] == path, let record = records[path],
                   FileManager.default.fileExists(atPath: localURL(path, isFolder: false).path(percentEncoded: false)) {
                    let data = try Data(contentsOf: localURL(path, isFolder: false))
                    let hidden = Self.remoteDataPath(forNote: path)
                    let etag = try await client.upload(data, to: hidden, modified: record.localDate ?? .now)
                    var updated = record
                    updated.etag = etag
                    records[path] = updated
                    remoteNotePaths[path] = hidden
                } else if remoteNotePaths[path] == path {
                    continue
                }
                try await client.delete(path, isFolder: false)
                modifiedRemote = true
            } catch let error as URLError {
                throw error
            } catch WebDAVError.unauthorized {
                throw WebDAVError.unauthorized
            } catch {
                failures.append(Self.describe(error))
            }
        }
    }

    /// Le PDF d'une note a disparu du serveur (supprimé sur le Mac…) : si la
    /// note n'a pas changé ici, elle est supprimée aussi.
    private func removeNotesWithDeletedPDF(skipping open: Set<String>, client: RemoteFileStore, failures: inout [String]) async throws -> Bool {
        var changed = false
        for (path, _) in state.exports ?? [:] {
            let pdfPath = Self.exportPath(forNote: path)
            guard remoteFiles[pdfPath] == nil, !open.contains(path), !uploadedNotes.contains(path),
                  let record = records[path], let local = localEntries[path], matches(record, local)
            else { continue }
            do {
                if remoteNotePaths[path] != nil {
                    try await client.delete(remoteNotePaths[path] ?? Self.remoteDataPath(forNote: path), isFolder: false)
                    modifiedRemote = true
                }
                store.moveToTrash([localURL(path, isFolder: false)])
                records[path] = nil
                state.exports?[path] = nil
                state.imports?[pdfPath] = nil
                changed = true
            } catch let error as URLError {
                throw error
            } catch WebDAVError.unauthorized {
                throw WebDAVError.unauthorized
            } catch {
                failures.append(Self.describe(error))
            }
        }
        return changed
    }

    /// Transforme en notes les PDF et images du serveur qu'on ne connaît pas
    /// encore. Les PDF annotés qu'on a envoyés nous-mêmes sont reconnus et
    /// laissés tels quels. Renvoie vrai si des notes ont été créées ou mises à jour.
    private func importForeignFiles(_ foreign: [RemoteEntry], client: RemoteFileStore, failures: inout [String]) async throws -> Bool {
        let present = Set(foreign.map(\.path))
        var imports = (state.imports ?? [:]).filter { present.contains($0.key) }
        var exports = state.exports ?? [:]
        var unannotated = Set(state.unannotatedImports ?? [])
        var changed = false
        defer {
            state.imports = imports
            state.exports = exports
            state.unannotatedImports = unannotated.sorted()
        }

        for entry in foreign.sorted(by: { $0.path < $1.path }) {
            let etag = entry.etag ?? "\(entry.size)-\(entry.modified?.timeIntervalSince1970 ?? 0)"
            if imports[entry.path] == etag { continue }
            let notePath = Self.notePath(forImport: entry.path)
            let noteURL = localURL(notePath, isFolder: false)
            let noteExists = localEntries[notePath] != nil
                || FileManager.default.fileExists(atPath: noteURL.path(percentEncoded: false))
            let isPDF = (entry.path as NSString).pathExtension.lowercased() == "pdf"
            let isOurExport = isPDF && exports[notePath] != nil

            // PDF d'une note qu'on connaît déjà.
            if isOurExport {
                let untouched = noteExists && unannotated.contains(notePath)
                    && records[notePath].flatMap { record in localEntries[notePath].map { matches(record, $0) } } == true
                if downloadedNotes.contains(notePath) || !noteExists {
                    // Un autre appareil a modifié la note et renvoyé son PDF.
                    imports[entry.path] = etag
                    exports[notePath] = etag
                    continue
                }
                if !untouched {
                    // Le PDF a été remplacé ailleurs alors que la note est annotée :
                    // la nouvelle version arrive dans une note à part.
                    if try await importFile(entry, as: store.uniqueNoteURL(
                        in: noteURL.deletingLastPathComponent(),
                        baseName: noteURL.deletingPathExtension().lastPathComponent + " (nouvelle version)"
                    ), client: client, failures: &failures) {
                        changed = true
                    }
                    imports[entry.path] = etag
                    exports[notePath] = etag
                    continue
                }
                // Note pas encore annotée : on la remplace par la nouvelle version.
                if try await importFile(entry, as: noteURL, client: client, failures: &failures) { changed = true }
                imports[entry.path] = etag
                exports[notePath] = etag
                continue
            }

            // Une note du même nom existe déjà (faite ici ou sur un autre appareil).
            if noteExists || remoteEntries[notePath] != nil || records[notePath] != nil {
                imports[entry.path] = etag
                if isPDF { exports[notePath] = etag }
                continue
            }

            if try await importFile(entry, as: noteURL, client: client, failures: &failures) {
                changed = true
                if isPDF {
                    exports[notePath] = etag
                    unannotated.insert(notePath)
                }
            }
            imports[entry.path] = etag
        }
        return changed
    }

    /// Télécharge un PDF ou une image et en fait une note à l'adresse donnée.
    private func importFile(_ entry: RemoteEntry, as target: URL, client: RemoteFileStore, failures: inout [String]) async throws -> Bool {
        do {
            let data = try await client.download(entry.path)
            guard let file = LibraryStore.noteFile(importing: data, fileExtension: (entry.path as NSString).pathExtension) else {
                return false
            }
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.write(to: target)
            return true
        } catch let error as URLError {
            throw error
        } catch WebDAVError.unauthorized {
            throw WebDAVError.unauthorized
        } catch {
            failures.append(Self.describe(error))
            return false
        }
    }

    /// Envoie le PDF annoté des notes modifiées ici (et de celles qui n'en ont
    /// pas encore). Une note importée d'un PDF et pas encore annotée garde
    /// son PDF d'origine.
    private func exportAnnotatedPDFs(skipping open: Set<String>, client: RemoteFileStore, failures: inout [String]) async throws {
        var exports = state.exports ?? [:]
        var imports = state.imports ?? [:]
        var unannotated = Set(state.unannotatedImports ?? [])
        defer {
            state.exports = exports
            state.imports = imports
            state.unannotatedImports = unannotated.sorted()
        }

        for (path, record) in records.sorted(by: { $0.key < $1.key }) where !record.isFolder && Self.isNote(path) && !open.contains(path) {
            let needsExport: Bool
            if uploadedNotes.contains(path) {
                // Une note importée vient d'être envoyée telle quelle : son PDF est déjà le bon.
                needsExport = !(unannotated.contains(path) && exports[path] != nil && !hasBeenEdited(path))
                if needsExport { unannotated.remove(path) }
            } else {
                needsExport = exports[path] == nil
            }
            guard needsExport else { continue }

            let url = localURL(path, isFolder: false)
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { continue }
            do {
                let title = url.deletingPathExtension().lastPathComponent
                let exported = try await NoteExporter.exportPDF(of: [url], title: title)
                defer { try? FileManager.default.removeItem(at: exported.deletingLastPathComponent()) }
                let data = try Data(contentsOf: exported)
                let pdfPath = Self.exportPath(forNote: path)
                let etag = try await client.upload(data, to: pdfPath, modified: .now) ?? UUID().uuidString
                exports[path] = etag
                imports[pdfPath] = etag
                modifiedRemote = true
            } catch let error as URLError {
                throw error
            } catch WebDAVError.unauthorized {
                throw WebDAVError.unauthorized
            } catch {
                failures.append(Self.describe(error))
            }
        }
    }

    /// Une note importée a-t-elle été modifiée depuis son import ? (Elle a
    /// alors été envoyée au moins une fois avant ce passage.)
    private func hasBeenEdited(_ path: String) -> Bool {
        // Juste importée : pas de données sur le serveur avant ce passage.
        remoteEntries[path] != nil
    }

    // MARK: - Fichiers locaux

    private static func isNote(_ path: String) -> Bool {
        path.lowercased().hasSuffix("." + NoteFile.fileExtension)
    }

    private func normalizedPath(_ url: URL) -> String {
        var path = url.resolvingSymlinksInPath().path(percentEncoded: false)
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }

    private func relativePath(of url: URL) -> String? {
        let root = normalizedPath(store.rootURL)
        let path = normalizedPath(url)
        guard path.hasPrefix(root + "/") else { return nil }
        return String(path.dropFirst(root.count + 1)).precomposedStringWithCanonicalMapping
    }

    private func localURL(_ path: String, isFolder: Bool) -> URL {
        store.rootURL.appending(path: path, directoryHint: isFolder ? .isDirectory : .notDirectory)
    }

    private func scanLocal() -> [String: LocalEntry] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: store.rootURL, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [:] }

        var result: [String: LocalEntry] = [:]
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            let isFolder = values.isDirectory ?? false
            guard isFolder || Self.isNote(url.lastPathComponent),
                  let path = relativePath(of: url)
            else { continue }
            result[path] = LocalEntry(
                isFolder: isFolder,
                date: values.contentModificationDate ?? .distantPast,
                size: Int64(values.fileSize ?? 0)
            )
        }
        return result
    }

    private func saveRecords() {
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: stateURL, options: .atomic)
        }
    }
}
