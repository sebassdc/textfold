import Foundation

struct ReaderState: Codable {
    struct Bookmark: Codable, Identifiable {
        var id = UUID()
        let position: WebLibraryStore.ReadingPosition
        let title: String
    }

    var storage: [String: String] = [:]
    var bookmarks: [Bookmark] = []
    var generated: ReaderGeneratedContent?

    static func currentNotes(_ storage: [String: String], for page: ReaderPage) -> [[String: Any]]? {
        guard let json = storage[notesKey(for: page)],
              let value = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] else {
            return nil
        }
        return value
    }

    static func notesKey(for page: ReaderPage) -> String {
        "dr-notes:" + page.documentID + ((page.payload["saved"] as? String).map { ":" + $0 } ?? "")
    }
}

enum ReaderStorage {
    static let preferences: Set<String> = [
        "pf-ui-lang", "textfold.type", "dr-keep-mine", "textfold.save", "dr-lang", "dr-last-shade"
    ]

    static func accepts(_ key: String, notesKey: String) -> Bool {
        preferences.contains(key) || key == notesKey || key == "textfold.pos"
    }

    static func read(root: URL, id: UUID) throws -> ReaderState {
        let url = directory(root: root, id: id).appendingPathComponent("reader.json")
        do {
            return try JSONDecoder().decode(ReaderState.self, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return ReaderState()
        }
    }

    static func write(_ state: ReaderState, root: URL, id: UUID) throws {
        let folder = directory(root: root, id: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: folder.appendingPathComponent("reader.json"), options: .atomic)
    }

    static func directory(root: URL, id: UUID) -> URL {
        root.appendingPathComponent(".reader", isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true)
    }
}
