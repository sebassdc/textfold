import UIKit
import TextFoldIntelligence
import WebKit
import XCTest
@testable import TextFoldWeb

final class ReaderIntelligenceTests: XCTestCase {
    @MainActor
    func testSelectedPassageUpdatesReaderAndReopensWithTranslationAndQuestion() async throws {
        let resources = try ReaderResources()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try WebLibraryStore(rootURL: root)
        let entry = try store.importHTML(from: resources.example).entry
        let session = ReaderSession(entry: entry, store: store, resources: resources, fragment: "",
                                    provider: { PassageProvider() })
        let (web, window) = try await open(session)
        defer { web.stopLoading(); window.isHidden = true }

        let selected = try await web.callAsyncJavaScript("""
            const passage = [...document.querySelectorAll('.u .tx')]
                .find(el => el.textContent.includes('river gauge records'));
            const range = document.createRange();
            range.selectNodeContents(passage);
            getSelection().removeAllRanges();
            getSelection().addRange(range);
            window.__textfoldMobile.passage();
            return passage.closest('.u').dataset.u;
            """, arguments: [:], in: nil, contentWorld: .page)
        let id = try XCTUnwrap(selected as? String)
        try await until { session.passageActions?.id == id }
        let passage = try XCTUnwrap(session.passageActions)
        XCTAssertTrue(passage.quote.contains("when melting snow reaches the valley"))

        let fold = try await session.fold(passage)
        XCTAssertEqual(fold.citations.map(\.quote), ["The measurements tell us when melting snow reaches the valley."])
        XCTAssertEqual(session.sourceCitations, fold.citations)
        for (level, expected) in [
            (4, "The measurements tell us"), (3, "The measurements tell us"),
            (2, "The valley receives snowmelt."), (1, "A river gauge tracks snowmelt."), (0, "river gauge")
        ] {
            let visible = try await text(in: web, unit: id, level: level)
            XCTAssertTrue(visible.contains(expected), "Level \(level) showed \(visible)")
            if level == 3 { XCTAssertFalse(visible.contains("Côte du Pin")) }
        }

        _ = try await session.translate(passage, language: "es")
        let translated = try await text(in: web, unit: id, level: 4)
        XCTAssertTrue(translated.contains("El nivel del río"))
        let translatedBrief = try await text(in: web, unit: id, level: 3)
        XCTAssertTrue(translatedBrief.contains("la nieve derretida"))
        XCTAssertFalse(translatedBrief.contains("Côte du Pin"))

        _ = try await web.callAsyncJavaScript("""
            await window.__textfoldMobile.goBookmark({ unitID: id, language: 'en', level: 4, offset: 86 });
            const passage = document.querySelector('[data-u="' + CSS.escape(id) + '"] .tx');
            const range = document.createRange();
            range.selectNodeContents(passage);
            getSelection().removeAllRanges();
            getSelection().addRange(range);
            window.__textfoldMobile.ask();
            const field = document.querySelector('.np-input');
            field.value = 'When does water reach the valley?';
            field.dispatchEvent(new Event('input', { bubbles: true }));
            document.querySelector('.np-send').click();
            """, arguments: ["id": id], in: nil, contentWorld: .page)
        try await until {
            (try await web.evaluateJavaScript("document.querySelector('.np-a')?.textContent.includes('The measurements show')")) as? Bool == true
        }
        XCTAssertEqual(session.notes.filter(\.isQuestion).count, 1)
        let renderedQuote = try await web.evaluateJavaScript("document.querySelector('.textfold-source-quotes li')?.textContent")
        XCTAssertEqual(renderedQuote as? String, fold.citations.first?.quote)
        let stored = try ReaderStorage.read(root: root, id: entry.id)
        let page = try ReaderPage(html: resources.template)
        let notes = ReaderState.currentNotes(stored.storage, for: page)
        let ask = try XCTUnwrap(notes?.last(where: { $0["kind"] as? String == "ask" && ($0["anchor"] as? [String: Any])?["unit"] as? String == id }))
        let first = try XCTUnwrap((ask["thread"] as? [[String: Any]])?.first)
        XCTAssertEqual(first["q"] as? String, "When does water reach the valley?")
        XCTAssertEqual(first["sourceQuotes"] as? [String], fold.citations.map(\.quote))

        let reopened = ReaderSession(entry: entry, store: store, resources: resources, fragment: "")
        web.stopLoading()
        window.isHidden = true
        let (second, secondWindow) = try await open(reopened)
        defer { second.stopLoading(); secondWindow.isHidden = true }
        _ = try await second.callAsyncJavaScript("""
            await window.__textfoldMobile.goBookmark({ unitID: id, language: 'es', level: 4, offset: 86 });
            """, arguments: ["id": id], in: nil, contentWorld: .page)
        let reopenedTranslation = try await text(in: second, unit: id, level: 4)
        XCTAssertTrue(reopenedTranslation.contains("El nivel del río"))
        _ = try await second.callAsyncJavaScript("""
            await window.__textfoldMobile.goBookmark({ unitID: id, language: 'en', level: 2, offset: 86 });
            """, arguments: ["id": id], in: nil, contentWorld: .page)
        let reopenedFold = try await text(in: second, unit: id, level: 2)
        XCTAssertTrue(reopenedFold.contains("The valley receives snowmelt."))
        let idOfAsk = try XCTUnwrap(ask["id"] as? String)
        reopened.reader?.note(id: idOfAsk)
        try await until {
            (try await second.evaluateJavaScript("document.querySelector('.np-q')?.textContent.includes('When does water')")) as? Bool == true
        }
    }

