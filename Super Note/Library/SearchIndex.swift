import Foundation

/// Texte cherchable des notes (écriture reconnue + texte des PDF) et nombre
/// de pages, lus hors du thread principal et mis en cache selon la date de
/// modification.
nonisolated final class SearchIndex: @unchecked Sendable {
    static let shared = SearchIndex()

    private struct Entry {
        let modified: Date
        let text: String
        let pageCount: Int
    }

    private var cache: [URL: Entry] = [:]
    private let lock = NSLock()

    /// Extrait autour de la première occurrence, pour chaque note qui contient la requête.
    @concurrent
    func snippets(matching query: String, in notes: [(URL, Date)]) async -> [URL: String] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [:] }
        var result: [URL: String] = [:]
        for (url, modified) in notes {
            if Task.isCancelled { break }
            let text = text(of: url, modified: modified)
            if let snippet = Self.snippet(of: needle, in: text) {
                result[url] = snippet
            }
        }
        return result
    }

    /// Nombre de pages d'une note (nil si elle est illisible).
    @concurrent
    func pageCount(of url: URL, modified: Date) async -> Int? {
        let count = entry(of: url, modified: modified).pageCount
        return count > 0 ? count : nil
    }

    private func text(of url: URL, modified: Date) -> String {
        entry(of: url, modified: modified).text
    }

    private func entry(of url: URL, modified: Date) -> Entry {
        if let entry = lock.withLock({ cache[url] }), entry.modified == modified {
            return entry
        }
        let file = try? NoteFile.load(from: url)
        let entry = Entry(modified: modified, text: file?.searchableText ?? "", pageCount: file?.pages.count ?? 0)
        lock.withLock { cache[url] = entry }
        return entry
    }

    static func snippet(of query: String, in text: String) -> String? {
        guard let range = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
        let start = text.index(range.lowerBound, offsetBy: -30, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: 50, limitedBy: text.endIndex) ?? text.endIndex
        var snippet = String(text[start..<end]).replacingOccurrences(of: "\n", with: " ")
        if start > text.startIndex { snippet = "…" + snippet }
        if end < text.endIndex { snippet += "…" }
        return snippet
    }
}
