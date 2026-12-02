import CryptoKit
import Foundation
import Observation
import TextFoldImport
import TextFoldSourcesImport
import TextFoldTransfer
import TextFoldZotero

@MainActor @Observable
final class LibraryModel {
    typealias Entry = WebLibraryStore.Entry
    private(set) var entries: [Entry] = []
    private(set) var trash: [Entry] = []
    private(set) var library: WebLibraryStore?
    private(set) var resources: ReaderResources?
    private var shared: SharedImportService?
    var failure: String?
    var notice: String?
    var isImporting = false

    func start(rootURL: URL? = nil) {
        guard library == nil else { return }
        do {
            let library = try rootURL.map(WebLibraryStore.init(rootURL:)) ?? WebLibraryStore.applicationSupport()
            let resources = try ReaderResources()
            if try (library.entries() + library.entries(inTrash: true)).allSatisfy({ !$0.isExample }) {
                _ = try library.importHTML(from: resources.example, isExample: true)
            }
            self.library = library
            self.resources = resources
            shared = SharedImportService(receipts: library.rootURL.appendingPathComponent(".share-receipts"))
            try refresh()
        } catch { failure = error.localizedDescription }
    }

    func receiveShared() async {
        guard let shared, let library, !isImporting else { return }
        do {
            let report = try await shared.drain { item in
                _ = try await Self.importShared(item, library: library)
            }
            if report.imported > 0 { notice = "Imported \(report.imported) shared items." }
            if let failed = report.failures.first { failure = failed.message }
            try refresh()
        } catch SharedImportError.busy {
            return
        } catch { failure = error.localizedDescription }
    }

    func importFiles(_ urls: [URL]) async -> Entry? {
        guard let library, !isImporting else { return nil }
        isImporting = true
        defer { isImporting = false }
        var imported: [Entry] = []
        var errors: [String] = []
        for url in urls {
            do {
                if url.hasDirectoryPath || (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    let results = try await Task.detached(priority: .userInitiated) {
                        try Self.importFolder(url, library: library)
                    }.value
                    imported.append(contentsOf: results)
                    notice = "Imported \(results.count) bundled documents."
                } else if url.lastPathComponent.hasSuffix(SharedImport.transferSuffix) {
                    guard let shared else { throw ReaderError.unsupportedFile }
                    _ = try await shared.importTransferFile(url) { item in
                        _ = try await Self.importShared(item, library: library)
                    }
                    notice = "Transfer processed."
                } else {
                    let result = try await Task.detached(priority: .userInitiated) {
                        try Self.importFile(url, library: library)
                    }.value
                    imported.append(result.entry)
                    switch result {
                    case .conflict: notice = "Saved a separate version of this document."
                    case .duplicate where result.entry.trashedAt != nil:
                        notice = "This document is in Recently Deleted."
                    case .duplicate: notice = "This document is already in your library."
                    case .imported: break
                    }
                }
            } catch { errors.append("\(url.lastPathComponent)\n\(error.localizedDescription)") }
        }
        do { try refresh() } catch { errors.append(error.localizedDescription) }
        if !errors.isEmpty { failure = errors.joined(separator: "\n\n") }
        return errors.isEmpty && imported.count == 1 ? imported.first : nil
    }

    func importText(_ string: String, isLink: Bool) async throws -> Entry {
        guard let library, !isImporting else { throw ReaderError.importBusy }
        isImporting = true
        defer { isImporting = false }
        let result = if isLink {
            try await Self.importSource(string, library: library)
        } else {
            try await Self.importShared(SharedImport(.text(string)), library: library)
        }
        try refresh()
        return result.entry
    }

    func importZotero(_ source: ZoteroImportSource) async throws -> Entry {
        guard let library, !isImporting else { throw ReaderError.importBusy }
        isImporting = true
        defer { isImporting = false }
        let result: WebLibraryStore.ImportResult
        switch source {
        case .link(let url, let reference):
            result = try await Self.importSource(url.absoluteString, zotero: reference, library: library)
        case .file(let url, let fileName, let reference):
            let task = Task.detached(priority: .userInitiated) {
                try Self.importFile(url, name: fileName, zotero: reference, library: library)
            }
            result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        }
        try refresh()
        return result.entry
    }

    func rename(_ entry: Entry, to title: String) {
        update { _ = try library?.rename(entry.id, to: title) }
    }

    func delete(_ entry: Entry) {
        update { _ = try library?.trash(entry.id) }
    }

    func restore(_ entry: Entry) {
        update { _ = try library?.restore(entry.id) }
    }

    func entry(id: UUID) -> Entry? { entries.first { $0.id == id } }

    private func refresh() throws {
        entries = try library?.entries() ?? []
        trash = try library?.entries(inTrash: true) ?? []
    }

