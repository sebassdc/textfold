import CryptoKit
import Foundation

/// Local archive for standalone TextFold HTML. Use one store for all scenes.
final class WebLibraryStore: Sendable {
    struct Entry: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        let documentID: String
        let originalTitle: String
        let authors: [String]
        let language: String?
        let sourceKind: String?
        let originalFilename: String
        let addedAt: Date
        let isExample: Bool
        var customTitle: String?
        var lastOpenedAt: Date?
        var trashedAt: Date?
        var readingPosition: ReadingPosition?

        var title: String { customTitle ?? originalTitle }

        var exportFilename: String {
            let ext = URL(fileURLWithPath: originalFilename).pathExtension.lowercased()
            return ["htm", "html"].contains(ext) ? originalFilename : originalFilename + ".html"
        }
    }

    struct ReadingPosition: Codable, Equatable, Sendable {
        let unitID: String
        let level: Int
        let offset: Double
        var language: String? = nil
    }

    enum ImportResult: Equatable, Sendable {
        case imported(Entry)
        case duplicate(Entry)
        case conflict(Entry)

        var entry: Entry {
            switch self {
            case .imported(let entry), .duplicate(let entry), .conflict(let entry): entry
            }
        }
    }

    enum LibraryError: LocalizedError, Equatable {
        case invalidExport
        case hostedPage
        case missingDocument
        case trashedDocument
        case damagedArchive
        case invalidReadingPosition
        case invalidDestination

        var errorDescription: String? {
            switch self {
            case .invalidExport: "Choose a complete TextFold HTML export from Files."
            case .hostedPage: "Save a standalone HTML export in TextFold, then import that file."
            case .missingDocument: "This document is missing. Import its HTML export again."
            case .trashedDocument: "Restore this document from Trash to open it."
            case .damagedArchive: "A local document could not be read. Import its saved HTML export into a working library."
            case .invalidReadingPosition: "This reading position could not be saved. Reopen the document and try again."
            case .invalidDestination: "Choose a location outside the TextFold library to save the export."
            }
        }
    }

    private struct Record: Codable {
        var entry: Entry
        let digest: String
    }

    private struct PaperMetadata: Decodable {
        struct Source: Decodable { let kind: String? }
        let id: String
        let title: String
        let name: String?
        let authors: [String]?
        let lang: String?
        let source: Source?
    }

    private struct ExportPayload: Decodable {
        let meta: PaperMetadata
        let app: Bool?

        private enum CodingKeys: String, CodingKey { case meta, app, units, atoms, chunks, blocks }
        private enum ReaderKey: CodingKey {}

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            meta = try values.decode(PaperMetadata.self, forKey: .meta)
            app = try values.decodeIfPresent(Bool.self, forKey: .app)
            _ = try values.nestedContainer(keyedBy: ReaderKey.self, forKey: .units)
            _ = try values.nestedContainer(keyedBy: ReaderKey.self, forKey: .atoms)
            _ = try values.nestedUnkeyedContainer(forKey: .chunks)
            _ = try values.nestedUnkeyedContainer(forKey: .blocks)
        }
    }

    private static let lock = NSLock()
    private static let stagingPrefix = ".import-"
    let rootURL: URL

    init(rootURL: URL) throws {
        let canonicalURL = rootURL.standardizedFileURL.resolvingSymlinksInPath()
        self.rootURL = canonicalURL
        try Self.lock.withLock {
            let files = FileManager.default
            try files.createDirectory(at: canonicalURL, withIntermediateDirectories: true)
            for child in try files.contentsOfDirectory(at: canonicalURL, includingPropertiesForKeys: nil) {
                let name = child.lastPathComponent
                if name.hasPrefix(Self.stagingPrefix), UUID(uuidString: String(name.dropFirst(Self.stagingPrefix.count))) != nil {
                    try? files.removeItem(at: child)
                }
            }
        }
    }

    static func applicationSupport() throws -> WebLibraryStore {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        return try WebLibraryStore(rootURL: support.appendingPathComponent("TextFold Web Library", isDirectory: true))
    }

    func entries(inTrash: Bool = false) throws -> [Entry] {
        try Self.lock.withLock {
            try records().map(\.entry).filter { ($0.trashedAt != nil) == inTrash }.sorted {
                if $0.addedAt != $1.addedAt { return $0.addedAt > $1.addedAt }
                return $0.id.uuidString < $1.id.uuidString
            }
        }
    }

    /// Read a Files picker URL or a bundled example. Identical bytes return the existing entry, including in Trash.
    func importHTML(from url: URL, isExample: Bool = false) throws -> ImportResult {
        guard url.isFileURL else { throw LibraryError.invalidExport }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let bytes = try Self.readImport(at: url)
        let metadata = try Self.metadata(in: bytes)
        let digest = SHA256.hash(data: bytes).description

        return try Self.lock.withLock {
            let existing = try records()
            if let match = existing.first(where: { $0.digest == digest }) {
                return .duplicate(match.entry)
            }

            let entry = Entry(id: UUID(), documentID: metadata.id, originalTitle: metadata.title,
                              authors: metadata.authors ?? [], language: metadata.lang, sourceKind: metadata.source?.kind,
                              originalFilename: url.lastPathComponent, addedAt: Date(), isExample: isExample,
                              customTitle: metadata.name.flatMap(Self.nonblank))
            let record = Record(entry: entry, digest: digest)
            try install(bytes, record: record)

            // Both exports stay addressable by their local IDs even when the source ID is shared.
            if existing.contains(where: { $0.entry.documentID == entry.documentID }) { return .conflict(entry) }
            return .imported(entry)
        }
    }

    /// Raw export for the reader to extract its payload. Run the bundled reader's scripts in WKWebView.
    func documentURL(for id: UUID) throws -> URL {
        try Self.lock.withLock {
            _ = try record(for: id)
            return htmlURL(in: directory(for: id))
        }
    }

    func exportHTML(for id: UUID, to destination: URL) throws {
        guard destination.isFileURL else { throw LibraryError.invalidDestination }
        let accessing = destination.startAccessingSecurityScopedResource()
        defer { if accessing { destination.stopAccessingSecurityScopedResource() } }
        let canonicalDestination = destination.standardizedFileURL.resolvingSymlinksInPath()
        guard !canonicalDestination.pathComponents.starts(with: rootURL.pathComponents) else {
            throw LibraryError.invalidDestination
        }
        try Data(contentsOf: documentURL(for: id)).write(to: destination, options: .atomic)
    }

    @discardableResult
    func rename(_ id: UUID, to title: String?) throws -> Entry {
        try update(id) { $0.customTitle = title.flatMap(Self.nonblank) }
    }

    @discardableResult
    func trash(_ id: UUID) throws -> Entry {
        try update(id) { if $0.trashedAt == nil { $0.trashedAt = Date() } }
    }

    @discardableResult
    func restore(_ id: UUID) throws -> Entry {
        try update(id) { $0.trashedAt = nil }
    }

    @discardableResult
    func markOpened(_ id: UUID) throws -> Entry {
        try update(id) {
            guard $0.trashedAt == nil else { throw LibraryError.trashedDocument }
            $0.lastOpenedAt = Date()
        }
    }

    @discardableResult
    func saveReadingPosition(_ position: ReadingPosition?, for id: UUID) throws -> Entry {
        if let position {
            guard Self.nonblank(position.unitID) != nil, (0...4).contains(position.level), position.offset.isFinite else {
                throw LibraryError.invalidReadingPosition
            }
        }
        return try update(id) { $0.readingPosition = position }
    }

    private static func readImport(at url: URL) throws -> Data {
        var coordinationError: NSError?
        var result: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { file in
            result = Result { try Data(contentsOf: file) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw LibraryError.invalidExport }
        return try result.get()
    }

    private static func metadata(in bytes: Data) throws -> PaperMetadata {
        let marker = #"(?i)<script(?=\s)(?=[^>]*\s+id\s*=\s*["']paper-data["'](?=\s|>))(?=[^>]*\s+type\s*=\s*["']application/json["'](?=\s|>))[^>]*>"#
        guard let html = String(data: bytes, encoding: .utf8),
              html.first(where: { !$0.isWhitespace }) == "<",
              let last = html.lastIndex(where: { !$0.isWhitespace }),
              html[...last].suffix(7).lowercased() == "</html>",
              let start = html.range(of: marker, options: .regularExpression),
              let end = html.range(of: "</script>", options: .caseInsensitive, range: start.upperBound..<html.endIndex),
              let payload = try? JSONDecoder().decode(ExportPayload.self, from: Data(html[start.upperBound..<end.lowerBound].utf8)),
              nonblank(payload.meta.id) != nil, nonblank(payload.meta.title) != nil else {
            throw LibraryError.invalidExport
        }
        guard payload.app != true else { throw LibraryError.hostedPage }
        return payload.meta
    }

    private static func nonblank(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func directory(for id: UUID) -> URL {
        rootURL.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func htmlURL(in directory: URL) -> URL {
        directory.appendingPathComponent("document.html")
    }

    private func metadataURL(in directory: URL) -> URL {
        directory.appendingPathComponent("metadata.json")
    }

    private func records() throws -> [Record] {
        try FileManager.default.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .compactMap { UUID(uuidString: $0.lastPathComponent) }
            .map { try record(for: $0) }
    }

    private func record(for id: UUID) throws -> Record {
        let files = FileManager.default
        let directory = directory(for: id)
        guard files.fileExists(atPath: directory.path) else { throw LibraryError.missingDocument }
        guard files.fileExists(atPath: htmlURL(in: directory).path),
              let bytes = try? Data(contentsOf: metadataURL(in: directory)),
              let record = try? JSONDecoder().decode(Record.self, from: bytes),
              record.entry.id == id else { throw LibraryError.damagedArchive }
        return record
    }

    private func install(_ bytes: Data, record: Record) throws {
        let files = FileManager.default
        let staging = rootURL.appendingPathComponent(Self.stagingPrefix + record.entry.id.uuidString, isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }
        try bytes.write(to: htmlURL(in: staging))
        try JSONEncoder().encode(record).write(to: metadataURL(in: staging))
        // Publishing the directory makes the HTML and metadata visible together.
        try files.moveItem(at: staging, to: directory(for: record.entry.id))
    }

    private func update(_ id: UUID, _ edit: (inout Entry) throws -> Void) throws -> Entry {
        try Self.lock.withLock {
            var record = try self.record(for: id)
            let previous = record.entry
            try edit(&record.entry)
            if record.entry != previous {
                try JSONEncoder().encode(record).write(to: metadataURL(in: directory(for: id)), options: .atomic)
            }
            return record.entry
        }
    }
}
