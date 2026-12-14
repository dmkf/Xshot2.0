import AppKit
import Foundation

enum XshotError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let message): return message
        }
    }
}

final class OutputStore {
    private let bookmarkKey = "outputDirectoryBookmark"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var displayPath: String {
        (try? directory().path) ?? defaultDirectory.path
    }

    private var defaultDirectory: URL {
        FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("xshot", isDirectory: true)
    }

    func setDirectory(_ url: URL) throws {
        let bookmark = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        defaults.set(bookmark, forKey: bookmarkKey)
    }

    func directory() throws -> URL {
        guard let bookmark = defaults.data(forKey: bookmarkKey) else { return defaultDirectory }
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale)
        if stale { try setDirectory(url) }
        return url
    }

    func withDirectory<T>(_ action: (URL) throws -> T) throws -> T {
        let url = try directory()
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return try action(url)
    }

    func save(data: Data, extension fileExtension: String) throws -> URL {
        try withDirectory { directory in
            try writeUnique(extension: fileExtension, in: directory) { staging in
                try data.write(to: staging, options: .atomic)
            }
        }
    }

    func save(file: URL, extension fileExtension: String) throws -> URL {
        try withDirectory { directory in
            try writeUnique(extension: fileExtension, in: directory) { staging in
                try FileManager.default.copyItem(at: file, to: staging)
            }
        }
    }

    private func writeUnique(extension fileExtension: String, in directory: URL, write: (URL) throws -> Void) throws -> URL {
        let staging = directory.appendingPathComponent(".xshot-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: staging) }
        try write(staging)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let base = "Xshot_\(formatter.string(from: Date()))"
        for index in 0..<10_000 {
            let suffix = index == 0 ? "" : "_\(index)"
            let destination = directory.appendingPathComponent("\(base)\(suffix).\(fileExtension)")
            do {
                try FileManager.default.moveItem(at: staging, to: destination)
                return destination
            } catch {
                if FileManager.default.fileExists(atPath: destination.path) { continue }
                throw error
            }
        }
        throw XshotError.message("无法生成唯一的文件名。")
    }
}
