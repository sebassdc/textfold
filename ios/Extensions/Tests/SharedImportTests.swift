import Foundation
import Testing
@testable import TextFoldSharedImport

@Suite struct SharedImportTests {
    @Test func snapshotKeepsContentAndProvenance() throws {
        let original = try snapshot(url: "HTTPS://Example.COM:443/article#start")
        let decoded = try SharedImport.decode(original.encoded())
        guard case .snapshot(let value) = decoded.payload else {
            Issue.record("Snapshot kind changed in transit")
            return
        }
        #expect(value.url == "https://example.com/article")
        #expect(value.html == "<article>Rendered page</article>")
        #expect(value.title == "Article")
        #expect(value.taken == "2026-01-01T00:00:00.000Z")
        #expect(value.read?.defuddle?.html == "<p>Rendered page</p>")
        #expect(original.id == decoded.id)
        #expect(original.id == (try snapshot(taken: "2026-01-02T00:00:00.000Z")).id)
        #expect(original.id != (try snapshot(html: "<p>New revision</p>")).id)
        #expect(original.id != (try SharedImport(.link(URL(string: value.url)!))).id)
    }

    @Test func urlAndTextRoundTrip() throws {
        let link = try SharedImport(.link(URL(string: "https://example.com#fragment")!))
        let decodedLink = try SharedImport.decode(link.encoded())
        guard case .link(let url) = decodedLink.payload else {
            Issue.record("Link kind changed in transit")
            return
        }
        #expect(url.absoluteString == "https://example.com/")
        #expect(link.id == decodedLink.id)
        let selection = "  A selected passage\n\n含义  "
        let text = try SharedImport(.text(selection))
        let decodedText = try SharedImport.decode(text.encoded())
        guard case .text(let value) = decodedText.payload else {
            Issue.record("Text kind changed in transit")
            return
        }
        #expect(value == selection)
        #expect(decodedText.id == text.id)
    }

    @Test func fileRoundTripAndDuplicateIdentity() throws {
        let bytes = Data("A passage with **emphasis**.".utf8)
        let file = try SharedImport(.file(name: "Original.md", data: bytes))
        let decoded = try SharedImport.decode(file.encoded())
        guard case .file(let name, let data) = decoded.payload else {
            Issue.record("File kind changed in transit")
            return
        }
        #expect(name == "Original.md")
        #expect(data == bytes)
        #expect(file.id == decoded.id)
        #expect(file.id == (try SharedImport(.file(name: "Renamed.MD", data: bytes))).id)
        #expect(file.id != (try SharedImport(.file(name: "Original.txt", data: bytes))).id)
    }

