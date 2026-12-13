#if os(macOS)
import AppKit
import PDFKit

/// Recently opened PDFs, kept with security-scoped bookmarks so the sandboxed app can
/// reopen them later without asking again.
final class RecentStore: ObservableObject {
    struct Entry: Codable, Identifiable, Hashable {
        let path: String
        var bookmark: Data
        var lastOpened: Date

        var id: String { path }
        var url: URL { URL(fileURLWithPath: path) }
        var name: String { url.deletingPathExtension().lastPathComponent }
        var folder: String { url.deletingLastPathComponent().lastPathComponent }
    }

    @Published private(set) var entries: [Entry] = []
    @Published private(set) var thumbnails: [String: NSImage] = [:]
    /// Paths whose file could not be found or read.
    @Published private(set) var missing: Set<String> = []

    private let defaultsKey = "recentFiles"
    private let limit = 60
    private var loading: Set<String> = []

    init() {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = saved
        }
    }

    func noteOpened(_ url: URL) {
        guard let bookmark = Self.bookmark(for: url) else { return }
        let path = url.standardizedFileURL.path
        entries.removeAll { $0.path == path }
        entries.insert(Entry(path: path, bookmark: bookmark, lastOpened: Date()), at: 0)
        if entries.count > limit { entries.removeLast(entries.count - limit) }
        missing.remove(path)
        thumbnails[path] = nil // the file may have changed since
        persist()
    }

    func remove(_ entry: Entry) {
        entries.removeAll { $0.path == entry.path }
        persist()
    }

    func clear() {
        entries = []
        persist()
    }

    /// Files whose name or folder contains every word of `query`.
    func matching(_ query: String) -> [Entry] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return entries }
        return entries.filter { entry in
            let haystack = "\(entry.name) \(entry.folder)".lowercased()
            return words.allSatisfy { haystack.contains($0) }
        }
    }

    /// The file's current URL (following moves and renames). Callers start and stop
    /// security-scoped access themselves.
    func resolve(_ entry: Entry) -> URL? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: entry.bookmark, options: [.withSecurityScope],
                                 relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        if stale, url.startAccessingSecurityScopedResource() {
            defer { url.stopAccessingSecurityScopedResource() }
            if let fresh = Self.bookmark(for: url), let index = entries.firstIndex(of: entry) {
                entries[index].bookmark = fresh
                persist()
            }
        }
        return url
    }

    /// Renders the first page in the background, once per file.
    func loadThumbnail(for entry: Entry) {
        let path = entry.path
        guard thumbnails[path] == nil, !loading.contains(path), !missing.contains(path) else { return }
        loading.insert(path)
        let bookmark = entry.bookmark
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var stale = false
            var image: NSImage?
            if let url = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope],
                                  relativeTo: nil, bookmarkDataIsStale: &stale) {
                let scoped = url.startAccessingSecurityScopedResource()
                image = PDFDocument(url: url)?.page(at: 0)?.thumbnail(of: CGSize(width: 320, height: 420), for: .cropBox)
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.loading.remove(path)
                if let image { self.thumbnails[path] = image } else { self.missing.insert(path) }
            }
        }
    }

    static func bookmark(for url: URL) -> Data? {
        try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
}
#endif