    private func update(_ operation: () throws -> Void) {
        do { try operation(); try refresh() }
        catch { failure = error.localizedDescription }
    }

    nonisolated private static func importFolder(_ url: URL, library: WebLibraryStore) throws -> [Entry] {
        let cache = library.rootURL.appendingPathComponent(".bundles", isDirectory: true)
        let folder = cache.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: cache, withIntermediateDirectories: true)
        let bundle = try TransferBundle.copyFromFiles(url, to: folder)
        defer { try? manager.removeItem(at: folder) }
        let saved = cache.appendingPathComponent(bundle.id, isDirectory: true)
        if !manager.fileExists(atPath: saved.path) {
            do { try manager.moveItem(at: folder, to: saved) }
            catch {
                guard manager.fileExists(atPath: saved.path) else { throw error }
            }
        }
        let verified = try TransferBundle.open(at: saved)
        return try verified.documents.map { source in
            let result = try library.importHTML(from: verified.readerURL(for: source.id))
            let originals = source.originalPaths.sorted { $0.lowercased().hasSuffix(".pdf") && !$1.lowercased().hasSuffix(".pdf") }
            if let path = originals.first {
                let original = try verified.fileURL(path, for: source.id)
                try retain(Data(contentsOf: original), named: original.lastPathComponent,
                           id: result.entry.id, library: library)
            }
            return result.entry
        }
    }

    nonisolated private static func importFile(_ url: URL, name: String? = nil, zotero: ZoteroReference? = nil,
                                               library: WebLibraryStore) throws -> WebLibraryStore.ImportResult {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var readError: NSError?
        var read: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &readError) { temporary in
            read = Result { try readInput(temporary) }
        }
        if let readError { throw readError }
        guard let data = try read?.get() else { throw ReaderError.unsupportedFile }
        let metadata = ImportMetadata(zotero: zotero.map(ImportMetadata.Zotero.init))
        return try importData(data, filename: name ?? url.lastPathComponent, origin: zotero?.sourceURL,
                              title: zotero?.title, metadata: metadata, library: library)
    }

    nonisolated private static func importShared(_ item: SharedImport, library: WebLibraryStore) async throws -> WebLibraryStore.ImportResult {
        let data: Data
        let name: String
        let origin: URL?
        switch item.payload {
        case .file(let filename, let bytes):
            (data, name, origin) = (bytes, filename, nil)
        case .text(let text):
            (data, name, origin) = (Data(text.utf8), "Shared text.txt", nil)
        case .snapshot(let snapshot):
            let extracted = snapshot.read?.defuddle?.html ?? snapshot.read?.readability?.html ?? snapshot.html
            (data, name, origin) = (Data(extracted.utf8), (snapshot.title ?? "Safari capture") + ".html", URL(string: snapshot.url))
        case .link(let url):
            return try await importSource(url.absoluteString, library: library)
        }
        let task = Task.detached(priority: .userInitiated) {
            try importData(data, filename: name, origin: origin, library: library)
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    nonisolated private static func importData(
        _ bytes: Data, filename: String, origin: URL? = nil, title: String? = nil,
        metadata: ImportMetadata = .init(), library: WebLibraryStore) throws -> WebLibraryStore.ImportResult {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Task.checkCancellation()
        let ext = URL(fileURLWithPath: filename).pathExtension.lowercased()
        let stem = safeFilename((filename as NSString).deletingPathExtension)
        let basename = ext.isEmpty ? stem : stem + "." + safeFilename(ext)
        if ["html", "htm", "xhtml"].contains(ext), let text = String(data: bytes, encoding: .utf8),
           var page = try? ReaderPage(html: text) {
            let source = folder.appendingPathComponent(basename)
            if metadata.zotero != nil {
                try metadata.decorate(&page, title: nil)
                try page.archive().write(to: source, options: .atomic)
            } else {
                try bytes.write(to: source, options: .atomic)
            }
            try Task.checkCancellation()
            let result = try library.importHTML(from: source)
            if let pdf = page.payload["pdf"] as? String, let original = Data(base64Encoded: pdf),
               original.starts(with: Data("%PDF".utf8)) {
                try retain(original, named: "Original.pdf", id: result.entry.id, library: library)
            }
            return result
        }
        let document = try TextFoldImporter.importData(bytes, fileName: basename, sourceURL: origin,
                                                       language: metadata.provenance?.language)
        var page = ReaderPage(payload: try document.assembled)
        try metadata.decorate(&page, title: title)
        let envelope = folder.appendingPathComponent(basename + ".html")
        try page.archive().write(to: envelope, options: .atomic)
        try Task.checkCancellation()
        let result = try library.importHTML(from: envelope)
        try retain(document.original, named: basename, id: result.entry.id, library: library)
        return result
    }

    nonisolated private static func retain(_ data: Data, named name: String, id: UUID,
                                            library: WebLibraryStore) throws {
        let directory = ReaderStorage.directory(root: library.rootURL, id: id).appendingPathComponent("original")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent(name), options: .atomic)
    }

    nonisolated static func safeFilename(_ name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/\\:\u{0}").union(.controlCharacters))
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty || cleaned == "." || cleaned == ".." ? "Document" : String(cleaned.prefix(120))
    }

    nonisolated private static func readInput(_ url: URL) throws -> Data {
        try SharedImport.readFile(url, limit: 100 * 1024 * 1024)
    }

    nonisolated private static func importSource(
        _ input: String, zotero: ZoteroReference? = nil, library: WebLibraryStore
    ) async throws -> WebLibraryStore.ImportResult {
        let source = try await SourceImporter().fetch(input)
        let metadata = ImportMetadata(
            inputURL: source.inputURL, coverage: source.coverage, provenance: source.provenance,
            pdfURL: source.pdfURL, bibliography: source.bibliography, figures: source.figures,
            zotero: zotero.map(ImportMetadata.Zotero.init)
        )
        let bytes: Data
        let ext: String
        if source.coverage == .pdfOnly {
            guard let url = source.pdfURL else { throw SourceImportError.noFullText(source.inputURL) }
            bytes = try await fetchPDF(url)
            ext = "pdf"
        } else {
            bytes = Data(source.content.utf8)
            ext = source.format == .markdown ? "md" : "txt"
        }
        let task = Task.detached(priority: .userInitiated) {
            try importData(bytes, filename: source.title + "." + ext, origin: source.provenance.linkBaseURL,
                           title: source.title, metadata: metadata, library: library)
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    nonisolated private static func fetchPDF(_ url: URL) async throws -> Data {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil,
              url.user == nil, url.password == nil else { throw ReaderError.invalidLink }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 60
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, let final = http.url,
              ["http", "https"].contains(final.scheme?.lowercased() ?? ""), final.user == nil, final.password == nil
        else { throw SourceImportError.invalidResponse(url) }
        guard (200..<300).contains(http.statusCode) else { throw SourceImportError.httpStatus(http.statusCode, final) }
        let limit = 50 * 1024 * 1024
        guard response.expectedContentLength <= limit
        else { throw SourceImportError.responseTooLarge(final, limit: limit) }
        var data = Data()
        for try await byte in stream {
            guard data.count < limit else { throw SourceImportError.responseTooLarge(final, limit: limit) }
            data.append(byte)
        }
        guard data.starts(with: Data("%PDF".utf8)) else { throw SourceImportError.unsupportedContent(final) }
        return data
    }
}

private struct ImportMetadata: Encodable, Sendable {
    var inputURL: URL?
    var coverage: SourceDocument.Coverage?
    var provenance: SourceProvenance?
    var pdfURL: URL?
    var bibliography: [TextFoldSourcesImport.SourceCitation]?
    var figures: [SourceFigure]?
    var zotero: Zotero?

    struct Zotero: Encodable, Sendable {
        let libraryID: String
        let itemKey: String
        let attachmentKey: String?
        let title: String
        let citekey: String?
        let sourceURL: URL?

        init(_ value: ZoteroReference) {
            libraryID = value.libraryID
            itemKey = value.itemKey
            attachmentKey = value.attachmentKey
            title = value.title
            citekey = value.citekey
            sourceURL = value.sourceURL
        }
    }

    func decorate(_ page: inout ReaderPage, title: String?) throws {
        guard provenance != nil || zotero != nil, var meta = page.payload["meta"] as? [String: Any] else { return }
        if let title, !title.isEmpty { meta["title"] = title }
        if let provenance {
            meta["html_url"] = provenance.pageURL.absoluteString
            if let inputURL {
                meta["abs_url"] = inputURL.absoluteString
                let digest = SHA256.hash(data: Data(inputURL.absoluteString.utf8))
                meta["id"] = "source-" + digest.prefix(12).map { String(format: "%02x", $0) }.joined()
            }
            if !provenance.authors.isEmpty { meta["authors"] = provenance.authors }
            if let license = provenance.licenseURL { meta["license"] = license.absoluteString }
            if let date = provenance.publicationDate { meta["date"] = date }
            let kind = provenance.kind == .pmc ? "europepmc" : provenance.kind.rawValue
            meta["source"] = ["kind": kind, "name": provenance.identifier ?? provenance.pageURL.host ?? kind]
        }
        page.payload["meta"] = meta
        page.payload["mobileImport"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(self))
    }
}