    @Test func rejectsMalformedTransfers() throws {
        for value in [
            "{",
            #"{"format":"unknown","version":1}"#,
            #"{"format":"textfold/snapshot","version":1,"url":"https://example.com","html":null}"#,
            #"{"format":"textfold/share","version":1,"kind":"url","url":"https://example.com"}"#,
            #"{"format":"textfold/share","version":1,"kind":"file","name":"test.pdf","data":"not base64"}"#
        ] {
            #expect(throws: SharedImportError.malformed) { try SharedImport.decode(Data(value.utf8)) }
        }
        let newer = Data(#"{"format":"textfold/share","version":2,"kind":"text","text":"hello"}"#.utf8)
        #expect(throws: SharedImportError.unsupportedVersion) { try SharedImport.decode(newer) }
        for raw in ["javascript:alert(1)", "file:///etc/hosts", "https://user:secret@example.com", "https:///"] {
            #expect(throws: SharedImportError.malformed) { try snapshot(url: raw) }
        }
        #expect(throws: SharedImportError.malformed) { try snapshot(html: " \n\t ") }
        #expect(throws: SharedImportError.malformed) { try SharedImport(.text(" \n\t ")) }
    }

    @Test func limitsBytesAndUnderstandsSafeFileNames() throws {
        #expect(throws: SharedImportError.tooLarge) {
            try SharedImport(.text(String(repeating: "é", count: SharedImport.maxTextBytes / 2 + 1)))
        }
        #expect(throws: SharedImportError.tooLarge) {
            try SharedImport(.file(name: "large.pdf", data: Data(count: SharedImport.maxFileBytes + 1)))
        }
        #expect(throws: SharedImportError.tooLarge) {
            try SharedImport.decode(Data(count: SharedImport.maxTransferBytes + 1))
        }
        #expect(throws: SharedImportError.tooLarge) {
            try snapshot(html: String(repeating: "é", count: SharedImport.maxSnapshotBytes / 2)).encoded()
        }
        for name in ["../../paper.md", "C:\\paper.pdf", "paper\n.pdf", "paper.exe"] {
            #expect(throws: SharedImportError.unsupportedFile) {
                try SharedImport(.file(name: name, data: Data([1])))
            }
        }
    }

    @Test func boundedReadRejectsDirectoriesSymlinksAndOversizeFiles() throws {
        try withWorkspace { root in
            let original = root.appendingPathComponent("original.txt")
            try Data([1, 2, 3]).write(to: original)
            let symlink = root.appendingPathComponent("alias.txt")
            try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: original)
            #expect(try SharedImport.readFile(original, limit: 3) == Data([1, 2, 3]))
            #expect(throws: SharedImportError.tooLarge) { try SharedImport.readFile(original, limit: 2) }
            #expect(throws: SharedImportError.malformed) { try SharedImport.readFile(symlink, limit: 3) }
            #expect(throws: SharedImportError.malformed) { try SharedImport.readFile(root, limit: 3) }
        }
    }

    @Test func multipleWritersPublishOneCompleteEntry() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = SharedInbox(directory: root.appendingPathComponent("inbox"))
        #expect(try inbox.pendingFiles().isEmpty)
        let item = try snapshot()
        let count = try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<12 {
                group.addTask { try inbox.enqueue(item) == .queued }
            }
            var count = 0
            for try await queued in group where queued { count += 1 }
            return count
        }
        #expect(count == 1)
        let entries = try inbox.pendingFiles()
        #expect(entries.count == 1)
        let entry = try #require(entries.first)
        #expect(try SharedImport.decode(SharedImport.readFile(entry, limit: SharedImport.maxTransferBytes)).id == item.id)
        #expect(try FileManager.default.contentsOfDirectory(atPath: inbox.directory.path).count == 1)
    }

    @Test func cancellationAndFailureKeepPendingItems() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = SharedInbox(directory: root.appendingPathComponent("inbox"))
        let service = SharedImportService(receipts: root.appendingPathComponent("receipts"), inbox: inbox)
        let item = try snapshot()
        _ = try inbox.enqueue(item)
        await #expect(throws: CancellationError.self) {
            try await service.drain { _ in throw CancellationError() }
        }
        #expect(try inbox.pendingFiles().count == 1)
        let failure = try await service.drain { _ in throw UnexpectedCommit() }
        #expect(failure.failures.map(\.id) == [item.id])
        #expect(try inbox.pendingFiles().count == 1)
        let accepted = try await service.drain { input in #expect(input.id == item.id) }
        #expect(accepted.imported == 1)
        #expect(try inbox.pendingFiles().isEmpty)
    }

    @Test func savedFileAndInboxUseSameDurableReceipts() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let receipts = root.appendingPathComponent("receipts")
        let inbox = SharedInbox(directory: root.appendingPathComponent("inbox"))
        let item = try snapshot()
        let file = root.appendingPathComponent("TextFold" + SharedImport.transferSuffix)
        try item.encoded().write(to: file)
        let personalTeam = SharedImportService(receipts: receipts, inbox: nil)
        let imported = try await personalTeam.importTransferFile(file) { input in
            #expect(input.id == item.id)
        }
        #expect(imported == .imported)

        let relaunched = SharedImportService(receipts: receipts, inbox: inbox)
        _ = try inbox.enqueue(item)
        let report = try await relaunched.drain { _ in throw UnexpectedCommit() }
        #expect(report.duplicates == 1)
        #expect(report.failures.isEmpty)
        #expect(try inbox.pendingFiles().isEmpty)
        #expect(try await relaunched.importTransferFile(file) { _ in throw UnexpectedCommit() } == .duplicate)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aCorruptEntryDoesNotBlockOtherShares() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = SharedInbox(directory: root.appendingPathComponent("inbox"))
        let service = SharedImportService(receipts: root.appendingPathComponent("receipts"), inbox: inbox)
        let item = try snapshot()
        _ = try inbox.enqueue(item)
        let corruptID = String(repeating: "0", count: 64)
        try item.encoded().write(to: inbox.directory.appendingPathComponent(corruptID + ".json"))
        let report = try await service.drain { input in #expect(input.id == item.id) }
        #expect(report.imported == 1)
        #expect(report.failures.map(\.id) == [corruptID])
        #expect(try inbox.pendingFiles().count == 1)
    }

    private struct UnexpectedCommit: Error {}

    private func snapshot(
        url: String = "https://example.com/article#section",
        html: String = "<article>Rendered page</article>",
        taken: String = "2026-01-01T00:00:00.000Z"
    ) throws -> SharedImport {
        try SharedImport(.snapshot(.init(
            url: url,
            title: "Article",
            html: html,
            read: .init(
                defuddle: .init(html: "<p>Rendered page</p>", title: nil, author: nil, published: nil, site: nil, words: 2),
                readability: nil, notes: 0, formulas: 0, errors: []
            ),
            taken: taken,
            how: "extension"
        )))
    }

    private func workspace() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    private func withWorkspace(_ work: (URL) throws -> Void) throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        try work(root)
    }
}
