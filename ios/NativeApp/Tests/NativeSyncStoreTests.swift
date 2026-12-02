import CryptoKit
import Foundation
import TextFoldAnnotations
import XCTest
import ZIPFoundation
@testable import TextFoldNative

final class NativeSyncStoreTests: XCTestCase {
    func testTrashedExampleStaysHiddenAfterReopenAndCanBeRestored() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try NativeLibrary(root: folder)
        let original = try await library.example()
        try await library.setTrashed(original.id, true)
        let reopened = try NativeLibrary(root: folder)
        _ = try await reopened.example()
        let active = try await reopened.entries()
        let hidden = try await reopened.entries(inTrash: true)
        XCTAssertTrue(active.isEmpty)
        XCTAssertEqual(hidden.map(\.id), [original.id])
        try await reopened.setTrashed(original.id, false)
        let restored = try await reopened.entries()
        XCTAssertEqual(restored.map(\.id), [original.id])
    }

    func testIncomingRevisionsKeepEntryAndOfflineEditsMadeDuringUpload() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        let library = try NativeLibrary(root: temp.appending(path: "library"))
        let rich = try Data(contentsOf: XCTUnwrap(Bundle.main.url(forResource: "example-rich", withExtension: "json")))
        let doc = try NativeDocument(bytes: rich)
        let initial = try doc.embeddedNotes()
        let desktop = "desktop-a", id = doc.meta.id
        let noteID = try XCTUnwrap(initial.notes.first?.id)
        func archive(_ number: Int, _ notes: NotesDocument) throws -> URL {
            let source = temp.appending(path: "stage-\(number)")
            let folder = source.appending(path: "documents").appending(path: id)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let contents = ["document.json": rich, "notes.json": try notes.json(), "reader.html": Data("ok".utf8)]
            var files: [[String: Any]] = []
            for (name, bytes) in contents {
                try bytes.write(to: folder.appending(path: name))
                let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                files.append(["path": name, "size": bytes.count, "sha256": digest])
            }
            let manifest: [String: Any] = ["format":"textfold/mobile-bundle", "version":1,
                "bundle": String(repeating: String(number), count: 32),
                "documents":[["id":id, "title":doc.meta.title, "revision": String(repeating: String(number), count:64), "files":files]]]
            try JSONSerialization.data(withJSONObject: manifest).write(to: source.appending(path:"manifest.json"))
            let zip = temp.appending(path: "bundle-\(number).zip")
            try fm.zipItem(at: source, to: zip, shouldKeepParent: false)
            return zip
        }
        let firstZip = try archive(1, initial)
        try await library.syncImport(desktop: desktop, document: id, zip: firstZip)
        let entries = try await library.entries()
        let original = try XCTUnwrap(entries.first)
        let opened = try await library.open(original.id)
        let position = NativeReadingState(unitID: doc.unitOrder.first, level: .key)
        try await library.save(position, for: original.id)
        let accepted = try await opened.notes.updateNote(id: noteID) { $0.text = "Sent edit" }
        let sent = try await library.syncEdits(desktop: desktop, document: id)
        _ = try await opened.notes.updateNote(id: noteID) { $0.text = "Written during upload" }
        let secondZip = try archive(2, accepted)
        try await library.syncImport(desktop: desktop, document: id, zip: secondZip, acknowledgedEdits: sent)
        let fresh = try await library.open(original.id)
        XCTAssertEqual(fresh.state, position)
        let notes = try await fresh.notes.load()
        XCTAssertEqual(notes.notes.first?.text, "Written during upload")
        let remainingEdits = try await library.syncEdits(desktop: desktop, document: id)
        XCTAssertNotNil(remainingEdits)
        let reloaded = try NativeLibrary(root: temp.appending(path: "library"))
        let loadedEntries = try await reloaded.entries()
        XCTAssertEqual(loadedEntries.map(\.id), [original.id])
        XCTAssertEqual(loadedEntries.first?.revision, String(repeating:"2", count:64))
        try await reloaded.setTrashed(original.id, true)
        try await reloaded.syncImport(desktop: desktop, document: id, zip: secondZip)
        let visible = try await reloaded.entries()
        let outgoing = try await reloaded.syncEdits(desktop: desktop, document: id)
        XCTAssertTrue(visible.isEmpty)
        XCTAssertNil(outgoing)
        try await reloaded.setTrashed(original.id, false)
        let recovered = try await reloaded.open(original.id)
        let recoveredNotes = try await recovered.notes.load()
        XCTAssertEqual(recoveredNotes.notes.first?.text, "Written during upload")
    }

    func testConflictingEditsPreserveBothVersions() throws {
        let rich = try Data(contentsOf: XCTUnwrap(Bundle.main.url(forResource: "example-rich", withExtension: "json")))
        let note = try XCTUnwrap(NativeDocument(bytes: rich).embeddedNotes().notes.first)
        var local = note, remote = note
        local.text = "Phone"; remote.text = "Desktop"
        let both = try NativeLibrary.mergeSyncNotes(base: [note], local: [local], remote: [remote])
        XCTAssertEqual(both.map(\.text), ["Desktop", "iPhone edit: Phone"])
        XCTAssertEqual(Set(both.map(\.id)).count, 2)
        XCTAssertEqual(try NativeLibrary.mergeSyncNotes(base: [note], local: [local], remote: [note]), [local])
    }

    func testArchiveCannotEscapeScratchDirectory() throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appending(path: UUID().uuidString)
        let out = temp.appending(path: "unpacked")
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let url = temp.appending(path: "bad.zip")
        let archive = try Archive(url: url, accessMode: .create)
        try archive.addEntry(with: "../escape", type: .file, uncompressedSize: Int64(1)) { _, _ in Data([1]) }
        XCTAssertThrowsError(try SyncArchive.unpack(url, into: out))
        XCTAssertFalse(fm.fileExists(atPath: temp.appending(path: "escape").path))
    }
}
