import Foundation
import TextFoldTransfer

enum ReaderTransfer {
    static func edits(page: ReaderPage, notes: [[String: Any]]?, root: URL) throws -> Data {
        guard var envelope = page.payload["transfer"] as? [String: Any],
              let bundleID = envelope["bundle"] as? String,
              bundleID.range(of: #"^[a-f0-9]{32}$"#, options: .regularExpression) != nil,
              let baseline = page.payload["notes"] as? [[String: Any]] else {
            throw TransferError.invalidEdits
        }
        let local = root.appendingPathComponent(".bundles", isDirectory: true)
            .appendingPathComponent(bundleID, isDirectory: true)
        let bundle = try TransferBundle.open(at: local)
        var changes: [[String: Any]] = []
        var previous: [String: [String: Any]] = [:]
        for note in baseline {
            guard let id = note["id"] as? String, previous.updateValue(note, forKey: id) == nil else {
                throw TransferError.invalidEdits
            }
        }
        for note in notes ?? baseline {
            guard let id = note["id"] as? String, note["anchor"] is [String: Any] else {
                throw TransferError.invalidEdits
            }
            if let old = previous.removeValue(forKey: id) {
                let text = note["text"] as? String ?? ""
                let shade = note["shade"] as? Int
                if old["kind"] as? String != "ask",
                   text != (old["text"] as? String ?? "") || shade != old["shade"] as? Int {
                    changes.append(["op": "update", "id": id, "text": text, "shade": shade as Any? ?? NSNull()])
                }
            } else if let kind = note["kind"] as? String, ["note", "highlight"].contains(kind) {
                changes.append(["op": "add", "note": note])
            }
        }
        for id in previous.keys.sorted() { changes.append(["op": "delete", "id": id]) }
        envelope["changes"] = changes
        let json = try ReaderPage.json(envelope)
        return try TransferEditsFile(readerJSON: json, bundle: bundle, documentID: page.documentID).data
    }
}
