import Foundation

@main
enum WebLibraryStoreTests {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    static func main() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        try lifecycle(in: scratch)
        try duplicateAndConflict(in: scratch)
        try invalidImports(in: scratch)
        try recoverInterruptedImport(in: scratch)
        try await concurrentImportsAndEdits(in: scratch)
        print("5 library tests passed")

        for argument in CommandLine.arguments.dropFirst() {
            try productionExport(at: URL(fileURLWithPath: argument), in: scratch)
            print("Production export round trip passed for \(URL(fileURLWithPath: argument).lastPathComponent)")
        }
    }

    static func lifecycle(in scratch: URL) throws {
        let root = scratch.appendingPathComponent("lifecycle")
        let store = try WebLibraryStore(rootURL: root)
        let input = try write(html(title: "Café and 東京", name: "Desktop title"), named: "図書.html", in: scratch)
        let original = try Data(contentsOf: input)
        guard case .imported(let imported) = try store.importHTML(from: input) else {
            throw Failure(description: "A new export should create an entry")
        }
        try check(imported.documentID == "paper-1" && imported.originalTitle == "Café and 東京", "Preserve the source ID and title")
        try check(imported.title == "Desktop title", "Use an exported display name")
        try check(imported.authors == ["Ana Gómez"] && imported.language == "ja" && imported.sourceKind == "markdown", "Read library metadata")
        try check(imported.exportFilename == "図書.html", "Preserve a non-ASCII export name")
        let document = try store.documentURL(for: imported.id)
        try FileManager.default.removeItem(at: input)
        try check(Data(contentsOf: document) == original, "Read archived bytes after the original disappears")

        let renamed = try store.rename(imported.id, to: "  Read again  ")
        let opened = try store.markOpened(imported.id)
        let position = WebLibraryStore.ReadingPosition(unitID: "s1-p4", level: 2, offset: -31, language: "ja")
        try store.saveReadingPosition(position, for: imported.id)
        try check(renamed.title == "Read again" && opened.lastOpenedAt != nil, "Persist display name and last opened date")
        try expect(.invalidReadingPosition) {
            try store.saveReadingPosition(.init(unitID: "p8", level: 5, offset: .infinity), for: imported.id)
        }

        let trashed = try store.trash(imported.id)
        try check(store.trash(imported.id).trashedAt == trashed.trashedAt, "Trashing twice keeps the first deletion date")
        try expect(.trashedDocument) { try store.markOpened(imported.id) }
        let reopened = try WebLibraryStore(rootURL: root)
        try check(reopened.entries().isEmpty, "Hide trashed entries after relaunch")
        try check(reopened.entries(inTrash: true) == [trashed], "Keep metadata and position in Trash")
        let restored = try reopened.restore(imported.id)
        try check(restored.id == imported.id && restored.readingPosition == position, "Restore the same document and position")
        try check(reopened.entries(inTrash: true).isEmpty && reopened.entries() == [restored], "Restored files return to the active library")
        try check(reopened.documentURL(for: imported.id) == document, "Use a stable document URL across Trash and restore")
        try check(reopened.rename(imported.id, to: "  ").title == imported.originalTitle, "Reset a name to the source title")
        try check(reopened.saveReadingPosition(nil, for: imported.id).readingPosition == nil, "Clear a saved position")

        let exported = scratch.appendingPathComponent("再読.html")
        try reopened.exportHTML(for: imported.id, to: exported)
        try check(Data(contentsOf: exported) == original, "Re-export the same original HTML, including notes and unknown content")
        try expect(.invalidDestination) { try reopened.exportHTML(for: imported.id, to: document) }
        try expect(.missingDocument) { try reopened.documentURL(for: UUID()) }
    }

    static func duplicateAndConflict(in scratch: URL) throws {
        let root = scratch.appendingPathComponent("conflicts")
        let store = try WebLibraryStore(rootURL: root)
        let first = try write(html(), named: "example.html", in: scratch)
        let copy = try write(html(), named: "copy.html", in: scratch)
        let revision = try write(html(title: "Revised title"), named: "revision.html", in: scratch)
        let firstEntry = try store.importHTML(from: first, isExample: true).entry
        try check(firstEntry.isExample, "Identify the bundled example")
        try store.rename(firstEntry.id, to: "My example")
        let trashed = try store.trash(firstEntry.id)
        try check(store.importHTML(from: copy) == .duplicate(trashed), "Honor an exact duplicate across names and Trash")
        try check(store.entries().isEmpty, "A repeated example import leaves Trash alone")
        guard case .conflict(let newEntry) = try store.importHTML(from: revision) else {
            throw Failure(description: "A different export with the same source ID should create a separate entry")
        }
        try check(newEntry.id != firstEntry.id && newEntry.documentID == firstEntry.documentID, "Use independent local instance IDs")
        try check(store.importHTML(from: revision) == .duplicate(newEntry), "Retried conflict imports are idempotent")
        try check(store.entries(inTrash: true) == [trashed] && store.entries() == [newEntry], "Keep both copies and their metadata")
        try check(Data(contentsOf: store.documentURL(for: firstEntry.id)) == Data(contentsOf: first), "Preserve the older export")
        try check(Data(contentsOf: store.documentURL(for: newEntry.id)) == Data(contentsOf: revision), "Preserve the new export")
    }

    static func invalidImports(in scratch: URL) throws {
        let store = try WebLibraryStore(rootURL: scratch.appendingPathComponent("invalid"))
        let cases = [
            ("<html><title>TextFold</title></html>", WebLibraryStore.LibraryError.invalidExport),
            (String(html().dropLast(7)), .invalidExport),
            (html().replacingOccurrences(of: #""atoms":{}"#, with: #""atoms":[]"#), .invalidExport),
            (html().replacingOccurrences(of: " id=", with: " data-id="), .invalidExport),
            (html().replacingOccurrences(of: #""app":false"#, with: #""app":true"#), .hostedPage),
        ]
        for (index, invalid) in cases.enumerated() {
            let input = try write(invalid.0, named: "invalid-\(index).html", in: scratch)
            try expect(invalid.1) { try store.importHTML(from: input) }
        }
        try check(store.entries().isEmpty && store.entries(inTrash: true).isEmpty, "Reject invalid inputs without adding records")

        let legacy = html().replacingOccurrences(of: #","app":false"#, with: "")
        let file = try write(legacy, named: "legacy.htm", in: scratch)
        try check(store.importHTML(from: file).entry.documentID == "paper-1", "Accept a legacy standalone export without the app flag")
    }

    static func recoverInterruptedImport(in scratch: URL) throws {
        let root = scratch.appendingPathComponent("interrupted")
        let store = try WebLibraryStore(rootURL: root)
        let first = try write(html(), named: "durable.html", in: scratch)
        let committed = try store.importHTML(from: first).entry
        let abandoned = root.appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: abandoned, withIntermediateDirectories: false)
        _ = try write("partial bytes", named: "document.html", in: abandoned)

        let restarted = try WebLibraryStore(rootURL: root)
        try check(restarted.entries() == [committed], "An incomplete import stays out of the library after relaunch")
        try check(!FileManager.default.fileExists(atPath: abandoned.path), "Clean up an abandoned import")
        try check(restarted.importHTML(from: first) == .duplicate(committed), "A retry reuses the committed import")
    }

    static func concurrentImportsAndEdits(in scratch: URL) async throws {
        let root = scratch.appendingPathComponent("concurrent")
        let first = try WebLibraryStore(rootURL: root)
        let second = try WebLibraryStore(rootURL: root)
        let file = try write(html(), named: "concurrent.html", in: scratch)
        async let firstResult = first.importHTML(from: file)
        async let secondResult = second.importHTML(from: file)
        let results = try await [firstResult, secondResult]
        let id = results[0].entry.id
        try check(results[1].entry.id == id && first.entries().count == 1, "Concurrent duplicate imports create one archive entry")
        try check(results.contains(.imported(results[0].entry)) && results.contains(.duplicate(results[0].entry)), "Return the committed entry to both callers")

        let position = WebLibraryStore.ReadingPosition(unitID: "p2", level: 3, offset: 25)
        async let renamed = first.rename(id, to: "Concurrent name")
        async let saved = second.saveReadingPosition(position, for: id)
        _ = try await (renamed, saved)
        let entries = try first.entries()
        try check(entries.first?.title == "Concurrent name" && entries.first?.readingPosition == position, "Concurrent edits preserve both changes")
    }

    static func productionExport(at url: URL, in scratch: URL) throws {
        let store = try WebLibraryStore(rootURL: scratch.appendingPathComponent(UUID().uuidString))
        let entry = try store.importHTML(from: url).entry
        let exported = scratch.appendingPathComponent("production-\(entry.id).html")
        try store.exportHTML(for: entry.id, to: exported)
        try check(Data(contentsOf: exported) == Data(contentsOf: url), "Round-trip a production TextFold export byte for byte")
    }

    static func html(title: String = "Paper", name: String? = nil) -> String {
        let nameField = name.map { ",\"name\":\"\($0)\"" } ?? ""
        return """
        <!DOCTYPE html><html><head><title>TextFold</title></head><body>
        <script id='paper-data' type='application/json'>
        {"meta":{"id":"paper-1","title":"\(title)","authors":["Ana Gómez"],"lang":"ja","source":{"kind":"markdown"}\(nameField)},"units":{},"atoms":{},"chunks":[],"blocks":[],"notes":[{"id":"n1","body":"Keep me"}],"unknown":{"value":1},"app":false}
        </script><script>/* reader */</script></body></html>
        """
    }

    static func write(_ text: String, named name: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    static func check(_ condition: @autoclosure () throws -> Bool, _ description: String) throws {
        guard try condition() else { throw Failure(description: description) }
    }

    static func expect<T>(_ expected: WebLibraryStore.LibraryError, _ run: () throws -> T) throws {
        do {
            _ = try run()
        } catch let actual as WebLibraryStore.LibraryError where actual == expected {
            return
        }
        throw Failure(description: "Expected \(expected)")
    }
}
