import Foundation

struct ReaderPage {
    private static let payloadTag = try! NSRegularExpression(
        pattern: #"<script\b(?=[^>]*\bid\s*=\s*["']paper-data["'])(?=[^>]*\btype\s*=\s*["']application/json["'])[^>]*>([\s\S]*?)</script\s*>"#,
        options: .caseInsensitive
    )

    private static let bundledScript = try! NSRegularExpression(
        pattern: #"<script>[\s\S]*?</script>"#, options: .caseInsensitive
    )

    var payload: [String: Any]
    var documentID: String { (payload["meta"] as? [String: Any])?["id"] as? String ?? "" }

    init(html: String) throws {
        guard let range = Self.match(Self.payloadTag, in: html),
              let json = try? JSONSerialization.jsonObject(with: Data(html[range].utf8)),
              let parsed = json as? [String: Any],
              let meta = parsed["meta"] as? [String: Any],
              let id = meta["id"] as? String, !id.isEmpty,
              let title = meta["title"] as? String, !title.isEmpty,
              parsed["units"] is [String: Any], parsed["chunks"] is [[String: Any]],
              parsed["atoms"] is [String: Any], parsed["blocks"] is [[String: Any]] else {
            throw ReaderError.unsupportedDocument
        }
        self.payload = parsed
    }

    init(payload: [String: Any]) {
        self.payload = payload
    }

    func render(template: String, sanitizer: String, mermaidSource: String, mobileScript: String? = nil, touchCSS: String? = nil) throws -> String {
        guard let content = Self.match(Self.payloadTag, in: template) else {
            throw ReaderError.resources
        }
        let templatePage = try Self(html: template)
        var data = payload
        data["app"] = false
        data["katex"] = templatePage.payload["katex"]
        data["mermaid"] = templatePage.payload["mermaid"]
        let languageNames = templatePage.payload["langs"] as? [String: String] ?? [:]
        data["langs"] = languageNames.merging(data["langs"] as? [String: String] ?? [:]) { _, incoming in incoming }
        // A saved page may include executable PDF.js bytes. Native PDFKit handles originals.
        data["pdf"] = nil
        data["pdfjs"] = nil
        data["pdfAt"] = nil
        let json = try Self.json(data).replacingOccurrences(of: "<", with: #"\u003c"#)
        var html = template
        html.replaceSubrange(content, with: json)
        let title = (data["meta"] as? [String: Any])?["title"] as? String ?? "TextFold"
        if let titleRange = html.range(of: #"<title>[^<]*</title>"#, options: .regularExpression) {
            html.replaceSubrange(titleRange, with: "<title>" + Self.escape(title) + "</title>")
        }
        let paperInit = "  const D = JSON.parse(document.getElementById('paper-data').textContent);"
        guard let paperInitRange = html.range(of: paperInit, options: .backwards) else { throw ReaderError.resources }
        html.replaceSubrange(paperInitRange, with: sanitizer + "\n  const D = sanitizePaper(JSON.parse(document.getElementById('paper-data').textContent));")
        try Self.replace("u.lad.ev.filter((s) => s < z.sents.length)",
                         with: "(z.ev || u.lad.ev).filter((s) => s < z.sents.length)", in: &html)
        if let mobileScript {
            try Self.replace("  if (!D.app && AVAIL.length < 2) document.querySelector('.langpick').remove();",
                             with: "", in: &html)
            try Self.replace("    const was = popNote && popNote.id === n.id",
                             with: "    if (mobileEditNote(n)) return;\n    const was = popNote && popNote.id === n.id", in: &html)
            try Self.replace("    if (!D.app) {   // a page made to share",
                             with: "    if (!D.app && !window.textfoldSend) {   // a page made to share", in: &html)
            let request = "answered = await post('/api/ask',"
            try Self.replace(request,
                with: "answered = await mobileAsk(note, q, done, qlang, mine); if (!answered) answered = await post('/api/ask',",
                in: &html)
            try Self.replace("    notes = notes.filter((x) => x.id !== answered.id).concat([answered]);",
                             with: "    if (mine.ctl.signal.aborted) return;\n    await saveNote(answered);\n    await window.textfoldSave(NOTES_KEY, JSON.stringify(notes)).catch(() => {});",
                             in: &html)
            try Self.replace("    post('/api/ask/stop', { req: a.req }).catch(() => {});",
                             with: "    window.textfoldSend('cancelAsk', a.req).catch(() => {});", in: &html)
            try Self.replace("    selbar.hidden = false;",
                             with: "    mobileSelection(anchors);\n    selbar.hidden = false;", in: &html)
            try Self.replace("    go(unitBox(uid), from);",
                             with: "    mobileSource(uid);\n    go(unitBox(uid), from);", in: &html)
            try Self.replace("        (last && x.next", with: "        mobileCitations(x) + (last && x.next", in: &html)
            let hook = "  loadNotes();\n  try { if (PDF_OK"
            guard let insertion = html.range(of: hook, options: .backwards) else { throw ReaderError.resources }
            html.insert(contentsOf: mobileScript, at: insertion.lowerBound)
            let oldNoteLink = #"return `${base}#n=${n.id}`;"#
            let mobileNoteLink = #"return `textfold://open?paper=${encodeURIComponent(D.meta.id)}&n=${encodeURIComponent(n.id)}&lang=${encodeURIComponent(lang)}`;"#
            if let noteLink = html.range(of: oldNoteLink, options: .backwards) {
                html.replaceSubrange(noteLink, with: mobileNoteLink)
            }
        }
        // Only bundled scripts can reach this step. The payload is script-safe JSON.
        let nonce = UUID().uuidString
        let scripts = Self.bundledScript.matches(in: html, range: NSRange(html.startIndex..., in: html))
        guard !scripts.isEmpty else { throw ReaderError.resources }
        for script in scripts.reversed() {
            let opening = NSRange(location: script.range.location, length: "<script>".utf16.count)
            guard let range = Range(opening, in: html) else { throw ReaderError.resources }
            let mermaidPrefix = #""use strict";var __esbuild_esm_mermaid"#
            if html[range.upperBound...].hasPrefix(mermaidPrefix), let full = Range(script.range, in: html) {
                html.replaceSubrange(full, with: "<script nonce=\"\(nonce)\" src=\"\(mermaidSource)\"></script>")
            } else {
                html.replaceSubrange(range, with: "<script nonce=\"\(nonce)\">")
            }
        }
        guard let head = html.range(of: "<head>") else { throw ReaderError.resources }
        let rules = "default-src 'none'; script-src 'nonce-\(nonce)'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; media-src data: blob:; base-uri 'none'; form-action 'none'; frame-src 'none'; connect-src 'none'; object-src 'none';"
        let csp = #"<meta http-equiv="Content-Security-Policy" content=""# + rules + #"">"#
        let css = touchCSS.map { "<style>\($0)</style>" } ?? ""
        html.insert(contentsOf: csp, at: head.upperBound)
        if let endHead = html.range(of: "</head>") { html.insert(contentsOf: css, at: endHead.lowerBound) }
        return html
    }

    func archive() throws -> Data {
        var value = payload
        value["app"] = false
        let json = try Self.json(value).replacingOccurrences(of: "<", with: #"\u003c"#)
        return Data("""
        <!doctype html>
        <html><head><meta charset="utf-8"></head><body>
        <script type="application/json" id="paper-data">\(json)</script>
        </body></html>
        """.utf8)
    }

    static func json(_ value: Any) throws -> String {
        let bytes = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])
        return String(decoding: bytes, as: UTF8.self)
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func replace(_ text: String, with replacement: String, in html: inout String) throws {
        guard let range = html.range(of: text, options: .backwards) else { throw ReaderError.resources }
        html.replaceSubrange(range, with: replacement)
    }

    private static func match(_ pattern: NSRegularExpression, in html: String) -> Range<String.Index>? {
        guard let match = pattern.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)) else { return nil }
        return Range(match.range(at: 1), in: html)
    }
}

