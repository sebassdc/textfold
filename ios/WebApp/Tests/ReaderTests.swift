import UIKit
import WebKit
import XCTest
@testable import TextFoldWeb

final class ReaderTests: XCTestCase {
    func testDeepLinkKeepsExplicitAnchorAndRejectsDuplicateFields() throws {
        let url = try XCTUnwrap(URL(string: "textfold://open?paper=md-paper&n=n-one&t=1&u=p2&lang=es&level=brief"))
        let link = try XCTUnwrap(ReaderLink(url: url))
        XCTAssertEqual(link.paper, "md-paper")
        XCTAssertEqual(link.fragment, "n=n-one&t=1&level=brief&lang=es")
        XCTAssertNil(ReaderLink(url: try XCTUnwrap(URL(string: "textfold://open?paper=md-a&paper=md-b"))))
        XCTAssertNil(ReaderLink(url: try XCTUnwrap(URL(string: "textfold://open?paper=md-a&u=%2Fetc"))))
    }

    func testReaderStateRoundTripsAndKeepsDocumentsApart() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let document = UUID()
        let bookmark = ReaderState.Bookmark(position: .init(unitID: "u1", level: 4, offset: 100), title: "Opening")
        let state = ReaderState(storage: ["dr-notes:source": "[]"], bookmarks: [bookmark])
        try ReaderStorage.write(state, root: root, id: document)
        let reopened = try ReaderStorage.read(root: root, id: document)
        XCTAssertEqual(reopened.bookmarks.first?.position, bookmark.position)
        XCTAssertEqual(reopened.storage, state.storage)
        XCTAssertTrue(try ReaderStorage.read(root: root, id: UUID()).storage.isEmpty)
    }

    @MainActor
    func testZoteroFileCallbackUsesAttachmentNameAndInvalidLinksLeaveLibraryIntact() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LibraryModel()
        model.start(rootURL: root.appendingPathComponent("library"))
        let store = try XCTUnwrap(model.library)
        let before = Set(model.entries.map(\.id))
        do {
            _ = try await model.importText("not a source reference", isLink: true)
            XCTFail("An invalid reference should fail before importing")
        } catch {
            XCTAssertEqual(Set(model.entries.map(\.id)), before)
            XCTAssertFalse(model.isImporting)
        }

        let attachment = root.appendingPathComponent("attachment-download")
        let bytes = Data("# Field notes\n\nA rain gauge records readings each morning.".utf8)
        try bytes.write(to: attachment)
        let entry = try await model.importZotero(.file(url: attachment, fileName: "Field notes.md", reference: nil))
        let html = try String(contentsOf: store.documentURL(for: entry.id), encoding: .utf8)
        let page = try ReaderPage(html: html)
        let units = try XCTUnwrap(page.payload["units"] as? [String: Any])
        XCTAssertFalse(units.isEmpty)
        XCTAssertEqual(entry.title, "Field notes")
        let retained = ReaderStorage.directory(root: store.rootURL, id: entry.id).appendingPathComponent("original/Field notes.md")
        XCTAssertEqual(try Data(contentsOf: retained), bytes)
    }

    @MainActor
    func testStandaloneExportIncludesWorkingOfflineAssets() async throws {
        let assets = try ReaderResources()
        let original = try ReaderPage(html: assets.template)
        let html = try assets.html(original, mobile: false)
        let ready = expectation(description: "standalone HTML loaded from Files")
        let observer = ExportNavigationObserver { ready.fulfill() }
        let webView = WKWebView()
        webView.navigationDelegate = observer
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Export.html")
        try Data(html.utf8).write(to: file)
        webView.loadFileURL(file, allowingReadAccessTo: folder)
        await fulfillment(of: [ready], timeout: 20)
        let value = try await webView.callAsyncJavaScript("""
            const deadline = Date.now() + 4000;
            while (!document.querySelector('.pf-diagram svg') && Date.now() < deadline) {
                await new Promise(resolve => setTimeout(resolve, 30));
            }
            return Boolean(window.__reader && !window.__textfoldMobile &&
                document.querySelector('.katex') && document.querySelector('.pf-diagram svg'));
            """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(value as? Bool, true)
        XCTAssertEqual(try ReaderPage(html: html).documentID, original.documentID)
        webView.stopLoading()
    }

    @MainActor
    func testBundledProductionReaderRendersRichContentAndBridgesNotes() async throws {
        let assets = try ReaderResources()
        var page = try ReaderPage(html: assets.template)
        let baseline = (page.payload["notes"] as? [[String: Any]])?.count ?? 0
        var blocks = try XCTUnwrap(page.payload["blocks"] as? [[String: Any]])
        let chunk = try XCTUnwrap(blocks.last?["chunk"] as? String)
        blocks.append(["k": "raw", "chunk": chunk, "html": #"<img alt="attack" src="https://example.invalid/external.png" onerror="window.bad=true"><style>html {display:none}</style><iframe srcdoc="<script>window.bad=true</script>"></iframe>"#])
        page.payload["blocks"] = blocks
        let html = try assets.html(page, mobile: true)
        let reporting = """
          window.cspProblems = [];
          window.addEventListener('securitypolicyviolation', event => window.cspProblems.push(event.violatedDirective + ': ' + event.blockedURI));
          window.addEventListener('error', event => window.cspProblems.push(event.message));
          window.addEventListener('unhandledrejection', event => window.cspProblems.push(String(event.reason)));
          """
        let ready = expectation(description: "production WebKit reader is ready")
        let note = expectation(description: "reader sends current notes to native storage")
        let edited = expectation(description: "leaving the reader sends the edited draft")
        var status = ReaderStatus.loading
        var savedNotes: [[String: Any]] = []
        let reader = try OfflineReader(id: UUID(), html: html, bridge: reporting + assets.bridge, mermaid: assets.mermaid,
                                       initialValues: [:], fragment: "", onMessage: { action, value in
            if action == "storage", let fields = value as? [String: Any],
               let key = fields["key"] as? String, key == ReaderState.notesKey(for: page),
               let json = fields["value"] as? String {
                savedNotes = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
                if savedNotes.last?["text"] as? String == "A saved mobile draft" {
                    edited.fulfill()
                } else if savedNotes.count > baseline {
                    note.fulfill()
                }
            }
            return nil
        }, onLink: { _ in XCTFail("The reader unexpectedly opened a link.") }, onStatus: {
            status = $0
            ready.fulfill()
        })
        let webView = reader.makeWebView()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let original = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        webView.frame = CGRect(x: 0, y: 0, width: 390, height: 720)
        window.rootViewController?.view.addSubview(webView)
        defer {
            window.isHidden = true
            original?.makeKey()
        }
        await fulfillment(of: [ready], timeout: 20)
        XCTAssertEqual(status, .ready)
        let result = try await webView.callAsyncJavaScript("""
            const deadline = Date.now() + 8000;
            while (!document.querySelector('.pf-diagram svg') && Date.now() < deadline) {
                await new Promise(resolve => setTimeout(resolve, 30));
            }
            return {
                levels: document.querySelectorAll('.zoombar [data-l]').length || document.querySelectorAll('.zoombar button').length,
                math: !!document.querySelector('.katex'),
                diagram: !!document.querySelector('.pf-diagram svg'),
                didRunInput: !!window.bad,
                mermaidSources: document.querySelectorAll('pre.pf-mermaid').length,
                mermaidLoaded: !!window.mermaid,
                cspProblems: window.cspProblems,
                hasRemoteImage: !!document.querySelector('img[alt="attack"][src]'),
                hasInputFrame: !!document.querySelector('iframe[srcdoc]')
            };
            """, arguments: [:], in: nil, contentWorld: .page)
        let checks = try XCTUnwrap(result as? [String: Any])
        XCTAssertEqual(checks["levels"] as? Int, 5)
        XCTAssertEqual(checks["math"] as? Bool, true)
        XCTAssertEqual(checks["diagram"] as? Bool, true, String(describing: checks))
        XCTAssertEqual(checks["didRunInput"] as? Bool, false)
        XCTAssertEqual(checks["hasRemoteImage"] as? Bool, false)
        XCTAssertEqual(checks["hasInputFrame"] as? Bool, false)
        let clicked = try await webView.callAsyncJavaScript("""
            const levels = [];
            const texts = [];
            const doc = document.getElementById('doc');
            const full = [];
            await document.fonts.ready;
            for (const level of [4, 3, 2, 1, 0, 4]) {
                document.querySelector('.zoombar button[data-l="' + level + '"]').click();
                const deadline = Date.now() + 3000;
                while ((doc.dataset.level !== String(level) ||
                        document.documentElement.classList.contains('morphing')) && Date.now() < deadline) {
                    await new Promise(resolve => setTimeout(resolve, 25));
                }
                levels.push(Number(doc.dataset.level));
                texts.push(doc.innerText.trim().replace(/\\s+/g, ''));
                if (level === 4) full.push([...doc.querySelectorAll('.u .tx')].map(el => el.innerText.replace(/\\s+/g, '')).join('|'));
            }
            return { levels, distinct: new Set(texts.slice(0, 5)).size, fullRestored: full[0] === full[1] };
            """, arguments: [:], in: nil, contentWorld: .page)
        let zoom = try XCTUnwrap(clicked as? [String: Any])
        XCTAssertEqual(zoom["levels"] as? [Int], [4, 3, 2, 1, 0, 4])
        XCTAssertEqual(zoom["distinct"] as? Int, 5)
        XCTAssertEqual(zoom["fullRestored"] as? Bool, true)

        _ = try await webView.evaluateJavaScript("""
            const passage = [...document.querySelectorAll('.u .tx')].find(el => el.textContent.includes('river gauge records'));
            const range = document.createRange();
            range.selectNodeContents(passage);
            window.getSelection().removeAllRanges();
            window.getSelection().addRange(range);
            window.__textfoldMobile.note();
            """)
        await fulfillment(of: [note], timeout: 5)
        XCTAssertEqual(savedNotes.last?["kind"] as? String, "note")
        let anchor = savedNotes.last?["anchor"] as? [String: Any]
        XCTAssertNotNil(anchor?["unit"] as? String)
        XCTAssertNotNil((anchor?["quote"] as? [String: Any])?["exact"] as? String)
        _ = try await webView.evaluateJavaScript("""
            document.querySelector('.np-text').value = 'A saved mobile draft';
            window.__textfoldMobile.flush();
            """)
        await fulfillment(of: [edited], timeout: 5)
        XCTAssertEqual(savedNotes.last?["text"] as? String, "A saved mobile draft")
        webView.stopLoading()
    }
}


@MainActor
private final class ExportNavigationObserver: NSObject, WKNavigationDelegate {
    let onFinish: () -> Void
    init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { onFinish() }
}
