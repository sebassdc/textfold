import Foundation
import Observation
import TextFoldImport
import TextFoldTransfer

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

    func start() {
        guard library == nil else { return }
        do {
            let library = try WebLibraryStore.applicationSupport()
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

    func importText(_ string: String, isLink: Bool) async -> Entry? {
        guard let library, !isImporting else { return nil }
        isImporting = true
        defer { isImporting = false }
        do {
            let payload: SharedImport.Payload
            if isLink {
                guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
                      url.scheme?.lowercased() == "https" else { throw ReaderError.invalidLink }
                payload = .link(url)
            } else {
                payload = .text(string)
            }
            let result = try await Self.importShared(SharedImport(payload), library: library)
            try refresh()
            return result.entry
        } catch {
            failure = error.localizedDescription
            return nil
        }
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

    nonisolated private static func importFile(_ url: URL, library: WebLibraryStore) throws -> WebLibraryStore.ImportResult {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var readError: NSError?
        var read: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &readError) { temporary in
            read = Result { try readInput(temporary) }
        }
        if let readError { throw readError }
        guard let data = try read?.get() else { throw ReaderError.unsupportedFile }
        return try importData(data, filename: url.lastPathComponent, library: library)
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
            data = try await fetchArticle(url)
            name = (url.host ?? "Web page") + ".html"
            origin = url
        }
        return try await Task.detached(priority: .userInitiated) {
            try importData(data, filename: name, origin: origin, library: library)
        }.value
    }

    nonisolated private static func importData(_ bytes: Data, filename: String, origin: URL? = nil,
                                               library: WebLibraryStore) throws -> WebLibraryStore.ImportResult {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let basename = safeFilename(filename)
        let ext = URL(fileURLWithPath: basename).pathExtension.lowercased()
        if ["html", "htm", "xhtml"].contains(ext), let text = String(data: bytes, encoding: .utf8),
           let page = try? ReaderPage(html: text) {
            let source = folder.appendingPathComponent(basename)
            try bytes.write(to: source, options: .atomic)
            let result = try library.importHTML(from: source)
            if let pdf = page.payload["pdf"] as? String, let original = Data(base64Encoded: pdf),
               original.starts(with: Data("%PDF".utf8)) {
                try retain(original, named: "Original.pdf", id: result.entry.id, library: library)
            }
            return result
        }
        let document = try TextFoldImporter.importData(bytes, fileName: basename, sourceURL: origin)
        let page = ReaderPage(payload: try document.assembled)
        let envelope = folder.appendingPathComponent(basename + ".html")
        try page.archive().write(to: envelope, options: .atomic)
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

    nonisolated private static func fetchArticle(_ url: URL) async throws -> Data {
        guard url.scheme?.lowercased() == "https", url.host != nil, url.user == nil, url.password == nil else {
            throw ReaderError.invalidLink
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 25
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (stream, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode), http.url?.scheme == "https",
              ["text/html", "application/xhtml+xml"].contains(http.mimeType ?? "") else {
            throw ReaderError.unsupportedFile
        }
        var data = Data()
        for try await byte in stream {
            guard data.count < SharedImport.maxSnapshotBytes else { throw SharedImportError.tooLarge }
            data.append(byte)
        }
        return data
    }
}
