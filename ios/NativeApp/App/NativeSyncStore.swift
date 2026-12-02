import CryptoKit
import Foundation
import TextFoldAnnotations
import TextFoldTransfer
import ZIPFoundation

enum NativeSyncStoreError: LocalizedError {
    case invalidBundle, invalidReceipt

    var errorDescription: String? {
        switch self {
        case .invalidBundle: "The desktop sent an invalid or oversized document archive. Sync again."
        case .invalidReceipt: "The returned edits belong to a different document revision. Sync again."
        }
    }
}

extension NativeLibrary {
    private func syncedEntry(desktop: String, document: String) throws -> NativeEntry? {
        try entries().first { $0.syncDesktop == desktop && $0.documentID == document }
    }

    func syncRevision(desktop: String, document: String) throws -> String? {
        try syncedEntry(desktop: desktop, document: document)?.revision
    }

    func syncEdits(desktop: String, document: String) async throws -> Data? {
        guard let entry = try syncedEntry(desktop: desktop, document: document) else { return nil }
        let opened = try open(entry.id)
        let payload = try editsExport(opened, notes: await opened.notes.load())
        let envelope = try JSONDecoder().decode(SyncReceipt.self, from: payload)
        return envelope.changes.isEmpty ? nil : payload
    }

    func syncImport(desktop: String, document: String, zip: URL, acknowledgedEdits: Data? = nil) async throws {
        if try entries(inTrash: true).contains(where: { $0.syncDesktop == desktop && $0.documentID == document }) { return }
        let fm = FileManager.default
        let stage = root.appending(path: ".sync-" + UUID().uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        try SyncArchive.unpack(zip, into: stage)
        let bundle = try TransferBundle.open(at: stage)
        guard bundle.documents.count == 1, let item = bundle.documents.first, item.id == document else {
            throw NativeSyncStoreError.invalidBundle
        }
        let rich = try Data(contentsOf: bundle.fileURL("document.json", for: document))
        let doc = try NativeDocument(bytes: rich)
        let incoming = try NotesDocument(json: Data(contentsOf: bundle.fileURL("notes.json", for: document)))
        guard doc.meta.id == document, incoming.paper.id == document else { throw NativeSyncStoreError.invalidBundle }
        let original = item.originalPaths.first { $0.lowercased().hasSuffix(".pdf") } ?? item.originalPaths.first
        let previous = try syncedEntry(desktop: desktop, document: document)
        if previous?.revision == item.revision { return }
        let destination = bundles.appending(path: bundle.id)
        try fm.createDirectory(at: bundles, withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) {
            let existing = try TransferBundle.open(at: destination)
            guard existing.documents.count == 1, existing.documents[0].id == document,
                  existing.documents[0].revision == item.revision,
                  existing.documents[0].files.map(\.sha256) == item.files.map(\.sha256)
            else { throw NativeSyncStoreError.invalidBundle }
        } else {
            _ = try TransferBundle.copyFromFiles(stage, to: destination)
        }
        let entry = NativeEntry(id: previous?.id ?? UUID(), title: doc.meta.title, documentID: document,
                                importedAt: previous?.importedAt ?? Date(),
                                digest: SHA256.hash(data: rich).map { String(format: "%02x", $0) }.joined(),
                                name: previous?.name, originalName: original.map { URL(fileURLWithPath: $0).lastPathComponent },
                                bundleID: bundle.id, revision: item.revision, syncDesktop: desktop, syncOriginalPath: original)
        let dir = root.appending(path: entry.id.uuidString)
        let metadata = try JSONEncoder().encode(entry)
        if let previous, let oldID = previous.bundleID {
            let old = try TransferBundle.open(at: bundles.appending(path: oldID))
            let baseline = try NotesDocument(json: Data(contentsOf: old.fileURL("notes.json", for: document)))
            let store = NotesStore(documentDirectory: dir, paper: doc.paper)
            let local = try await store.load()
            guard try syncedEntry(desktop: desktop, document: document)?.bundleID == oldID else {
                throw NativeSyncStoreError.invalidReceipt
            }
            var base = baseline.notes
            if let acknowledgedEdits {
                let receipt = try JSONDecoder().decode(SyncReceipt.self, from: acknowledgedEdits)
                guard receipt.document == document, receipt.bundle == oldID, receipt.revision == previous.revision else {
                    throw NativeSyncStoreError.invalidReceipt
                }
                base = try receipt.applying(to: base)
            }
            let merged = try Self.mergeSyncNotes(base: base, local: local.notes, remote: incoming.notes)
            // The store compares the expected notes while holding the same lock as the reader's editor.
            if merged != local.notes {
                _ = try store.saveReaderNotes(JSONEncoder().encode(merged), expected: local.notes)
            }
            try metadata.write(to: dir.appending(path: "entry.json"), options: .atomic)
        } else {
            let initial = stage.appending(path: "entry")
            try fm.createDirectory(at: initial, withIntermediateDirectories: false)
            try incoming.json().write(to: initial.appending(path: "notes.json"))
            try metadata.write(to: initial.appending(path: "entry.json"))
            try fm.moveItem(at: initial, to: dir)
        }
        if let oldID = previous?.bundleID, oldID != bundle.id,
           !(try (entries() + entries(inTrash: true))).contains(where: { $0.bundleID == oldID }) {
            try? fm.removeItem(at: bundles.appending(path: oldID))
        }
    }

    static func mergeSyncNotes(base: [Annotation], local: [Annotation], remote: [Annotation]) throws -> [Annotation] {
        func indexed(_ notes: [Annotation]) -> [String: Annotation] {
            Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0) })
        }
        func content(_ note: Annotation?) -> [String: NoteJSON]? {
            note?.fields.filter { $0.key != "updated" && $0.key != "created" }
        }
        let original = indexed(base), phone = indexed(local), desktop = indexed(remote)
        let order = remote.map(\.id) + local.map(\.id).filter { desktop[$0] == nil }
        var merged: [Annotation] = []
        for id in order {
            let old = content(original[id]), here = content(phone[id]), there = content(desktop[id])
            if here == old || here == there {
                if let remoteNote = desktop[id] { merged.append(remoteNote) }
            } else if there == old {
                if let localNote = phone[id] { merged.append(localNote) }
            } else if let remoteNote = desktop[id], let localNote = phone[id] {
                // Keep both edits with separate stable IDs so a retry cannot create another copy.
                merged.append(remoteNote)
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                let bytes = try encoder.encode(here)
                let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                var fields = localNote.fields
                fields["id"] = .string("n-phone-conflict-" + hash)
                fields["text"] = .string(localNote.text.isEmpty ? "Conflicting iPhone highlight" : "iPhone edit: " + localNote.text)
                let copy = try Annotation(fields: fields)
                if phone[copy.id] == nil && desktop[copy.id] == nil { merged.append(copy) }
            } else if let survivor = phone[id] ?? desktop[id] {
                // A concurrent edit wins over a deletion.
                merged.append(survivor)
            }
        }
        return merged
    }
}

