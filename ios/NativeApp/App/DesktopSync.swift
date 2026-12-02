import CryptoKit
import Foundation
import Security
import SwiftUI

struct DesktopSyncError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private struct DesktopPeer: Codable {
    let url: URL
    let pin: String
    let token: String

    static let key: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "app.textfold.native.sync",
        kSecAttrAccount as String: "desktop"
    ]

    static func read() throws -> Self? {
        var query = key
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw DesktopSyncError("Unlock the iPhone to use the saved desktop connection.")
        }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    func save() throws {
        let fields: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: try JSONEncoder().encode(self)
        ]
        var status = SecItemUpdate(Self.key as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(Self.key.merging(fields) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw DesktopSyncError("Unable to save the pairing in Keychain.") }
    }
}

private final class PinnedDesktop: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    let pin: String
    init(pin: String) { self.pin = pin }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first,
              SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map({ String(format: "%02x", $0) }).joined() == pin
        else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor final class DesktopSync: ObservableObject {
    @Published private(set) var paired = false
    @Published private(set) var busy = false
    @Published var status = ""

    init() {
        do { paired = try DesktopPeer.read() != nil }
        catch { status = error.localizedDescription }
    }

    private func session(_ pin: String) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.urlCache = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: PinnedDesktop(pin: pin), delegateQueue: nil)
    }

    private func check(_ response: URLResponse) throws {
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300: return
        case 409: throw DesktopSyncError("Conflicting edits. Your iPhone copy is saved. Review both versions before merging.")
        case 401, 403: throw DesktopSyncError("Pair again using a fresh code from the desktop.")
        default: throw DesktopSyncError("Desktop sync failed. Check that TextFold is open and both devices are on the same Wi-Fi.")
        }
    }

    func pair(_ raw: String) async throws {
        struct Code: Decodable { let v: Int; let url: URL; let pin: String; let ticket: String }
        struct Reply: Decodable { let token: String }
        guard let code = try? JSONDecoder().decode(Code.self, from: Data(raw.utf8)), code.v == 1,
              code.url.scheme == "https", code.url.host != nil, code.url.user == nil, code.url.password == nil,
              ["", "/"].contains(code.url.path), code.url.query == nil, code.url.fragment == nil,
              code.pin.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil, !code.ticket.isEmpty
        else { throw DesktopSyncError("Scan the pairing code shown by TextFold on your desktop.") }
        let client = session(code.pin)
        defer { client.invalidateAndCancel() }
        var request = URLRequest(url: code.url.appending(path: "v1/pair"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["ticket": code.ticket, "name": "TextFold iPhone"])
        let (data, response) = try await client.data(for: request)
        try check(response)
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard !reply.token.isEmpty else { throw DesktopSyncError("Desktop returned an empty pairing credential.") }
        try DesktopPeer(url: code.url, pin: code.pin, token: reply.token).save()
        paired = true
        status = "Connected to desktop."
    }

    func sync(_ library: NativeLibrary) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            guard let peer = try DesktopPeer.read() else { return }
            let client = session(peer.pin)
            defer { client.invalidateAndCancel() }
            func request(_ path: [String]) -> URLRequest {
                var result = URLRequest(url: path.reduce(peer.url) { $0.appending(component: $1) })
                result.setValue("Bearer " + peer.token, forHTTPHeaderField: "Authorization")
                return result
            }
            struct Listing: Decodable {
                struct Item: Decodable { let id: String; let revision: String }
                let documents: [Item]
            }
            let base = ["v1", "documents"]
            let (data, response) = try await client.data(for: request(base))
            try check(response)
            let items = try JSONDecoder().decode(Listing.self, from: data).documents
            var failures: [String] = []
            let removed = Set(try await library.entries(inTrash: true).filter { $0.syncDesktop == peer.pin }.map(\.documentID))
            for item in items where !removed.contains(item.id) {
                do {
                    guard !item.id.isEmpty, ![".", ".."].contains(item.id), !item.id.contains("/") else {
                        throw DesktopSyncError("Desktop sent an invalid document ID.")
                    }
                    let path = base + [item.id]
                    func refresh(acknowledging edits: Data? = nil) async throws {
                        let (zip, reply) = try await client.download(for: request(path + ["bundle"]))
                        defer { try? FileManager.default.removeItem(at: zip) }
                        try check(reply)
                        try await library.syncImport(desktop: peer.pin, document: item.id, zip: zip, acknowledgedEdits: edits)
                    }
                    let local = try await library.syncRevision(desktop: peer.pin, document: item.id)
                    if local != item.revision { try await refresh() }
                    for attempt in 0..<2 {
                        guard let edits = try await library.syncEdits(desktop: peer.pin, document: item.id) else { break }
                        var post = request(path + ["edits"])
                        post.httpMethod = "POST"
                        post.httpBody = edits
                        post.setValue("application/json", forHTTPHeaderField: "Content-Type")
                        let (_, reply) = try await client.data(for: post)
                        if (reply as? HTTPURLResponse)?.statusCode == 409, attempt == 0 {
                            try await refresh()
                            continue
                        }
                        try check(reply)
                        try await refresh(acknowledging: edits)
                        break
                    }
                } catch { failures.append("\(item.id): \(error.localizedDescription)") }
            }
            status = failures.isEmpty ? "Synced \(items.filter { !removed.contains($0.id) }.count) shared documents." : failures.joined(separator: "\n")
        } catch { status = "Sync paused. \(error.localizedDescription)" }
    }
}
