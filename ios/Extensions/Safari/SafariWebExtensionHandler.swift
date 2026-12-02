import Foundation
import SafariServices

final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let response = NSExtensionItem()
        response.userInfo = [SFExtensionMessageKey: reply(to: context.inputItems.first)]
        context.completeRequest(returningItems: [response], completionHandler: nil)
    }

    private func reply(to input: Any?) -> [String: Any] {
        do {
            guard let item = input as? NSExtensionItem,
                  let message = item.userInfo?[SFExtensionMessageKey] as? [String: Any],
                  let capture = message["capture"] as? String else {
                throw SharedImportError.malformed
            }
            guard capture.utf8.count <= SharedImport.maxSnapshotBytes else { throw SharedImportError.tooLarge }
            let request = try SharedImport.decode(Data(capture.utf8))
            guard case .snapshot = request.payload else { throw SharedImportError.malformed }
            guard let inbox = SharedInbox.configured() else { throw SharedImportError.noGroup }
            return ["ok": true, "alreadyQueued": try inbox.enqueue(request) == .alreadyQueued]
        } catch let error as SharedImportError {
            let code: String
            switch error {
            case .noGroup: code = "no-group"
            case .tooLarge: code = "too-large"
            case .unsupportedVersion: code = "unsupported-version"
            default: code = "invalid-snapshot"
            }
            return ["ok": false, "error": code]
        } catch {
            return ["ok": false, "error": "write-failed"]
        }
    }
}
