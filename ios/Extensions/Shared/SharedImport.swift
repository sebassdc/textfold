import CryptoKit
import Foundation

enum SharedImportError: LocalizedError, Equatable {
    case malformed, unsupportedVersion, unsupportedFile, tooLarge, noGroup, busy

    var errorDescription: String? {
        switch self {
        case .malformed: "TextFold couldn’t read this share. Try sharing it again."
        case .unsupportedVersion: "Update TextFold to open this transfer file."
        case .unsupportedFile: "Share a supported document, an HTTP or HTTPS link, or selected text."
        case .tooLarge: "This share is too large. Choose a smaller document or a shorter selection."
        case .noGroup: "The shared inbox is unavailable. Save a transfer file and import it in TextFold."
        case .busy: "TextFold is already importing. Try again when it finishes."
        }
    }
}

struct SharedImport: Sendable {
    struct Snapshot: Codable, Sendable {
        struct Reading: Codable, Sendable {
            let html: String
            let title: String?
            let author: String?
            let published: String?
            let site: String?
            let words: Int?
        }

        struct Readings: Codable, Sendable {
            var defuddle: Reading?
            var readability: Reading?
            let notes: Int?
            let formulas: Int?
            let errors: [String]?
        }

        var format = "textfold/snapshot"
        var version = 1
        var url: String
        let title: String?
        let html: String
        var read: Readings?
        let taken: String?
        let how: String?
    }

    enum Payload: Sendable {
        case snapshot(Snapshot)
        case link(URL)
        case text(String)
        case file(name: String, data: Data)
    }

    private struct Share: Codable {
        enum Kind: String, Codable { case link, text, file }

        var format = "textfold/share"
        var version = 1
        let kind: Kind
        var url: String?
        var text: String?
        var name: String?
        var data: Data?
    }

    private struct Header: Decodable {
        let format: String
        let version: Int
    }

    static let maxSnapshotBytes = 8 * 1024 * 1024
    static let maxFileBytes = 8 * 1024 * 1024
    static let maxTextBytes = 1024 * 1024
    static let maxTransferBytes = 12 * 1024 * 1024
    static let transferSuffix = ".textfold-share.json"

    // Original inputs the app or its preparation service can handle.
    static let fileExtensions: Set<String> = [
        "textfold", "pdf", "md", "markdown", "mdown", "txt", "html", "htm", "shtml", "xhtml", "mht", "mhtml",
        "doc", "docx", "rtf", "ppt", "pptx", "xls", "xlsx", "odt", "ods", "odp",
        "epub", "csv", "tsv", "ofd", "png", "jpg", "jpeg", "heic", "heif", "gif", "bmp", "tiff", "tif", "webp", "jp2"
    ]

    let payload: Payload
    let id: String

