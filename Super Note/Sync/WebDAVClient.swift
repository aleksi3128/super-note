import Foundation

/// Paramètres du compte Nextcloud (le mot de passe est dans le trousseau).
struct NextcloudConfig: Codable, Equatable {
    var serverURL: String
    var username: String
    var remoteFolder: String

    static func normalizedServer(_ raw: String) -> String {
        var server = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = server.lowercased()
        if !lower.hasPrefix("http://") && !lower.hasPrefix("https://") {
            server = "https://" + server
        }
        while server.hasSuffix("/") { server.removeLast() }
        if server.hasSuffix("/index.php") { server.removeLast("/index.php".count) }
        return server
    }

    static func normalizedFolder(_ raw: String) -> String {
        let parts = raw.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return parts.isEmpty ? "Super Note" : parts.joined(separator: "/")
    }

    /// Racine WebDAV de l'utilisateur : …/remote.php/dav/files/<user>/
    var davRoot: URL? {
        URL(string: "\(serverURL)/remote.php/dav/files/\(WebDAVClient.encode(username))/")
    }

    /// Dossier distant synchronisé avec la bibliothèque.
    var baseURL: URL? {
        guard let root = davRoot else { return nil }
        let encoded = remoteFolder.split(separator: "/").map { WebDAVClient.encode(String($0)) }
        return URL(string: root.absoluteString + encoded.joined(separator: "/") + "/")
    }
}

nonisolated struct RemoteEntry: Sendable {
    /// Chemin relatif au dossier synchronisé, sans « / » au début ni à la fin.
    let path: String
    let isFolder: Bool
    let etag: String?
    let modified: Date?
    let size: Int64

    /// Même élément, vu sous un autre chemin.
    func moved(to newPath: String) -> RemoteEntry {
        RemoteEntry(path: newPath, isFolder: isFolder, etag: etag, modified: modified, size: size)
    }

    /// Les fichiers cachés sont ignorés, sauf les données des notes (« .Nom.supernote »).
    static func isListed(name: String, isFolder: Bool) -> Bool {
        guard name.hasPrefix(".") else { return true }
        return !isFolder && name.lowercased().hasSuffix(".supernote") && name.count > ".supernote".count + 1
    }
}

enum WebDAVError: LocalizedError {
    case invalidURL
    case unauthorized
    case http(Int, String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            "L'adresse du serveur n'est pas valide."
        case .unauthorized:
            "Nom d'utilisateur ou mot de passe d'application incorrect."
        case .http(let code, let operation):
            "Le serveur a répondu « \(code) » pendant \(operation)."
        case .invalidResponse:
            "Réponse inattendue du serveur."
        }
    }
}

/// Ce dont la synchronisation a besoin côté serveur (remplacé par un faux
/// serveur en mémoire dans les tests).
protocol RemoteFileStore: AnyObject {
    /// ETag du dossier synchronisé (nil s'il n'existe pas). Nextcloud le
    /// change dès qu'un élément change à l'intérieur, à n'importe quelle profondeur.
    func rootETag() async throws -> String?
    func ensureBaseFolder() async throws
    func listAll() async throws -> [RemoteEntry]
    func makeFolder(_ path: String) async throws
    /// Envoie un fichier et renvoie son nouvel ETag.
    func upload(_ data: Data, to path: String, modified: Date) async throws -> String?
    func download(_ path: String) async throws -> Data
    /// Comme `download`, mais renvoie nil si le fichier n'existe pas.
    func downloadIfExists(_ path: String) async throws -> Data?
    func delete(_ path: String, isFolder: Bool) async throws
}

/// Client WebDAV minimal pour Nextcloud (authentification Basic avec un
/// mot de passe d'application).
final class WebDAVClient: RemoteFileStore {
    let config: NextcloudConfig
    private let baseURL: URL
    private let davRoot: URL
    private let authorization: String
    private let session: URLSession

