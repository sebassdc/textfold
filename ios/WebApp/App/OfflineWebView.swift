import SwiftUI
import UIKit
import WebKit

@MainActor
final class OfflineReader: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply, WKURLSchemeHandler {
    static let scheme = "textfold-reader"

    let pageURL: URL
    private let html: Data
    private let mermaid: URL
    private let startup: String
    private let onMessage: (String, Any) throws -> Any?
    private let onAsk: (([String: Any]) async throws -> [String: Any])?
    private let onLink: (URL) -> Void
    private let onStatus: (ReaderStatus) -> Void
    private weak var webView: WKWebView?

    init(id: UUID, html: String, bridge: String, mermaid: URL, initialValues: [String: String],
         fragment: String, onMessage: @escaping (String, Any) throws -> Any?,
         onAsk: (([String: Any]) async throws -> [String: Any])? = nil,
         onLink: @escaping (URL) -> Void, onStatus: @escaping (ReaderStatus) -> Void) throws {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = "local"
        components.path = "/\(id.uuidString)/index.html"
        if !fragment.isEmpty { components.percentEncodedFragment = fragment }
        self.pageURL = components.url!
        self.html = Data(html.utf8)
        self.mermaid = mermaid
        self.startup = "{ const initialValues = \(try ReaderPage.json(initialValues));\n\(bridge)\n}"
        self.onMessage = onMessage
        self.onAsk = onAsk
        self.onLink = onLink
        self.onStatus = onStatus
    }

