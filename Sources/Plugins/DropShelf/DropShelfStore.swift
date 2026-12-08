import Foundation
import Observation

struct ShelfItem: Identifiable, Equatable, Sendable {
    let id: UUID
    let url: URL
    let addedAt: Date
    var exists: Bool

    var fileName: String { url.lastPathComponent }
    var folderName: String { url.deletingLastPathComponent().lastPathComponent }

    init(id: UUID = UUID(), url: URL, addedAt: Date = Date(), exists: Bool = true) {
        self.id = id
        self.url = url.standardizedFileURL
        self.addedAt = addedAt
        self.exists = exists
    }
}

@MainActor
@Observable
final class DropShelfStore {
    private(set) var items: [ShelfItem] = []
    private let maxItems = 30
    private let fileExistsCheck: (URL) -> Bool

    init(fileExistsCheck: @escaping (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) {
        self.fileExistsCheck = fileExistsCheck
    }

    var validURLs: [URL] {
        items.filter(\.exists).map(\.url)
    }

    @discardableResult
    func add(urls: [URL]) -> Int {
        var added = 0
        for rawURL in urls where rawURL.isFileURL {
            let url = rawURL.standardizedFileURL
            guard fileExistsCheck(url) else { continue }
            if let existingIndex = items.firstIndex(where: { $0.url == url }) {
                var existing = items.remove(at: existingIndex)
                existing.exists = true
                items.insert(existing, at: 0)
            } else {
                items.insert(ShelfItem(url: url, exists: true), at: 0)
                added += 1
            }
        }
        if items.count > maxItems {
            items = Array(items.prefix(maxItems))
        }
        return added
    }

    func remove(id: UUID) {
        items.removeAll { $0.id == id }
    }

    func removeMissing() {
        refreshExistence()
        items.removeAll { !$0.exists }
    }

    func clear() {
        items.removeAll()
    }

    func refreshExistence() {
        for idx in items.indices {
            items[idx].exists = fileExistsCheck(items[idx].url)
        }
    }
}