    private static let propfindBody = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:">
          <d:prop><d:getlastmodified/><d:getetag/><d:getcontentlength/><d:resourcetype/></d:prop>
        </d:propfind>
        """.utf8)

    init(config: NextcloudConfig, password: String) throws {
        guard let base = config.baseURL, let root = config.davRoot,
              base.scheme != nil, base.host() != nil
        else { throw WebDAVError.invalidURL }
        self.config = config
        baseURL = base
        davRoot = root
        authorization = "Basic " + Data("\(config.username):\(password)".utf8).base64EncodedString()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)
    }

    nonisolated static func encode(_ component: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/;?#&+=")
        return component.addingPercentEncoding(withAllowedCharacters: allowed) ?? component
    }

    private func url(for path: String, isFolder: Bool) -> URL {
        guard !path.isEmpty else { return baseURL }
        let encoded = path.split(separator: "/").map { Self.encode(String($0)) }.joined(separator: "/")
        return URL(string: baseURL.absoluteString + encoded + (isFolder ? "/" : ""))
            ?? baseURL.appending(path: path, directoryHint: isFolder ? .isDirectory : .notDirectory)
    }

    private func makeRequest(_ url: URL, method: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        return request
    }

    @discardableResult
    private func send(_ request: URLRequest, upload body: Data? = nil, operation: String, accept: Set<Int>) async throws -> (Data, HTTPURLResponse) {
        let (data, response): (Data, URLResponse)
        if let body {
            (data, response) = try await session.upload(for: request, from: body)
        } else {
            (data, response) = try await session.data(for: request)
        }
        guard let http = response as? HTTPURLResponse else { throw WebDAVError.invalidResponse }
        if http.statusCode == 401 { throw WebDAVError.unauthorized }
        guard accept.contains(http.statusCode) else { throw WebDAVError.http(http.statusCode, operation) }
        return (data, http)
    }

    // MARK: - Opérations

    /// Vérifie l'adresse et les identifiants.
    func checkCredentials() async throws {
        var request = makeRequest(davRoot, method: "PROPFIND")
        request.setValue("0", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.propfindBody
        try await send(request, operation: "la connexion", accept: [207])
    }

    /// Crée le dossier distant (et ses parents) s'il n'existe pas.
    func ensureBaseFolder() async throws {
        var current = davRoot.absoluteString
        for component in config.remoteFolder.split(separator: "/") {
            current += Self.encode(String(component)) + "/"
            guard let url = URL(string: current) else { throw WebDAVError.invalidURL }
            try await send(makeRequest(url, method: "MKCOL"), operation: "la création du dossier distant", accept: [201, 405])
        }
    }

    func rootETag() async throws -> String? {
        var request = makeRequest(baseURL, method: "PROPFIND")
        request.setValue("0", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.propfindBody
        let (data, response) = try await send(request, operation: "la lecture du dossier distant", accept: [207, 404])
        guard response.statusCode == 207 else { return nil }
        return PropfindParser.parse(data, basePath: baseURL.path(percentEncoded: false)).first { $0.path.isEmpty }?.etag ?? ""
    }

    func propfind(_ path: String, depth: Int, isFolder: Bool) async throws -> [RemoteEntry] {
        var request = makeRequest(url(for: path, isFolder: isFolder), method: "PROPFIND")
        request.setValue(String(depth), forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.propfindBody
        let (data, _) = try await send(request, operation: "la lecture de « \(path.isEmpty ? config.remoteFolder : path) »", accept: [207])
        return PropfindParser.parse(data, basePath: baseURL.path(percentEncoded: false))
    }

    /// Liste récursivement tout le dossier synchronisé (Depth 1 dossier par
    /// dossier, Nextcloud refusant souvent Depth: infinity). Les dossiers d'un
    /// même niveau sont lus en parallèle.
    func listAll() async throws -> [RemoteEntry] {
        var result: [RemoteEntry] = []
        var level = [""]
        while !level.isEmpty {
            var next: [String] = []
            for start in stride(from: 0, to: level.count, by: 6) {
                let batch = Array(level[start..<min(start + 6, level.count)])
                let listings = try await withThrowingTaskGroup(of: (String, [RemoteEntry]).self) { group in
                    for folder in batch {
                        group.addTask { (folder, try await self.propfind(folder, depth: 1, isFolder: true)) }
                    }
                    var collected: [(String, [RemoteEntry])] = []
                    for try await listing in group { collected.append(listing) }
                    return collected
                }
                for (folder, entries) in listings {
                    for entry in entries {
                        guard !entry.path.isEmpty, entry.path != folder else { continue }
                        let name = entry.path.split(separator: "/").last.map(String.init) ?? entry.path
                        guard RemoteEntry.isListed(name: name, isFolder: entry.isFolder) else { continue }
                        result.append(entry)
                        if entry.isFolder { next.append(entry.path) }
                    }
                }
            }
            level = next
        }
        return result
    }

    func makeFolder(_ path: String) async throws {
        try await send(makeRequest(url(for: path, isFolder: true), method: "MKCOL"),
                       operation: "la création de « \(path) »", accept: [201, 405])
    }

    /// Envoie un fichier et renvoie son nouvel ETag.
    func upload(_ data: Data, to path: String, modified: Date) async throws -> String? {
        var request = makeRequest(url(for: path, isFolder: false), method: "PUT")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue(String(Int(modified.timeIntervalSince1970)), forHTTPHeaderField: "X-OC-Mtime")
        let (_, response) = try await send(request, upload: data, operation: "l'envoi de « \(path) »", accept: [200, 201, 204])
        if let etag = response.value(forHTTPHeaderField: "OC-ETag") ?? response.value(forHTTPHeaderField: "ETag") {
            return PropfindParser.cleanETag(etag)
        }
        return try await propfind(path, depth: 0, isFolder: false).first?.etag
    }

    func download(_ path: String) async throws -> Data {
        let (data, _) = try await send(makeRequest(url(for: path, isFolder: false), method: "GET"),
                                       operation: "le téléchargement de « \(path) »", accept: [200])
        return data
    }

    func downloadIfExists(_ path: String) async throws -> Data? {
        let (data, response) = try await send(makeRequest(url(for: path, isFolder: false), method: "GET"),
                                              operation: "le téléchargement de « \(path) »", accept: [200, 404])
        return response.statusCode == 200 ? data : nil
    }

    func delete(_ path: String, isFolder: Bool) async throws {
        try await send(makeRequest(url(for: path, isFolder: isFolder), method: "DELETE"),
                       operation: "la suppression de « \(path) »", accept: [200, 204, 404])
    }
}

/// Analyse la réponse XML « multistatus » d'un PROPFIND.
nonisolated final class PropfindParser: NSObject, XMLParserDelegate {
    private let basePath: String
    private var entries: [RemoteEntry] = []
    private var text = ""
    private var href: String?
    private var isCollection = false
    private var etag: String?
    private var modified: Date?
    private var size: Int64 = 0

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter
    }()

    private init(basePath: String) {
        self.basePath = Self.trimmed(basePath).precomposedStringWithCanonicalMapping
    }

    static func parse(_ data: Data, basePath: String) -> [RemoteEntry] {
        let delegate = PropfindParser(basePath: basePath)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        parser.parse()
        return delegate.entries
    }

    static func cleanETag(_ raw: String) -> String {
        raw.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")).replacingOccurrences(of: "W/", with: "")
    }

    private static func trimmed(_ path: String) -> String {
        var result = path
        while result.count > 1 && result.hasSuffix("/") { result.removeLast() }
        return result
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        switch elementName {
        case "response":
            href = nil
            isCollection = false
            etag = nil
            modified = nil
            size = 0
        case "collection":
            isCollection = true
        default:
            break
        }
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName {
        case "href":
            href = value
        case "getetag":
            if !value.isEmpty { etag = Self.cleanETag(value) }
        case "getlastmodified":
            modified = Self.dateFormatter.date(from: value)
        case "getcontentlength":
            size = Int64(value) ?? 0
        case "response":
            if let href, let path = relativePath(from: href) {
                entries.append(RemoteEntry(path: path, isFolder: isCollection, etag: etag, modified: modified, size: size))
            }
        default:
            break
        }
        text = ""
    }

    private func relativePath(from href: String) -> String? {
        var raw = href
        if raw.lowercased().hasPrefix("http"), let url = URL(string: raw) {
            raw = url.path(percentEncoded: true)
        }
        let decoded = Self.trimmed(raw.removingPercentEncoding ?? raw).precomposedStringWithCanonicalMapping
        if decoded == basePath { return "" }
        guard decoded.hasPrefix(basePath + "/") else { return nil }
        return String(decoded.dropFirst(basePath.count + 1))
    }
}
