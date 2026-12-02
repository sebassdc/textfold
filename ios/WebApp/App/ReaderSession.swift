import Foundation
import Observation
import TextFoldIntelligence

@MainActor @Observable
final class ReaderSession {
    struct Export: Identifiable {
        var id = UUID()
        let url: URL
        let temporary: Bool
    }

    struct Passage: Identifiable {
        let id: String
        let quote: String
    }

    struct Note: Identifiable {
        let id: String
        var text: String
        let quote: String
        var isQuestion = false
    }

    let entry: WebLibraryStore.Entry
    let store: WebLibraryStore
    let resources: ReaderResources
    let fragment: String
    private var state = ReaderState()
    private var page: ReaderPage?
    private var basePage: ReaderPage?
    private let provider: () throws -> (any ModelProvider)?
    private var asks: [String: Task<AskAnswer, Error>] = [:]
    private(set) var sourcePassage: Passage?
    private(set) var sourceCitations: [TextFoldIntelligence.SourceCitation] = []
    private(set) var sourceCoverage: String?
    private(set) var sourcePDF: URL?
    var passageActions: Passage?
    var noteDraft: Note?
    var laptop = false {
        didSet { reader?.laptopNotes(laptop) }
    }
    private(set) var reader: OfflineReader?
    private(set) var status = ReaderStatus.loading
    private(set) var original: URL?
    private(set) var source: URL?
    var supportsDesktopEdits: Bool { page?.payload["transfer"] is [String: Any] }
    private(set) var bookmarks: [ReaderState.Bookmark] = []
    private(set) var notes: [Note] = []
    var externalLink: URL?
    var export: Export?
    var failure: String?

    init(entry: WebLibraryStore.Entry, store: WebLibraryStore, resources: ReaderResources, fragment: String,
         provider: @escaping () throws -> (any ModelProvider)? = {
             try ReaderAISettings.read().makeProvider(keychain: ReaderAISettings.keychain)
         }) {
        self.entry = entry
        self.store = store
        self.resources = resources
        self.fragment = fragment
        self.provider = provider
    }

