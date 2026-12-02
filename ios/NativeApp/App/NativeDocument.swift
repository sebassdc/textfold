import Foundation
import TextFoldAnnotations
import TextFoldIntelligence

enum ReadingLevel: Int, Codable, CaseIterable, Identifiable {
    case topic, takeaway, key, brief, full

    var id: Int { rawValue }
    var label: String { String(describing: self).capitalized }

    func zoomed(by magnification: Double) -> Self {
        guard magnification.isFinite, magnification > 0 else { return self }
        let steps = (log(magnification) * 4).rounded()
        return ReadingLevel(rawValue: Int(min(4, max(0, Double(rawValue) + steps)))) ?? self
    }
}

struct NativeDocument: Decodable, Sendable {
    struct Metadata: Decodable, Sendable {
        let id: String
        let title: String
        let lang: String?
        let langs: [String]?
        let authors: [String]?
        let version: String?
        let html_url: String?
        let abs_url: String?
        let native_coverage: String?

        var url: URL? {
            [html_url, abs_url].compactMap { value -> URL? in
                guard let value, let url = URL(string: value), url.host != nil,
                      ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return nil }
                return url
            }.first
        }
    }

    struct Token: Decodable, Sendable {
        let t: String?
        let a: String?
        let x: String?
        let spaceAfter: Bool
        let f: String?
        let m: Int?
        let k: Int?

        private enum CodingKeys: String, CodingKey { case t, a, x, s, f, m, k }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            t = try values.decodeIfPresent(String.self, forKey: .t)
            a = try values.decodeIfPresent(String.self, forKey: .a)
            x = try values.decodeIfPresent(String.self, forKey: .x)
            f = try values.decodeIfPresent(String.self, forKey: .f)
            m = try values.decodeIfPresent(Int.self, forKey: .m)
            k = try values.decodeIfPresent(Int.self, forKey: .k)
            spaceAfter = (try? values.decode(Int.self, forKey: .s)).map { $0 != 0 }
                ?? (try? values.decode(Bool.self, forKey: .s)) ?? false
        }
    }

    struct Atom: Decodable, Sendable {
        let kind: String?
        let alt: String?
        let text: String?
        let html: String?
    }

    struct Unit: Decodable, Identifiable, Sendable {
        struct Ladder: Decodable, Sendable {
            let ev: [Int]?
            let brief: [Token]?
            let tn: Int?
            let topic: [Token]?
            let model: String?
            let role: String?
        }

        struct Layer: Decodable, Sendable {
            let toks: [Token]?
            let sents: [[Int]]?
            let lad: Ladder?
        }

        let id: String
        let chunk: String?
        let role: String?
        let toks: [Token]
        let sents: [[Int]]
        let lad: Ladder?
        let tr: [String: Layer]?

        func ranges(in tokens: [Token], from boundaries: [[Int]]) -> [Range<Int>] {
            boundaries.map { bound in
                guard bound.count == 2, bound[0] >= 0, bound[0] < bound[1], bound[1] <= tokens.count else {
                    return 0..<0
                }
                return bound[0]..<bound[1]
            }
        }
    }

    struct Section: Decodable, Identifiable, Sendable {
        let id: String
        let title: String
        let level: Int?
        let num: String?
        let units: [String]
    }

    struct Block: Decodable, Sendable {
        let k: String
        let u: String?
        let chunk: String?
        let id: String?
        let html: String?
        let kind: String?
        let cap: String?
        let label: String?
    }

    struct Relation: Decodable, Sendable {
        let f: String?
        let t: String?
        let tk: String?
        let rel: String?
    }

    struct SearchHit: Identifiable {
        let unit: Unit
        let level: ReadingLevel
        let language: String
        let text: String
        var id: String { unit.id }
    }

    let meta: Metadata
    let units: [String: Unit]
    let chunks: [Section]
    let blocks: [Block]
    let atoms: [String: Atom]
    let edges: [Relation]?
    let notes: [Annotation]?
    let pdf: String?
    let app: Bool?
    let pdfmap: [String: PageLocation]?

    struct PageLocation: Decodable, Equatable, Sendable {
        let page: Int
        let boxes: [[Double]]?
    }

    var paper: NotePaper {
        NotePaper(id: meta.id, title: meta.title, version: meta.version ?? "", url: meta.url?.absoluteString ?? "")
    }

    func embeddedNotes() throws -> NotesDocument {
        let empty = NotesDocument(paper: paper)
        guard let notes, !notes.isEmpty else { return empty }
        var fields = empty.fields
        fields["notes"] = .array(notes.map { .object($0.fields) })
        return try NotesDocument(json: JSONEncoder().encode(fields))
    }

    var sourceLanguage: String { meta.lang ?? "en" }
    var sectionTitles: [String: String] {
        Dictionary(chunks.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
    }
    var unitOrder: [String] {
        var seen: Set<String> = []
        return (blocks.compactMap(\.u) + chunks.flatMap(\.units) + units.keys.sorted())
            .filter { units[$0] != nil && seen.insert($0).inserted }
    }

    init(bytes: Data) throws {
        guard let document = try? JSONDecoder().decode(Self.self, from: bytes),
              document.app != true, !document.meta.id.isEmpty, !document.meta.title.isEmpty, !document.blocks.isEmpty,
              document.units.allSatisfy({ $0.key == $0.value.id }) else { throw NativeError.invalidDocument }
        self = document
    }

    func tokenText(_ token: Token) -> String {
        if let text = token.t { return text }
        if let tex = token.x { return "$" + tex + "$" }
        guard let atom = token.a.flatMap({ atoms[$0] }) else { return "" }
        if atom.kind == "math" { return "$" + (atom.alt ?? atom.text ?? "") + "$" }
        return atom.text.flatMap { $0.isEmpty ? nil : $0 } ?? atom.alt ?? ""
    }

    func text<S: Sequence>(_ tokens: S) -> String where S.Element == Token {
        tokens.map { tokenText($0) + ($0.spaceAfter ? " " : "") }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func evidence(_ unit: Unit) -> [Int] {
        unit.lad?.ev ?? (unit.sents.isEmpty ? [] : [0])
    }

    func tokens(_ unit: Unit, at level: ReadingLevel, language: String? = nil) -> [Token] {
        let layer = unit.tr?[language ?? ""]
        let source = layer?.toks ?? unit.toks
        let ladder = layer?.lad ?? unit.lad
        switch level {
        case .full:
            return source
        case .brief:
            let ranges = unit.ranges(in: source, from: layer?.sents ?? unit.sents)
            guard !ranges.isEmpty else { return source }
            let indices = evidence(unit).sorted()
            return indices.filter(ranges.indices.contains).flatMap { source[ranges[$0]] }
        case .key:
            return ladder?.brief ?? tokens(unit, at: .brief, language: language)
        case .takeaway:
            guard let ladder, let key = ladder.brief else { return tokens(unit, at: .brief, language: language) }
            return Array(key.prefix(max(0, ladder.tn ?? key.count)))
        case .topic:
            return ladder?.topic ?? tokens(unit, at: .takeaway, language: language)
        }
    }

    var documentSources: [SourceUnit] {
        unitOrder.compactMap { units[$0] }.map(source).filter { !$0.sentences.isEmpty }
    }

    func source(_ unit: Unit) -> SourceUnit {
        let sentences = unit.ranges(in: unit.toks, from: unit.sents).enumerated().compactMap { index, range -> EvidenceSentence? in
            let phrase = text(unit.toks[range])
            guard !phrase.isEmpty else { return nil }
            let protected = unit.toks[range].filter { $0.x != nil || $0.a.flatMap { atoms[$0]?.kind } == "math" }.map(tokenText)
            return EvidenceSentence(id: String(index), text: phrase, protectedText: protected)
        }
        let full = text(unit.toks)
        return SourceUnit(id: unit.id, full: full, sentences: sentences.isEmpty && !full.isEmpty
            ? [EvidenceSentence(id: "0", text: full)] : sentences,
                          documentTitle: meta.title, sectionTitle: chunks.first { $0.id == unit.chunk }?.title)
    }

    func anchor(_ unit: Unit, level: ReadingLevel, sentence: Int?, language: String, displayed: String) -> NoteAnchor {
        let layer = unit.tr?[language]
        let tokens = layer?.toks ?? unit.toks
        let ranges = unit.ranges(in: tokens, from: layer?.sents ?? unit.sents)
        let source = AnchorUnit(id: unit.id, section: unit.chunk, tokens: tokens.map {
            AnchorToken(tokenText($0), spaceAfter: $0.spaceAfter)
        }, sentences: ranges)
        let range = sentence.flatMap { ranges.indices.contains($0) ? ranges[$0] : nil }
            ?? ((!tokens.isEmpty && (language == sourceLanguage || layer != nil) && level == .full) ? tokens.indices : 0..<0)
        if !range.isEmpty, let anchor = source.anchor(language: layer == nil ? sourceLanguage : language,
                                                       level: level.rawValue, tokens: range.lowerBound...(range.upperBound - 1)) {
            return anchor
        }
        if level == .brief {
            return NoteAnchor(unit: unit.id, section: unit.chunk, language: language, level: level.rawValue,
                              sentences: evidence(unit), quote: NoteQuote(exact: displayed))
        }
        let shownTokens = self.tokens(unit, at: level, language: language)
        let shown = level.rawValue < ReadingLevel.brief.rawValue && !shownTokens.isEmpty && text(shownTokens) == displayed
            ? NoteShown(words: 0...(shownTokens.count - 1), exact: displayed) : nil
        return NoteAnchor(unit: unit.id, section: unit.chunk, language: language, level: level.rawValue,
                          quote: NoteQuote(exact: displayed), shown: shown)
    }

    func search(
        _ query: String, language: String,
        override: (Unit, ReadingLevel, String) -> String? = { _, _, _ in nil }
    ) -> [SearchHit] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        let languages = language == sourceLanguage ? [language] : [language, sourceLanguage]
        return unitOrder.compactMap { id in
            guard let unit = units[id] else { return nil }
            for code in languages {
                for level in ReadingLevel.allCases.reversed() {
                    let value = override(unit, level, code) ?? text(tokens(unit, at: level, language: code))
                    if value.localizedStandardContains(term) {
                        return SearchHit(unit: unit, level: level, language: code, text: value)
                    }
                }
            }
            return nil
        }
    }

    static let payloadPattern = #"<script\b(?=[^>]*\s+id\s*=\s*["']paper-data["'])(?=[^>]*\s+type\s*=\s*["']application/json["'])[^>]*>([\s\S]*?)</script\s*>"#

    static func embeddedJSON(_ html: Data) -> Data? {
        guard let text = String(data: html, encoding: .utf8),
              let expression = try? NSRegularExpression(pattern: payloadPattern, options: .caseInsensitive),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return Data(text[range].utf8)
    }
}

enum NativeError: LocalizedError {
    case invalidDocument, missingExample, missingDocument, desktopLanguage(String)

    var errorDescription: String? {
        switch self {
        case .invalidDocument: "Choose a full TextFold document export, or import the original source."
        case .missingExample: "The bundled example is missing. Reinstall TextFold Native."
        case .missingDocument: "This document is unavailable. Import your saved copy again."
        case .desktopLanguage(let language): "The desktop bundle does not contain the \(language) layer. Export Notes JSON to keep those annotations."
        }
    }
}

struct NativeReaderLink: Equatable {
    let id = UUID()
    let paper: String
    let note: String?
    let unit: String?

    init?(_ url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "textfold-native", parts.host == "open",
              parts.user == nil, parts.password == nil, parts.port == nil,
              ["", "/"].contains(parts.path) else { return nil }
        let fields = parts.queryItems ?? []
        func value(_ key: String) -> String? {
            let matches = fields.filter { $0.name == key }
            guard matches.count == 1, let value = matches.first?.value, !value.isEmpty, value.count <= 128 else { return nil }
            return value
        }
        guard let paper = value("paper") else { return nil }
        self.paper = paper
        note = value("n")
        unit = value("u")
    }
}