    @MainActor
    func testLaptopBridgeSavesDraftAndInvalidEvidenceLeavesPriorLevels() async throws {
        let resources = try ReaderResources()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try WebLibraryStore(rootURL: root)
        let entry = try store.importHTML(from: resources.example).entry
        let session = ReaderSession(entry: entry, store: store, resources: resources, fragment: "",
                                    provider: { PassageProvider(invalidFold: true) })
        let (web, window) = try await open(session)
        defer { web.stopLoading(); window.isHidden = true }
        session.laptop = true
        _ = try await web.callAsyncJavaScript("""
            window.__textfoldMobile.note();
            window.__textfoldMobile.passage();
            """, arguments: [:], in: nil, contentWorld: .page)
        try await until { session.noteDraft != nil && session.passageActions != nil }
        let note = try XCTUnwrap(session.noteDraft)
        let shownInWeb = try await web.evaluateJavaScript("!document.querySelector('.npop').hidden")
        XCTAssertEqual(shownInWeb as? Bool, false)
        _ = try await web.callAsyncJavaScript("""
            await window.__textfoldMobile.editNote(id, 'Mobile laptop draft: café and 東京');
            """, arguments: ["id": note.id], in: nil, contentWorld: .page)
        XCTAssertEqual(session.notes.first(where: { $0.id == note.id })?.text, "Mobile laptop draft: café and 東京")

        let passage = try XCTUnwrap(session.passageActions)
        do {
            _ = try await session.fold(passage)
            XCTFail("An out-of-range citation should fail validation")
        } catch IntelligenceError.invalidResponse {}
        let stored = try ReaderStorage.read(root: root, id: entry.id)
        XCTAssertNil(stored.generated)
        let notes = ReaderState.currentNotes(stored.storage, for: try ReaderPage(html: resources.template))
        XCTAssertEqual(notes?.first(where: { $0["id"] as? String == note.id })?["text"] as? String, "Mobile laptop draft: café and 東京")
    }

    @MainActor
    private func open(_ session: ReaderSession) async throws -> (WKWebView, UIWindow) {
        session.load { _ in XCTFail("Unexpected external link") }
        let reader = try XCTUnwrap(session.reader, "Reader could not load: \(session.status)")
        let web = reader.makeWebView()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        web.frame = CGRect(x: 0, y: 0, width: 390, height: 720)
        controller.view.addSubview(web)
        try await until { session.status != .loading }
        XCTAssertEqual(session.status, .ready)
        return (web, window)
    }

    @MainActor
    private func until(_ predicate: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !(try await predicate()) {
            guard ContinuousClock.now < deadline else { throw WaitError.timeout }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    @MainActor
    private func text(in web: WKWebView, unit: String, level: Int) async throws -> String {
        let result = try await web.callAsyncJavaScript("""
            const unit = document.getElementById(id);
            if (window.__reader.level !== 0) unit.scrollIntoView({ block: 'center' });
            document.querySelector('.zoombar button[data-l="' + level + '"]').click();
            const deadline = performance.now() + 5000;
            while ((window.__reader.level !== level || window.__reader.staged ||
                    document.documentElement.classList.contains('morphing')) && performance.now() < deadline) {
                await new Promise(resolve => setTimeout(resolve, 30));
            }
            if (window.__reader.level !== level || Number(unit.dataset.l) !== level) {
                throw new Error('Expected level ' + level + ', reader ' + window.__reader.level + ', unit ' + unit.dataset.l);
            }
            return unit.querySelector('.tx')?.textContent.replace(/\\u200b/g, '').trim();
            """, arguments: ["id": unit, "level": level], in: nil, contentWorld: .page)
        return try XCTUnwrap(result as? String)
    }

    private enum WaitError: Error { case timeout }
}

private struct PassageProvider: ModelProvider {
    let id = "offline-test-fixture"
    let name = "Scripted test provider"
    var invalidFold = false

    func generate(_ request: ModelRequest) async throws -> Data {
        let json: String
        switch request.operation {
        case .fold:
            json = """
                {"topic":"river gauge","takeaway":"A river gauge tracks snowmelt.","reason":"The valley receives snowmelt.","evidence":[\(invalidFold ? 999 : 2)]}
                """
        case .translate:
            json = """
                {"sentences":[{"number":1,"text":"El nivel del río se mide por la mañana."},
                {"number":2,"text":"Las mediciones indican cuándo llega la nieve derretida al valle."},
                {"number":3,"text":"La estación se llama Côte du Pin."}],
                "fold":{"topic":"medidor","takeaway":"Un medidor sigue el deshielo.","reason":"El valle recibe agua."}}
                """
        case .ask:
            json = #"""
                {"answered":true,"answer":"The measurements show when melting snow reaches the valley.","evidence":[2]}
                """#
        }
        return Data(json.utf8)
    }
}