private struct SyncReceipt: Decodable {
    let bundle: String
    let revision: String
    let document: String
    let changes: [Change]

    struct Change: Decodable {
        let op: String
        let id: String?
        let note: Annotation?
        let text: String?
        let shade: Int?
    }

    func applying(to base: [Annotation]) throws -> [Annotation] {
        var notes = Dictionary(uniqueKeysWithValues: base.map { ($0.id, $0) })
        for change in changes {
            switch change.op {
            case "add":
                guard let note = change.note, notes[note.id] == nil else { throw NativeSyncStoreError.invalidReceipt }
                notes[note.id] = note
            case "update":
                guard let id = change.id, var note = notes[id], let text = change.text else {
                    throw NativeSyncStoreError.invalidReceipt
                }
                note.text = text
                note.shade = change.shade ?? 2
                notes[id] = note
            case "delete":
                guard let id = change.id, notes.removeValue(forKey: id) != nil else { throw NativeSyncStoreError.invalidReceipt }
            default: throw NativeSyncStoreError.invalidReceipt
            }
        }
        return Array(notes.values)
    }
}

enum SyncArchive {
    static func unpack(_ zip: URL, into directory: URL) throws {
        let limit = 1024 * 1024 * 1024
        let archive = try Archive(url: zip, accessMode: .read)
        var remaining = limit
        var seen = Set<String>()
        for entry in archive {
            try Task.checkCancellation()
            var path = entry.path
            if entry.type == .directory && path.hasSuffix("/") { path.removeLast() }
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard seen.count < 32768, path.utf8.count <= 4096, !path.contains("\\"),
                  !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  seen.insert(path.precomposedStringWithCanonicalMapping.lowercased()).inserted,
                  entry.type != .symlink, entry.uncompressedSize <= UInt64(remaining)
            else { throw NativeSyncStoreError.invalidBundle }
            let target = directory.appendingPathComponent(path)
            let fm = FileManager.default
            if entry.type == .directory {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard !fm.fileExists(atPath: target.path), fm.createFile(atPath: target.path, contents: nil) else {
                throw NativeSyncStoreError.invalidBundle
            }
            let file = try FileHandle(forWritingTo: target)
            defer { try? file.close() }
            var written = 0
            let crc = try archive.extract(entry) { chunk in
                try Task.checkCancellation()
                guard chunk.count <= remaining, UInt64(written + chunk.count) <= entry.uncompressedSize else {
                    throw NativeSyncStoreError.invalidBundle
                }
                try file.write(contentsOf: chunk)
                written += chunk.count
                remaining -= chunk.count
            }
            guard UInt64(written) == entry.uncompressedSize, crc == entry.checksum else {
                throw NativeSyncStoreError.invalidBundle
            }
        }
    }
}