    func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(self, forURLScheme: Self.scheme)
        configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "textfold")
        configuration.userContentController.addUserScript(WKUserScript(
            source: startup, injectionTime: .atDocumentStart, forMainFrameOnly: true
        ))
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsLinkPreview = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.accessibilityIdentifier = "textfold.reader"
        webView = view
        view.load(URLRequest(url: pageURL))
        return view
    }

    func action(_ action: String) {
        webView?.evaluateJavaScript("window.__textfoldMobile?.\(action)()")
    }

    func note(id: String) {
        webView?.callAsyncJavaScript("window.__textfoldMobile?.openNote(id)",
                                      arguments: ["id": id], in: nil, in: .page, completionHandler: nil)
    }

    func updateContent(unitID: String, unit: [String: Any], language: String?, name: String?) async throws {
        guard let webView else { throw ReaderError.missingDocument }
        _ = try await webView.callAsyncJavaScript(
            "await window.__textfoldMobile.updateContent(id, unit, language, name)",
            arguments: ["id": unitID, "unit": unit, "language": language as Any? ?? NSNull(), "name": name as Any? ?? NSNull()],
            in: nil, contentWorld: .page
        )
    }

    func laptopNotes(_ enabled: Bool) {
        webView?.callAsyncJavaScript("window.__textfoldMobile.laptopNotes(enabled)",
                                     arguments: ["enabled": enabled], in: nil, in: .page, completionHandler: nil)
    }

    func editNote(id: String, text: String, completion: @escaping (Error?) -> Void) {
        guard let webView else { completion(ReaderError.missingDocument); return }
        webView.callAsyncJavaScript("await window.__textfoldMobile.editNote(id, text)",
                                    arguments: ["id": id, "text": text], in: nil, in: .page) { result in
            if case .failure(let error) = result { completion(error) }
            else { completion(nil) }
        }
    }

    func current() async throws -> WebLibraryStore.ReadingPosition? {
        guard let webView else { return nil }
        let value = try await webView.evaluateJavaScript("window.__textfoldMobile?.current()")
        guard let value = value as? [String: Any] else { return nil }
        return try Self.position(value)
    }

    func openBookmark(_ position: WebLibraryStore.ReadingPosition) async throws {
        guard let webView else { return }
        let bytes = try JSONEncoder().encode(position)
        let value = try JSONSerialization.jsonObject(with: bytes)
        _ = try await webView.callAsyncJavaScript(
            "return await window.__textfoldMobile.goBookmark(position)",
            arguments: ["position": value], in: nil, contentWorld: .page
        )
    }

    func pdf() throws -> Data {
        guard let formatter = webView?.viewPrintFormatter() else { throw ReaderError.invalidExport }
        let renderer = PDFRenderer()
        renderer.addPrintFormatter(formatter, startingAtPageAt: 0)
        let data = UIGraphicsPDFRenderer(bounds: renderer.paperRect).pdfData { context in
            renderer.prepare(forDrawingPages: NSRange(location: 0, length: renderer.numberOfPages))
            for index in 0..<renderer.numberOfPages {
                context.beginPage()
                renderer.drawPage(at: index, in: renderer.paperRect)
            }
        }
        guard !data.isEmpty else { throw ReaderError.invalidExport }
        return data
    }

    static func position(_ body: [String: Any]) throws -> WebLibraryStore.ReadingPosition {
        let data = try JSONSerialization.data(withJSONObject: body)
        return try JSONDecoder().decode(WebLibraryStore.ReadingPosition.self, from: data)
    }

    private func ownPage(_ url: URL) -> Bool {
        url.scheme == Self.scheme && url.host == "local" && url.path == pageURL.path &&
            url.user == nil && url.password == nil && url.port == nil && url.query == nil
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.resourceUnavailable))
            return
        }
        let content: Data
        let mimeType: String
        if ownPage(url) {
            content = html
            mimeType = "text/html"
        } else if url.scheme == Self.scheme, url.host == "local", url.user == nil, url.password == nil,
                  url.port == nil, url.query == nil, url.fragment == nil,
                  url.path == pageURL.deletingLastPathComponent().appendingPathComponent("mermaid.js").path,
                  let bytes = try? Data(contentsOf: mermaid) {
            content = bytes
            mimeType = "application/javascript"
        } else {
            urlSchemeTask.didFailWithError(URLError(.resourceUnavailable))
            return
        }
        let response = URLResponse(url: url, mimeType: mimeType, expectedContentLength: content.count, textEncodingName: "utf-8")
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(content)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        if navigationAction.targetFrame?.isMainFrame == true, ownPage(url) { return .allow }
        if navigationAction.navigationType == .linkActivated, navigationAction.sourceFrame.isMainFrame,
           let link = internalLink(url) {
            onLink(link)
            return .cancel
        }
        if navigationAction.navigationType == .linkActivated, navigationAction.sourceFrame.isMainFrame,
           let scheme = url.scheme?.lowercased(), ["http", "https", "mailto", "textfold"].contains(scheme) {
            onLink(url)
        }
        return .cancel
    }

    private func internalLink(_ url: URL) -> URL? {
        guard url.scheme == Self.scheme, url.host == "local", url.path.hasPrefix("/p/"),
              let original = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var target = URLComponents()
        target.scheme = "textfold"
        target.host = "open"
        var fragment = URLComponents()
        fragment.percentEncodedQuery = original.percentEncodedFragment
        target.queryItems = [URLQueryItem(name: "paper", value: String(url.path.dropFirst(3)))] +
            (original.queryItems ?? []) + (fragment.queryItems ?? [])
        guard let result = target.url, ReaderLink(url: result) != nil else { return nil }
        return result
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task {
            let ready = try? await webView.evaluateJavaScript("Boolean(window.__reader && window.__textfoldMobile)")
            if (ready as? Bool) == true {
                onStatus(.ready)
            } else {
                onStatus(.failed("The reader could not open this document. Try importing a fresh TextFold export."))
            }
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onStatus(.failed("The reader stopped. Reload to return to your last saved place."))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        let failure = error as NSError
        if failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled { return }
        onStatus(.failed("The reader could not open this saved document. Reload and try again."))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        self.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, let source = message.frameInfo.request.url, ownPage(source),
              let body = message.body as? [String: Any], let action = body["action"] as? String,
              let value = body["value"] else {
            replyHandler(nil, "Reader action is unavailable.")
            return
        }
        if action == "ask", let request = value as? [String: Any], let onAsk {
            Task {
                do { replyHandler(try await onAsk(request), nil) }
                catch { replyHandler(nil, error.localizedDescription) }
            }
            return
        }
        do { replyHandler(try onMessage(action, value), nil) }
        catch { replyHandler(nil, error.localizedDescription) }
    }
}

enum ReaderStatus: Equatable {
    case loading, ready, failed(String)
}

struct OfflineWebView: UIViewRepresentable {
    let reader: OfflineReader
    func makeUIView(context: Context) -> WKWebView { reader.makeWebView() }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

private final class PDFRenderer: UIPrintPageRenderer {
    override var paperRect: CGRect { CGRect(x: 0, y: 0, width: 612, height: 792) }
    override var printableRect: CGRect { paperRect.insetBy(dx: 44, dy: 42) }
}
