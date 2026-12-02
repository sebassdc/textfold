import Foundation

/// Keep one instance for all scenes. The importer must durably commit by item.id
/// so a retry after a crash between the library commit and receipt is safe.
actor SharedImportService {
    enum Outcome: Sendable, Equatable {
        case imported
        case duplicate
    }

    struct Failure: Sendable {
        let id: String
        let message: String
    }

    struct Report: Sendable {
        var imported = 0
        var duplicates = 0
        var failures: [Failure] = []
    }

    typealias Importer = @Sendable (SharedImport) async throws -> Void

    private let inbox: SharedInbox?
    private let receipts: URL
    private var importing = false

    init(receipts: URL, inbox: SharedInbox? = .configured()) {
        self.receipts = receipts
        self.inbox = inbox
    }

    func drain(using importer: Importer) async throws -> Report {
        guard !importing else { throw SharedImportError.busy }
        guard let inbox else { return Report() }
        importing = true
        defer { importing = false }
        var report = Report()
        for file in try inbox.pendingFiles() {
            try Task.checkCancellation()
            let id = file.deletingPathExtension().lastPathComponent
            do {
                let item = try SharedImport.decode(SharedImport.readFile(file, limit: SharedImport.maxTransferBytes))
                guard item.id == id else { throw SharedImportError.malformed }
                let outcome = try await accept(item, using: importer)
                try FileManager.default.removeItem(at: file)
                switch outcome {
                case .imported: report.imported += 1
                case .duplicate: report.duplicates += 1
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let message = (error as? SharedImportError)?.localizedDescription ??
                    "TextFold couldn’t import this share. It is still in the inbox. Try again."
                report.failures.append(Failure(id: id, message: message))
            }
        }
        return report
    }

    func importTransferFile(_ url: URL, using importer: Importer) async throws -> Outcome {
        guard !importing else { throw SharedImportError.busy }
        importing = true
        defer { importing = false }
        try Task.checkCancellation()

        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var bytes: Result<Data, Error> = .failure(SharedImportError.malformed)
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinated in
            bytes = Result { try SharedImport.readFile(coordinated, limit: SharedImport.maxTransferBytes) }
        }
        if let coordinationError { throw coordinationError }
        return try await accept(SharedImport.decode(bytes.get()), using: importer)
    }

    private func accept(_ item: SharedImport, using importer: Importer) async throws -> Outcome {
        try Task.checkCancellation()
        let manager = FileManager.default
        let receipt = receipts.appendingPathComponent(item.id)
        guard !manager.fileExists(atPath: receipt.path) else { return .duplicate }
        try manager.createDirectory(at: receipts, withIntermediateDirectories: true)
        try await importer(item)
        try Data().write(to: receipt, options: .atomic)
        return .imported
    }
}