    init(_ payload: Payload) throws {
        var hash = SHA256()
        switch payload {
        case .snapshot(var snapshot):
            guard snapshot.format == "textfold/snapshot" else { throw SharedImportError.malformed }
            guard snapshot.version == 1 else { throw SharedImportError.unsupportedVersion }
            snapshot.url = try Self.webURL(snapshot.url).absoluteString
            guard snapshot.html.utf8.count <= Self.maxSnapshotBytes else { throw SharedImportError.tooLarge }
            guard !snapshot.html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SharedImportError.malformed
            }
            if snapshot.read?.defuddle?.html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
                snapshot.read?.defuddle = nil
            }
            if snapshot.read?.readability?.html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
                snapshot.read?.readability = nil
            }
            self.payload = .snapshot(snapshot)
            hash.update(data: Data("snapshot\0\(snapshot.url)\0".utf8))
            hash.update(data: Data(snapshot.html.utf8))
        case .link(let url):
            let url = try Self.webURL(url.absoluteString)
            self.payload = .link(url)
            hash.update(data: Data("link\0\(url.absoluteString)".utf8))
        case .text(let text):
            guard text.utf8.count <= Self.maxTextBytes else { throw SharedImportError.tooLarge }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SharedImportError.malformed
            }
            self.payload = .text(text)
            hash.update(data: Data("text\0".utf8))
            hash.update(data: Data(text.utf8))
        case .file(let name, let data):
            guard data.count <= Self.maxFileBytes else { throw SharedImportError.tooLarge }
            guard !data.isEmpty, Self.isSupportedFilename(name) else { throw SharedImportError.unsupportedFile }
            self.payload = .file(name: name, data: data)
            let suffix = (name as NSString).pathExtension.lowercased()
            hash.update(data: Data("file\0\(suffix)\0".utf8))
            hash.update(data: data)
        }
        id = hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func isSupportedFilename(_ name: String) -> Bool {
        name.utf8.count <= 255 && !name.contains("/") && !name.contains("\\") &&
            name.rangeOfCharacter(from: .controlCharacters) == nil &&
            fileExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    private static func webURL(_ raw: String) throws -> URL {
        guard raw.utf8.count <= 8192,
              raw.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              var parts = URLComponents(string: raw),
              let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil else { throw SharedImportError.malformed }
        parts.scheme = scheme
        parts.host = host
        parts.fragment = nil
        if parts.port == (scheme == "https" ? 443 : 80) { parts.port = nil }
        if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
        guard let url = parts.url else { throw SharedImportError.malformed }
        return url
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let bytes: Data
        let limit: Int
        switch payload {
        case .snapshot(let snapshot):
            bytes = try encoder.encode(snapshot)
            limit = Self.maxSnapshotBytes
        case .link(let url):
            bytes = try encoder.encode(Share(kind: .link, url: url.absoluteString))
            limit = Self.maxTransferBytes
        case .text(let text):
            bytes = try encoder.encode(Share(kind: .text, text: text))
            limit = Self.maxTransferBytes
        case .file(let name, let data):
            bytes = try encoder.encode(Share(kind: .file, name: name, data: data))
            limit = Self.maxTransferBytes
        }
        guard bytes.count <= limit else { throw SharedImportError.tooLarge }
        return bytes
    }

    static func decode(_ bytes: Data) throws -> Self {
        guard bytes.count <= maxTransferBytes else { throw SharedImportError.tooLarge }
        let decoder = JSONDecoder()
        do {
            let header = try decoder.decode(Header.self, from: bytes)
            guard header.format == "textfold/snapshot" || header.format == "textfold/share" else {
                throw SharedImportError.malformed
            }
            guard header.version == 1 else { throw SharedImportError.unsupportedVersion }
            if header.format == "textfold/snapshot" {
                guard bytes.count <= maxSnapshotBytes else { throw SharedImportError.tooLarge }
                return try Self(.snapshot(decoder.decode(Snapshot.self, from: bytes)))
            }
            let share = try decoder.decode(Share.self, from: bytes)
            switch share.kind {
            case .link:
                guard let url = share.url else { throw SharedImportError.malformed }
                return try Self(.link(webURL(url)))
            case .text:
                guard let text = share.text else { throw SharedImportError.malformed }
                return try Self(.text(text))
            case .file:
                guard let name = share.name, let data = share.data else { throw SharedImportError.malformed }
                return try Self(.file(name: name, data: data))
            }
        } catch is DecodingError {
            throw SharedImportError.malformed
        }
    }

    static func readFile(_ url: URL, limit: Int) throws -> Data {
        // Reject aliases, directories and non-regular files before reading their contents.
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw SharedImportError.malformed }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw SharedImportError.malformed
        }
        guard info.st_size <= limit else { throw SharedImportError.tooLarge }
        var data = Data()
        while let chunk = try handle.read(upToCount: min(64 * 1024, limit - data.count + 1)), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= limit else { throw SharedImportError.tooLarge }
        }
        return data
    }
}
