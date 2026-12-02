import Foundation

struct SharedInbox: Sendable {
    enum EnqueueResult { case queued, alreadyQueued }

    let directory: URL

    static func configured(bundle: Bundle = .main) -> Self? {
        guard let group = bundle.object(forInfoDictionaryKey: "TextFoldAppGroup") as? String,
              group.hasPrefix("group."),
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        else { return nil }
        return Self(directory: container.appendingPathComponent("TextFoldInbox", isDirectory: true))
    }

    func enqueue(_ item: SharedImport) throws -> EnqueueResult {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString).tmp")
        defer { try? manager.removeItem(at: temporary) }
        try item.encoded().write(to: temporary, options: .atomic)
        let destination = directory.appendingPathComponent(item.id + ".json")
        // Publish a complete file without replacing an existing entry for the same input.
        if link(temporary.path, destination.path) == 0 { return .queued }
        let code = errno
        if code == EEXIST { return .alreadyQueued }
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    func pendingFiles() throws -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { url in
                    let id = url.deletingPathExtension().lastPathComponent.utf8
                    return url.pathExtension == "json" && id.count == 64 &&
                        id.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
                }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
    }
}
