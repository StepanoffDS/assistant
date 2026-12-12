import Foundation

struct ObsidianFolderLocation {
    let url: URL
    let isTestCopy: Bool
}

struct ObsidianFolderConnection {
    let bookmarkKey: String
    let defaults: UserDefaults
    let testCopy: URL?
    let checkedRoot: (URL) throws -> URL
    let unavailableFolder: any Error

    var savedBookmark: Data? { defaults.data(forKey: bookmarkKey) }

    func restore() throws -> ObsidianFolderLocation? {
        guard let bookmark = savedBookmark else {
            guard let testCopy, let url = try? checkedRoot(testCopy) else { return nil }
            return ObsidianFolderLocation(url: url, isTestCopy: true)
        }

        do {
            var stale = false
            let url = try Self.resolve(bookmark, stale: &stale)
            let root = try checkedRoot(url)
            if stale { return try connect(root) }
            return location(at: root)
        } catch {
            throw unavailableFolder
        }
    }

    static func resolve(_ bookmark: Data) throws -> URL {
        var stale = false
        return try resolve(bookmark, stale: &stale)
    }

    private static func resolve(_ bookmark: Data, stale: inout Bool) throws -> URL {
        try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    func connect(_ url: URL) throws -> ObsidianFolderLocation {
        let root = try checkedRoot(url)
        // This local build runs outside App Sandbox. The bookmark identifies the
        // folder after relaunch or rename, while macOS controls file access.
        let bookmark = try root.bookmarkData(options: .minimalBookmark)
        defaults.set(bookmark, forKey: bookmarkKey)
        return location(at: root)
    }

    private func location(at url: URL) -> ObsidianFolderLocation {
        ObsidianFolderLocation(url: url, isTestCopy: url.path == testCopy?.standardizedFileURL.path)
    }
}