enum ReaderError: LocalizedError {
    case resources
    case unsupportedDocument
    case unsupportedFile
    case emptyText
    case missingDocument
    case invalidLink
    case invalidExport
    case sourceLanguage
    case importBusy

    var errorDescription: String? {
        switch self {
        case .resources: "The reader could not start. Rebuild TextFold with its bundled reader assets."
        case .unsupportedDocument: "This HTML does not contain a TextFold document. Export it from TextFold on your computer and try again."
        case .unsupportedFile: "Choose a TextFold HTML export, a Markdown or text file, or a PDF with selectable text."
        case .emptyText: "No readable text was found. For a scanned PDF, convert it on your computer and import the TextFold export."
        case .missingDocument: "This document is unavailable in your library. Import it or restore it from Recently Deleted."
        case .invalidLink: "This TextFold link is invalid. Copy it again from the reader."
        case .sourceLanguage: "Enter a language other than the original document language."
        case .importBusy: "Wait for the current import to finish, then try again."
        case .invalidExport: "The reader could not create the file. Try opening the document again."
        }
    }
}

struct ReaderLink: Equatable {
    var paper: String
    var fields: [String: String]

    init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "textfold", parts.host == "open",
              ["", "/"].contains(parts.path), parts.user == nil, parts.password == nil, parts.port == nil else {
            return nil
        }
        let known = ["paper", "u", "to", "s", "eq", "n", "t", "level", "lang"]
        var values: [String: String] = [:]
        for item in parts.queryItems ?? [] where known.contains(item.name) {
            guard values[item.name] == nil, let value = item.value, value.count <= 128,
                  value.range(of: #"^[a-zA-Z0-9_.~-]+$"#, options: .regularExpression) != nil else { return nil }
            values[item.name] = value
        }
        guard let paper = values.removeValue(forKey: "paper") else { return nil }
        if let level = values["level"], !["topic", "takeaway", "key", "brief", "full"].contains(level) { return nil }
        if let turn = values["t"], turn.range(of: #"^[0-9]{1,3}$"#, options: .regularExpression) == nil { return nil }
        self.paper = paper
        self.fields = values
    }

    var fragment: String {
        let keys = fields["n"] != nil ? ["n", "t", "level", "lang"] : ["u", "to", "s", "eq", "level", "lang"]
        return keys.compactMap { key in fields[key].map { value in "\(key)=\(value)" } }.joined(separator: "&")
    }
}