    func load(openLink: @escaping (URL) -> Void) {
        cancelAsks()
        sourcePassage = nil
        sourceCitations = []
        source = nil
        reader = nil
        status = .loading
        do {
            let current = try store.markOpened(entry.id)
            state = try ReaderStorage.read(root: store.rootURL, id: entry.id)
            bookmarks = state.bookmarks
            var page = try ReaderPage(html: String(contentsOf: store.documentURL(for: entry.id), encoding: .utf8))
            if var meta = page.payload["meta"] as? [String: Any] {
                meta["name"] = current.customTitle
                page.payload["meta"] = meta
                let origin = ((meta["html_url"] as? String).flatMap(URL.init(string:))) ??
                    ((meta["abs_url"] as? String).flatMap(URL.init(string:)))
                if let origin, ["http", "https"].contains(origin.scheme?.lowercased() ?? "") { source = origin }
            }
            if let position = current.readingPosition, let language = position.language {
                page.payload["lang"] = language
            }
            let metadata = page.payload["mobileImport"] as? [String: Any]
            let coverage = metadata?["coverage"] as? String
            sourceCoverage = coverage == "abstract" ? "Abstract only" : nil
            sourcePDF = (metadata?["pdfURL"] as? String).flatMap(URL.init(string:))
                .flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
            basePage = page
            state.generated?.apply(to: &page)
            let folder = ReaderStorage.directory(root: store.rootURL, id: entry.id).appendingPathComponent("original")
            original = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first
            if let interrupted = interruptedNotes(page) {
                state.storage[ReaderState.notesKey(for: page)] = try ReaderPage.json(interrupted)
                try ReaderStorage.write(state, root: store.rootURL, id: entry.id)
            }
            let html = try resources.html(page, mobile: true)
            self.page = page
            refreshNotes()
            var storage = state.storage
            for key in ReaderStorage.preferences {
                if let value = UserDefaults.standard.string(forKey: key) { storage[key] = value }
            }
            if let position = current.readingPosition {
                storage["textfold.pos"] = try ReaderPage.json([
                    page.documentID: ["u": position.unitID, "l": position.level,
                                      "y": position.offset, "t": Date().timeIntervalSince1970 * 1000]
                ])
            }
            reader = try OfflineReader(id: entry.id, html: html, bridge: resources.bridge, mermaid: resources.mermaid, initialValues: storage,
                                       fragment: fragment, onMessage: { [weak self] action, value in
                try self?.receive(action, value: value)
            }, onAsk: { [weak self] fields in
                guard let self else { throw ReaderError.missingDocument }
                return try await self.ask(fields)
            }, onLink: { [weak self] url in
                if url.scheme == "textfold" { openLink(url) }
                else { self?.externalLink = url }
            }, onStatus: { [weak self] status in
                self?.status = status
                if status == .ready, self?.laptop == true { self?.reader?.laptopNotes(true) }
            })
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    func fold(_ passage: Passage) async throws -> FoldResult {
        let unit = try sourceUnit(passage.id).source
        let result = try await engine().fold(documentID: entry.id.uuidString, units: [unit])
        try Task.checkCancellation()
        guard let fold = result.first else { throw IntelligenceError.invalidResponse }
        if fold.provenance == .firstSentence, let prior = state.generated?.folds[unit.id], prior.provenance != .firstSentence {
            return prior
        }
        var generated = state.generated ?? .init()
        generated.folds[unit.id] = fold
        try await apply(generated, to: unit.id, language: nil)
        return fold
    }

    func translate(_ passage: Passage, language: String) async throws -> TranslationResult {
        let unit = try sourceUnit(passage.id).source
        let base = (basePage?.payload["meta"] as? [String: Any])?["lang"] as? String ?? "en"
        guard language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != base.lowercased() else {
            throw ReaderError.sourceLanguage
        }
        var folds: [String: FoldResult] = [:]
        if let fold = state.generated?.folds[unit.id], fold.provenance != .firstSentence { folds[unit.id] = fold }
        let translations = try await engine().translate(
            documentID: entry.id.uuidString, units: [unit], language: language, folds: folds
        )
        try Task.checkCancellation()
        guard let result = translations.first else { throw IntelligenceError.invalidResponse }
        var generated = state.generated ?? .init()
        generated.translations[unit.id, default: [:]][result.language] = result
        try await apply(generated, to: unit.id, language: result.language)
        return result
    }

    func folded(_ passage: Passage) -> FoldResult? { state.generated?.folds[passage.id] }

    private func apply(_ generated: ReaderGeneratedContent, to id: String, language: String?) async throws {
        guard var updated = basePage else { throw ReaderError.missingDocument }
        generated.apply(to: &updated)
        guard let unit = (updated.payload["units"] as? [String: [String: Any]])?[id],
              let reader else { throw ReaderError.missingDocument }
        var next = state
        next.generated = generated
        try persist(next)
        page = updated
        updateSource(id)
        let names = updated.payload["langs"] as? [String: String]
        try await reader.updateContent(unitID: id, unit: unit, language: language,
                                        name: language.flatMap { names?[$0] })
    }

    func cancelAsks() {
        for task in asks.values { task.cancel() }
    }

    private func ask(_ fields: [String: Any]) async throws -> [String: Any] {
        guard let request = fields["request"] as? String, request.utf8.count <= 128, asks[request] == nil,
              let anchor = fields["anchor"] as? [String: Any], let id = anchor["unit"] as? String,
              let question = fields["question"] as? String, question.utf8.count <= 16_384
        else { throw IntelligenceError.noEvidence }
        let unit = try sourceUnit(id).cited(anchor["sents"] as? [Int])
        let history = (fields["history"] as? [[String: String]] ?? []).suffix(12).compactMap { turn -> AskTurn? in
            guard let question = turn["question"], let answer = turn["answer"] else { return nil }
            return AskTurn(question: question, answer: answer)
        }
        let engine = try engine()
        let document = entry.id.uuidString
        let task = Task { try await engine.ask(documentID: document, units: [unit], question: question, history: history) }
        asks[request] = task
        defer { asks.removeValue(forKey: request) }
        let response = try await task.value
        // Only resolved source IDs become reader citation chips.
        let answer = response.turn.answer.replacingOccurrences(of: "[[", with: "[ [")
        return ["a": answer, "takeaway": answer, "model": response.model,
                "cites": Array(Set(response.citations.map(\.id.unitID))).sorted(),
                "sourceQuotes": response.citations.map(\.quote)]
    }

    private func sourceUnit(_ id: String) throws -> ReaderPassage {
        guard let basePage else { throw ReaderError.missingDocument }
        return try ReaderPassage(unitID: id, page: basePage)
    }

    private func updateSource(_ id: String) {
        guard let source = try? sourceUnit(id).source else { return }
        sourcePassage = Passage(id: id, quote: source.full)
        sourceCitations = state.generated?.folds[id]?.citations ?? []
        if sourceCitations.isEmpty, let unit = (page?.payload["units"] as? [String: [String: Any]])?[id],
           let indices = (unit["lad"] as? [String: Any])?["ev"] as? [Int] {
            sourceCitations = indices.filter(source.sentences.indices.contains).map { index in
                let sentence = source.sentences[index]
                return .init(unitID: id, sentenceID: sentence.id, quote: sentence.text)
            }
        }
    }

    private func engine() throws -> IntelligenceEngine {
        IntelligenceEngine(resultsDirectory: ReaderStorage.directory(root: store.rootURL, id: entry.id)
            .appendingPathComponent("intelligence", isDirectory: true), provider: try provider())
    }

    private func interruptedNotes(_ page: ReaderPage) -> [[String: Any]]? {
        let notes = ReaderState.currentNotes(state.storage, for: page) ?? page.payload["notes"] as? [[String: Any]] ?? []
        guard notes.contains(where: { ($0["thread"] as? [[String: Any]])?.contains(where: { $0["pending"] as? Bool == true }) == true })
        else { return nil }
        return notes.map { original in
            guard let thread = original["thread"] as? [[String: Any]] else { return original }
            var note = original
            note["thread"] = thread.map { original in
                guard original["pending"] as? Bool == true else { return original }
                var turn = original
                turn["pending"] = nil
                turn["error"] = "The request was interrupted. Send the question again."
                return turn
            }
            return note
        }
    }

    func saveBookmark() async {
        do {
            guard let position = try await reader?.current() else { throw ReaderError.missingDocument }
            guard !bookmarks.contains(where: { $0.position.unitID == position.unitID &&
                $0.position.level == position.level && $0.position.language == position.language }) else { return }
            let unit = (page?.payload["units"] as? [String: Any])?[position.unitID] as? [String: Any]
            let tokens = unit?["toks"] as? [[String: Any]] ?? []
            let excerpt = tokens.prefix(12).map { ($0["t"] as? String ?? "") + (($0["s"] as? Int ?? 0) != 0 ? " " : "") }
                .joined().trimmingCharacters(in: .whitespaces)
            let bookmark = ReaderState.Bookmark(position: position, title: excerpt.isEmpty ? entry.title : excerpt)
            var next = state
            next.bookmarks.append(bookmark)
            try persist(next)
        } catch { failure = error.localizedDescription }
    }

    func deleteBookmark(_ bookmark: ReaderState.Bookmark) {
        do {
            var next = state
            next.bookmarks.removeAll { $0.id == bookmark.id }
            try persist(next)
        } catch { failure = error.localizedDescription }
    }

    func showBookmark(_ bookmark: ReaderState.Bookmark) async {
        do { try await reader?.openBookmark(bookmark.position) }
        catch { failure = error.localizedDescription }
    }

    func exportHTML() {
        do {
            guard var page else { throw ReaderError.invalidExport }
            if let notes = ReaderState.currentNotes(state.storage, for: page) { page.payload["notes"] = notes }
            let html = try resources.html(page, mobile: false)
            try share(Data(html.utf8), name: entry.title + ".html")
        } catch { failure = error.localizedDescription }
    }

    func exportDesktopEdits() {
        do {
            guard let page else { throw ReaderError.invalidExport }
            let edits = try ReaderTransfer.edits(page: page, notes: ReaderState.currentNotes(state.storage, for: page),
                                                 root: store.rootURL)
            try share(edits, name: page.documentID + ".mobile-edits.json")
        } catch { failure = error.localizedDescription }
    }

    func exportOriginal() {
        if let original {
            export = Export(url: original, temporary: false)
        }
    }

    func clean(_ item: Export) {
        if item.temporary { try? FileManager.default.removeItem(at: item.url.deletingLastPathComponent()) }
    }

    private func persist(_ next: ReaderState) throws {
        try ReaderStorage.write(next, root: store.rootURL, id: entry.id)
        state = next
        bookmarks = state.bookmarks
        refreshNotes()
    }

    private func refreshNotes() {
        guard let page else { return }
        let all = ReaderState.currentNotes(state.storage, for: page) ??
            (page.payload["notes"] as? [[String: Any]] ?? [])
        notes = all.compactMap { note in
            guard let id = note["id"] as? String else { return nil }
            let anchor = note["anchor"] as? [String: Any]
            let quote = (anchor?["quote"] as? [String: Any])?["exact"] as? String ?? ""
            let question = ((note["thread"] as? [[String: Any]])?.first?["q"] as? String) ?? ""
            let text = (note["text"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? question
            return Note(id: id, text: text.isEmpty && quote.isEmpty ? "Document note" : text, quote: quote, isQuestion: note["kind"] as? String == "ask")
        }
    }

    private func receive(_ action: String, value: Any) throws -> Any? {
        switch action {
        case "sourceUnit", "passage":
            if let id = value as? String {
                updateSource(id)
                if action == "passage", sourcePassage?.id == id { passageActions = sourcePassage }
            }
            return nil
        case "editNote":
            if let note = value as? [String: String], let id = note["id"], let text = note["text"] {
                noteDraft = Note(id: id, text: text, quote: note["quote"] ?? "")
            }
            return nil
        case "cancelAsk":
            if let request = value as? String { asks[request]?.cancel() }
            return nil
        case "storage":
            guard let item = value as? [String: Any], let key = item["key"] as? String,
                  let page else { return nil }
            let notesKey = ReaderState.notesKey(for: page)
            guard ReaderStorage.accepts(key, notesKey: notesKey) else { return nil }
            let text = item["value"] as? String
            guard (text?.utf8.count ?? 0) <= 16 * 1024 * 1024 else { throw ReaderError.invalidExport }
            if ReaderStorage.preferences.contains(key) {
                UserDefaults.standard.set(text, forKey: key)
            } else if key == "textfold.pos" {
                try savePosition(text, document: page.documentID)
            } else {
                var next = state
                next.storage[key] = text
                try persist(next)
            }
            return nil
        case "position":
            if let dictionary = value as? [String: Any] {
                var position = try OfflineReader.position(dictionary)
                if position.language == nil { position.language = page?.payload["lang"] as? String }
                _ = try store.saveReadingPosition(position, for: entry.id)
            }
            return nil
        case "export":
            guard let item = value as? [String: Any], let name = item["name"] as? String,
                  name.utf8.count <= 1024 else { throw ReaderError.invalidExport }
            let bytes = (item["text"] as? String).map { Data($0.utf8) } ??
                (item["base64"] as? String).flatMap { Data(base64Encoded: $0) }
            guard let bytes, bytes.count <= 50 * 1024 * 1024 else { throw ReaderError.invalidExport }
            try share(bytes, name: name)
            return name
        case "print":
            guard let data = try reader?.pdf() else { throw ReaderError.invalidExport }
            try share(data, name: entry.title + ".pdf")
            return nil
        default:
            return nil
        }
    }

    private func savePosition(_ json: String?, document: String) throws {
        guard let json,
              let values = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: [String: Any]],
              let value = values[document], let unit = value["u"] as? String,
              let level = value["l"] as? Int, let offset = value["y"] as? Double else { return }
        let language = UserDefaults.standard.string(forKey: "dr-lang") ?? page?.payload["lang"] as? String
        _ = try store.saveReadingPosition(.init(unitID: unit, level: level, offset: offset, language: language), for: entry.id)
    }

    private func share(_ bytes: Data, name: String) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(LibraryModel.safeFilename(name))
        do { try bytes.write(to: file, options: .atomic) }
        catch { try? FileManager.default.removeItem(at: folder); throw error }
        export = Export(url: file, temporary: true)
    }
}
