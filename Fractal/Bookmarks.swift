//
//  Bookmarks.swift
//  Saved viewports, persisted as .par files under
//  ~/Library/Application Support/Fractal/Bookmarks/. Independent of the
//  navigation history (⌘[/⌘]) — these stick around across launches and serve
//  as named favourites or a hand-curated tour through the catalogue.
//

import AppKit
import Foundation

@Observable
final class Bookmarks {
    static let shared = Bookmarks()

    /// Folder URL — created on demand. Each bookmark is one `.par` file inside.
    static var folderURL: URL {
        let fm = FileManager.default
        let support = (try? fm.url(for: .applicationSupportDirectory,
                                   in: .userDomainMask,
                                   appropriateFor: nil, create: true))
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let folder = support.appendingPathComponent("Fractal/Bookmarks")
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// One bookmark file on disk.
    struct Item: Identifiable, Hashable {
        let url: URL
        var name: String { url.deletingPathExtension().lastPathComponent }
        var id: URL { url }
    }

    /// Current set, sorted alphabetically by display name.
    private(set) var items: [Item] = []

    private init() { refresh() }

    /// Re-scan the folder. Cheap — called on init and after add/delete.
    func refresh() {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: Self.folderURL,
                                                 includingPropertiesForKeys: nil)) ?? []
        items = urls
            .filter { $0.pathExtension.lowercased() == "par" }
            .map { Item(url: $0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Write a bookmark to disk. If a `name` collision exists, append " 2", " 3", … to disambiguate.
    @discardableResult
    func add(name: String, parText: String) -> URL? {
        let base = sanitize(name.isEmpty ? "Bookmark" : name)
        var candidate = base
        var counter = 2
        let fm = FileManager.default
        while fm.fileExists(atPath: Self.folderURL.appendingPathComponent("\(candidate).par").path) {
            candidate = "\(base) \(counter)"
            counter += 1
        }
        let url = Self.folderURL.appendingPathComponent("\(candidate).par")
        do {
            try parText.write(to: url, atomically: true, encoding: .utf8)
            refresh()
            return url
        } catch {
            NSSound.beep()
            return nil
        }
    }

    func delete(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        refresh()
    }

    /// Open the bookmarks folder in Finder — useful when the user wants to copy
    /// bookmarks out, share them, or hand-edit a `.par` file.
    func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Self.folderURL])
    }

    private func sanitize(_ s: String) -> String {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed.unicodeScalars.map { scalar -> Character in
            if scalar.value < 32 || scalar == "/" || scalar == ":" || scalar == "\\" {
                return "_"
            }
            return Character(scalar)
        }
        return String(cleaned).isEmpty ? "Bookmark" : String(cleaned)
    }
}
