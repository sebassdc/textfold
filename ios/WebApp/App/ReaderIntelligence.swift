import Foundation
import TextFoldIntelligence

struct ReaderAISettings {
    static let defaultsKey = "textfold.modelSettings"
    static let keychain = ProviderKeychain(service: "app.textfold.web.model-api-key")

    static func read() -> ModelSettings {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let settings = try? JSONDecoder().decode(ModelSettings.self, from: data) else { return .init() }
        return settings
    }
}

struct ReaderPassage {
    let source: SourceUnit
    private let tokens: [[String: Any]]
    private let ranges: [Range<Int>]
    private let protectedTokens: [String: [String: Any]]

    init(unitID: String, page: ReaderPage) throws {
        let unit = (page.payload["units"] as? [String: [String: Any]])?[unitID]
        let atoms = page.payload["atoms"] as? [String: [String: Any]] ?? [:]
        guard let raw = unit?["toks"] as? [[String: Any]], let indices = unit?["sents"] as? [[Int]],
              !indices.isEmpty else { throw IntelligenceError.invalidSource(unitID) }

        var protected: [String: [String: Any]] = [:]
        let text: [String] = raw.map { token in
            var span: String?
            if let atom = (token["a"] as? String).flatMap({ atoms[$0] }) {
                span = atom["kind"] as? String == "math"
                    ? (atom["alt"] as? String).map { "$" + $0 + "$" }
                    : atom["text"] as? String
            } else if let math = token["x"] as? String {
                span = "$" + math + "$"
            }
            if let span, !span.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                var preserved = token
                preserved["s"] = nil
                protected[span] = preserved
            }
            return span ?? (token["t"] as? String ?? "")
        }
        var ranges: [Range<Int>] = []
        var sentences: [EvidenceSentence] = []
        for (index, pair) in indices.enumerated() {
            guard pair.count == 2, pair[0] >= (ranges.last?.upperBound ?? 0), pair[0] < pair[1], pair[1] <= raw.count
            else { throw IntelligenceError.invalidSource(unitID) }
            let range = pair[0]..<pair[1]
            let sentence = range.map { text[$0] + ((raw[$0]["s"] as? Int ?? 0) != 0 ? " " : "") }
                .joined().trimmingCharacters(in: .whitespacesAndNewlines)
            ranges.append(range)
            sentences.append(EvidenceSentence(id: String(index), text: sentence,
                protectedText: Array(Set(range.map { text[$0] }.filter { protected[$0] != nil })).sorted()))
        }
        let full = raw.indices.map { text[$0] + ((raw[$0]["s"] as? Int ?? 0) != 0 ? " " : "") }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        source = SourceUnit(id: unitID, full: full, sentences: sentences)
        tokens = raw
        self.ranges = ranges
        protectedTokens = protected
    }

    func cited(_ indices: [Int]?) -> SourceUnit {
        guard let indices, !indices.isEmpty else { return source }
        let selection = Set(indices)
        let sentences = source.sentences.enumerated().filter { selection.contains($0.offset) }.map(\.element)
        return sentences.isEmpty ? source : SourceUnit(id: source.id, full: source.full, sentences: sentences)
    }

    func ladder(_ fold: FoldResult) -> [String: Any] {
        let evidence = fold.citations.compactMap { Int($0.id.sentenceID) }
        if fold.provenance == .firstSentence, let index = evidence.first, ranges.indices.contains(index) {
            let range = ranges[index]
            let prefix = Array(fold.topic)
            var covered = 0
            let topicCount = range.prefix { index in
                defer {
                    covered += tokenText(tokens[index]).count + ((tokens[index]["s"] as? Int ?? 0) != 0 ? 1 : 0)
                }
                return covered < prefix.count
            }.count
            var words = range.map { tokens[$0].merging(["m": $0]) { _, new in new } }
            if !words.isEmpty { words[words.count - 1]["s"] = nil }
            let fullTopic = words.prefix(topicCount).map { tokenText($0) + (($0["s"] as? Int ?? 0) != 0 ? " " : "") }
                .joined().trimmingCharacters(in: .whitespacesAndNewlines)
            let topic = fullTopic == fold.topic
                ? words.prefix(topicCount).enumerated().map { index, word in
                    word.merging(["k": index]) { _, new in new }
                }
                : tokenize(fold.topic)
            return ["ev": evidence, "brief": words, "tn": words.count, "topic": topic]
        }
        return ladder(topic: fold.topic, takeaway: fold.takeaway, reason: fold.reason, evidence: evidence)
    }

    func translation(_ value: TranslationResult) -> [String: Any] {
        let original = value.fold
        let evidence = original?.citations.compactMap { Int($0.id.sentenceID) } ?? [0]
        var words: [[String: Any]] = []
        var sentences: [[Int]] = []
        for sentence in value.sentences {
            if !words.isEmpty {
                let previous = words[words.count - 1]["t"] as? String ?? ""
                if !previous.hasSuffix("。") && !previous.hasSuffix("！") && !previous.hasSuffix("？") {
                    words[words.count - 1]["s"] = 1
                }
            }
            let start = words.count
            words += tokenize(sentence.text)
            sentences.append([start, words.count])
        }
        let first = value.sentences.first?.text ?? ""
        let topic = original?.topic ?? String(first.split(maxSplits: 6, whereSeparator: \.isWhitespace).prefix(6).joined(separator: " ").prefix(48))
        return ["toks": words, "sents": sentences, "ev": evidence,
                "lad": ladder(topic: topic, takeaway: original?.takeaway ?? first, reason: original?.reason, evidence: evidence)]
    }

    private func ladder(topic: String, takeaway: String, reason: String?, evidence: [Int]) -> [String: Any] {
        let lead = tokenize(takeaway)
        var key = lead
        if let reason, !key.isEmpty {
            key[key.count - 1]["s"] = 1
            key += tokenize(reason)
        }
        var headline = tokenize(topic)
        let phrase = headline.map(tokenIdentity)
        let identities = lead.map(tokenIdentity)
        if !phrase.isEmpty, phrase.count <= identities.count,
           let start = (0...(identities.count - phrase.count)).first(where: {
               identities[$0..<($0 + phrase.count)].elementsEqual(phrase)
           }) {
            for i in headline.indices { headline[i]["k"] = start + i }
        }
        return ["ev": evidence, "brief": key, "tn": lead.count, "topic": headline]
    }

    private func tokenText(_ token: [String: Any]) -> String {
        if let plain = token["t"] as? String { return plain }
        return protectedTokens.first(where: { tokenIdentity($0.value) == tokenIdentity(token) })?.key ?? ""
    }

    private func tokenIdentity(_ token: [String: Any]) -> String {
        (token["t"] as? String ?? token["a"] as? String ?? token["x"] as? String ?? "").lowercased()
    }

    private func tokenize(_ text: String) -> [[String: Any]] {
        let literals = protectedTokens.keys.sorted { ($0.count, $0) > ($1.count, $1) }
            .map(NSRegularExpression.escapedPattern(for:))
        let expression = try! NSRegularExpression(pattern:
            (literals + [#"\s+"#, #"[\p{Han}\p{Hiragana}\p{Katakana}]"#, #"[\p{L}\p{M}\p{N}]+(?:['’][\p{L}\p{M}\p{N}]+)*"#, #"\X"#]).joined(separator: "|"))
        var result: [[String: Any]] = []
        for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            let part = String(text[range])
            if let token = protectedTokens[part] { result.append(token) }
            else if !part.allSatisfy(\.isWhitespace) { result.append(["t": part]) }
            else if !result.isEmpty { result[result.count - 1]["s"] = 1 }
        }
        return result
    }
}

struct ReaderGeneratedContent: Codable {
    var folds: [String: FoldResult] = [:]
    var translations: [String: [String: TranslationResult]] = [:]

    func apply(to page: inout ReaderPage) {
        let original = page
        guard var units = page.payload["units"] as? [String: [String: Any]],
              var meta = page.payload["meta"] as? [String: Any] else { return }
        let base = meta["lang"] as? String ?? "en"
        var languages = meta["langs"] as? [String] ?? []
        var names = page.payload["langs"] as? [String: String] ?? [:]
        for id in Set(folds.keys).union(translations.keys) {
            guard var unit = units[id], let passage = try? ReaderPassage(unitID: id, page: original) else { continue }
            var variants = unit["tr"] as? [String: [String: Any]] ?? [:]
            if let fold = folds[id] {
                let originalEvidence = (unit["lad"] as? [String: Any])?["ev"]
                for language in Array(variants.keys) where variants[language]?["ev"] == nil {
                    variants[language]?["ev"] = originalEvidence
                }
                var ladder = passage.ladder(fold)
                ladder["role"] = (unit["lad"] as? [String: Any])?["role"]
                unit["lad"] = ladder
            }
            for (language, result) in translations[id] ?? [:] where language != base {
                variants[language] = passage.translation(result)
                for code in [base, language] where !languages.contains(code) { languages.append(code) }
                names[language] = Locale(identifier: language).localizedString(forIdentifier: language) ?? language
            }
            if !variants.isEmpty { unit["tr"] = variants }
            units[id] = unit
        }
        meta["langs"] = languages
        page.payload["meta"] = meta
        page.payload["units"] = units
        if !names.isEmpty { page.payload["langs"] = names }
    }
}
