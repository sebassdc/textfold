import SwiftUI
import TextFoldAnnotations
import TextFoldDuoLayout
import TextFoldIntelligence
import TextFoldNativeBlocks
import UniformTypeIdentifiers

struct NativeReaderHost: View {
    let library: NativeLibrary
    let entry: NativeEntry
    let settings: ModelSettings
    let keychain: ProviderKeychain
    let preference: DuoReaderPreference
    let incomingLink: NativeReaderLink?

    @State private var opened: OpenDocument?
    @State private var error: String?

    var body: some View {
        Group {
            if let opened {
                NativeReader(library: library, opened: opened, settings: settings, keychain: keychain, preference: preference,
                             incomingLink: incomingLink)
                    .id(entry.id)
            } else if let error {
                ContentUnavailableView("Can’t open document", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                ProgressView("Opening document…")
            }
        }
        .task(id: entry.id) {
            do { opened = try await library.open(entry.id) }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct NativeReader: View {
    private enum Sheet: String, Identifiable {
        case outline, search, original, intelligence
        var id: String { rawValue }
    }

    private enum Export: String {
        case rich, notes, obsidian, original, desktop
    }

    let library: NativeLibrary
    let opened: OpenDocument
    let settings: ModelSettings
    let keychain: ProviderKeychain
    let preference: DuoReaderPreference
    let incomingLink: NativeReaderLink?

    @State private var reading: NativeReadingState
    @State private var pane: DuoReaderPane?
    @State private var originalTab = false
    @State private var sheet: Sheet?
    @State private var search = ""
    @State private var position = ScrollPosition(idType: String.self)
    @State private var annotationsByAnchor: [String: [Annotation]] = [:]
    @State private var activeNoteID: String?
    @State private var editingNote: Annotation?
    @State private var saveTask: Task<Void, Never>?
    @State private var noteDraft: NoteAnchor?
    @State private var focusedAsk: Annotation?
    @State private var refreshNotes = 0
    @State private var importingNotes = false
    @State private var shownAskHistory: [TextFoldAnnotations.AskTurn] = []
    @State private var wholeDocument = false
    @State private var engine: IntelligenceEngine?
    @State private var error: String?
    @State private var exporting = false
    @State private var exported: NativeExportFile?
    @GestureState private var pinch: NativeReadingPinch?
    @State private var retainPinchAnchor = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ScaledMetric(relativeTo: .body) private var baseSize = 18

    init(library: NativeLibrary, opened: OpenDocument, settings: ModelSettings, keychain: ProviderKeychain,
         preference: DuoReaderPreference, incomingLink: NativeReaderLink?) {
        self.library = library
        self.opened = opened
        self.settings = settings
        self.keychain = keychain
        self.preference = preference
        self.incomingLink = incomingLink
        var saved = opened.state
        if saved.unitID.flatMap({ opened.document.units[$0] }) == nil {
            saved.unitID = opened.document.unitOrder.first
            saved.sentence = nil
        }
        saved.scale = min(1.65, max(0.75, saved.scale))
        _reading = State(initialValue: saved)
    }

    private var document: NativeDocument { opened.document }
    private var unit: NativeDocument.Unit? { reading.unitID.flatMap { document.units[$0] } }
    private var language: String { reading.language ?? document.sourceLanguage }
    private var sources: [SourceUnit] { unit.map { [document.source($0)].filter { !$0.sentences.isEmpty } } ?? [] }
    private var languages: [String] {
        let embedded = document.units.values.flatMap { $0.tr?.keys.map { $0 } ?? [] }
        return Set(embedded + Array(reading.translations.keys)).subtracting([document.sourceLanguage]).sorted()
    }

    var body: some View {
        DuoReaderLayout(selection: $pane, preference: preference) {
            reader
        } evidence: {
            companion
        } notes: {
            AnnotationsList(store: opened.notes, newAnchor: currentAnchor, onOpen: openNote)
                .id(refreshNotes)
        }
        .navigationTitle(opened.entry.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { readerTools }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { controls }
        .sheet(item: $sheet) { item in
            NavigationStack {
                sheetContent(item)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { sheet = nil } } }
            }
        }
        .sheet(isPresented: Binding(get: { noteDraft != nil }, set: { if !$0 { noteDraft = nil } })) {
            if let noteDraft {
                NavigationStack {
                    AnnotationEditor(store: opened.notes, adding: noteDraft) { _ in refreshNotes += 1 }
                }
            }
        }
        .sheet(item: $editingNote) { note in
            NavigationStack {
                AnnotationEditor(store: opened.notes, editing: note) { _ in refreshNotes += 1 }
            }
        }
        .fileExporter(isPresented: $exporting, document: exported, contentType: exported?.type ?? .data,
                      defaultFilename: exported?.name) { result in
            if case .failure(let error) = result { self.error = error.localizedDescription }
        }
        .alert("TextFold", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
        .fileImporter(isPresented: $importingNotes, allowedContentTypes: [.json]) { result in
            Task { await importNotes(result) }
        }
        .onChange(of: reading) { _, value in save(value) }
        .task { await observeAnnotations() }
        .task(id: incomingLink?.id) { await followLink() }
    }

    private var reader: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 9) {
                    title
                    annotationMarks(at: Self.paperAnchor)
                }
                .id(Self.paperAnchor)
                ForEach(opened.richBlocks.blocks) { block in
                    let id = block.anchor ?? "block-\(block.id)"
                    VStack(alignment: .leading, spacing: 9) {
                        row(block)
                        annotationMarks(at: id)
                    }
                    .id(id)
                }
                ForEach(document.unitOrder.filter { id in !renderedIDs.contains(id) }, id: \.self) { id in
                    if let unit = document.units[id] {
                        VStack(alignment: .leading, spacing: 9) {
                            unitRow(unit)
                            annotationMarks(at: id)
                        }
                        .id(id)
                    }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 22)
            .padding(.vertical, 28)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition($position, anchor: .top)
        .onChange(of: position.viewID(type: String.self)) { _, id in
            if !retainPinchAnchor, pinch == nil, position.isPositionedByUser, let id, document.units[id] != nil, id != reading.unitID {
                reading.unitID = id
                reading.sentence = nil
                activeNoteID = nil
            }
        }
        .onAppear {
            if opened.state.unitID != nil, let id = reading.unitID, position.viewID == nil {
                position.scrollTo(id: id, anchor: .top)
            }
        }
        .onScrollPhaseChange { _, phase in
            if phase == .tracking, pinch == nil { retainPinchAnchor = false }
        }
        .simultaneousGesture(MagnifyGesture()
            .onChanged { _ in retainPinchAnchor = true }
            .updating($pinch) { value, preview, _ in
                preview = NativeReadingPinch(from: reading.level, magnification: value.magnification)
            }
            .onEnded { value in
                let destination = NativeReadingPinch(from: reading.level, magnification: value.magnification)
                setLevel(destination.nearest)
            })
        .background(Color(uiColor: .systemBackground))
    }

    private var renderedIDs: Set<String> { Set(opened.richBlocks.blocks.compactMap(\.unitID)) }

    private var title: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(opened.entry.displayTitle)
                .font(.system(.largeTitle, design: .serif, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if let authors = document.meta.authors, !authors.isEmpty {
                Text(authors.joined(separator: ", ")).font(.subheadline).foregroundStyle(.secondary)
            }
            if document.meta.native_coverage == "abstract" {
                Text("Abstract").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func row(_ block: TextFoldNativeDocument.Block) -> some View {
        if let id = block.unitID, let unit = document.units[id] {
            unitRow(unit, block: block)
        } else {
            TextFoldNativeBlockView(block: block, document: opened.richBlocks, asset: localAsset, onNavigate: jump)
        }
    }

    private func unitRow(_ unit: NativeDocument.Unit, block: TextFoldNativeDocument.Block? = nil) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if let pinch, !reduceMotion, pinch.lower != pinch.upper {
                ReadingLevelBlend(progress: pinch.fraction) {
                    unitText(unit, block: block, level: pinch.lower)
                        .opacity(1 - pinch.fraction)
                        .accessibilityHidden(pinch.nearest != pinch.lower)
                    unitText(unit, block: block, level: pinch.upper)
                        .opacity(pinch.fraction)
                        .accessibilityHidden(pinch.nearest != pinch.upper)
                }
                .clipped()
                .allowsHitTesting(false)
            } else {
                unitText(unit, block: block, level: reduceMotion ? reading.level : pinch?.lower ?? reading.level)
            }
            if reading.unitID == unit.id {
                ViewThatFits {
                    HStack(spacing: 14) { unitActions }
                    VStack(alignment: .leading, spacing: 8) { unitActions }
                }
                .font(.footnote)
                .buttonStyle(.borderless)
                if let selected = reading.sentence,
                   let sentence = document.source(unit).sentences.first(where: { $0.id == String(selected) }) {
                    Label(sentence.text, systemImage: "text.quote")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Selected source sentence. \(sentence.text)")
                }
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
            if reading.unitID != unit.id {
                reading.unitID = unit.id
                reading.sentence = nil
                activeNoteID = nil
            }
        }
        .accessibilityAction(named: "Select passage") {
            reading.unitID = unit.id
            reading.sentence = nil
            activeNoteID = nil
        }
    }

    @ViewBuilder
    private func unitText(_ unit: NativeDocument.Unit, block: TextFoldNativeDocument.Block?, level: ReadingLevel) -> some View {
        if let override = generatedText(unit, at: level) {
            Text(override)
                .font(.system(size: baseSize * reading.scale, design: .serif))
                .textSelection(.enabled)
        } else if let block {
            let tokens = document.tokens(unit, at: level, language: language).map {
                TextFoldNativeDocument.Token(text: $0.t, atomID: $0.a, tex: $0.x, font: $0.f, spaceAfter: $0.spaceAfter)
            }
            TextFoldNativeBlockView(block: block, document: opened.richBlocks, tokens: tokens, asset: localAsset, onNavigate: jump)
                .font(.system(size: baseSize * reading.scale, design: .serif))
                .lineSpacing(5)
                .textSelection(.enabled)
        } else {
            Text(document.text(document.tokens(unit, at: level, language: language)))
                .font(.system(size: baseSize * reading.scale, design: .serif))
                .textSelection(.enabled)
        }
    }

    @ViewBuilder private var unitActions: some View {
        Button("Evidence", systemImage: "text.quote") { showEvidence() }
        Button("Add note", systemImage: "square.and.pencil") { noteDraft = currentAnchor }
        Button("Ask", systemImage: "sparkle.magnifyingglass") { showIntelligence() }
    }

    private var controls: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 6) {
                ForEach(ReadingLevel.allCases) { level in
                    Button { setLevel(level) } label: {
                        Text(level.label)
                            .font(.caption.weight(reading.level == level ? .semibold : .regular))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .background(reading.level == level ? Color.accentColor.opacity(0.17) : .clear, in: Capsule())
                    .accessibilityAddTraits(reading.level == level ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12)
        }
        .background(.regularMaterial)
    }

    private var readerTools: some View {
        Menu {
            Button("Sections", systemImage: "list.bullet.indent") { sheet = .outline }
            Button("Find in document", systemImage: "magnifyingglass") { sheet = .search }
            Button("Evidence", systemImage: "text.quote") { showEvidence() }
            Button("Original", systemImage: "doc") { sheet = .original }
            Button("Annotations", systemImage: "note.text") { pane = .notes }
            Button("Import annotations", systemImage: "square.and.arrow.down") { importingNotes = true }
            Button("Reader", systemImage: "book") { pane = .reader }
            if !languages.isEmpty {
                Picker("Reading language", selection: Binding(get: { language }, set: { reading.language = $0 })) {
                    ForEach([document.sourceLanguage] + languages, id: \.self) { code in
                        Text(Locale.current.localizedString(forIdentifier: code) ?? code).tag(code)
                    }
                }
            }
            Menu("Text size", systemImage: "textformat.size") {
                Button("Larger text", systemImage: "plus.magnifyingglass") { reading.scale = min(1.65, reading.scale + 0.1) }
                Button("Smaller text", systemImage: "minus.magnifyingglass") { reading.scale = max(0.75, reading.scale - 0.1) }
                Button("Reset text size", systemImage: "arrow.counterclockwise") { reading.scale = 1 }
            }
            Button("Fold, Translate, or Ask", systemImage: "sparkles") { showIntelligence() }
            Button("Fold or translate entire document", systemImage: "doc.text") {
                showIntelligence(wholeDocument: true)
            }
            Menu("Export", systemImage: "square.and.arrow.up") {
                Button("TextFold document JSON") { export(.rich) }
                Button("Notes JSON") { export(.notes) }
                Button("Notes for Obsidian") { export(.obsidian) }
                if opened.original != nil { Button("Original file") { export(.original) } }
                if opened.entry.bundleID != nil { Button("Desktop annotation edits") { export(.desktop) } }
            }
        } label: { Label("Reader actions", systemImage: "ellipsis.circle") }
    }

    @ViewBuilder private var companion: some View {
        VStack(spacing: 0) {
            Picker("Source panel", selection: $originalTab) {
                Text("Evidence").tag(false)
                Text("Original").tag(true)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            if originalTab { original }
            else { evidence }
        }
        .background(Color(uiColor: .secondarySystemBackground))
    }

    private var evidence: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let unit {
                    let source = document.source(unit)
                    let cited = Set(reading.folds[unit.id]?.citations.compactMap { Int($0.id.sentenceID) }
                                    ?? document.evidence(unit))
                    Text("Source sentences").font(.headline).accessibilityAddTraits(.isHeader)
                    if let model = reading.folds[unit.id]?.provenance, case .model(let name) = model {
                        Text("Fold by \(name)").font(.caption).foregroundStyle(.secondary)
                    } else if let model = unit.lad?.model, !model.isEmpty {
                        Text(model == "local" ? "Local fold" : "Fold by \(model)").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(source.sentences) { sentence in
                        let index = Int(sentence.id)
                        VStack(alignment: .leading, spacing: 6) {
                            if index.map(cited.contains) == true {
                                Label("Evidence", systemImage: "text.quote").font(.caption.weight(.medium))
                                    .foregroundStyle(Color.accentColor)
                            }
                            Button {
                                reading.sentence = index
                            } label: {
                                Text(sentence.text).font(.system(.body, design: .serif))
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            if index != nil, index == reading.sentence {
                                HStack {
                                    Button("Show in reader") { showSentence(unit.id, index) }
                                    Button("Add note") {
                                        noteDraft = document.anchor(unit, level: .full, sentence: index,
                                                                    language: document.sourceLanguage, displayed: sentence.text)
                                    }
                                }
                                .font(.caption)
                                .buttonStyle(.borderless)
                            }
                        }
                        .padding(10)
                        .background(index != nil && reading.sentence == index
                                    ? Color.accentColor.opacity(0.12) : Color(uiColor: .systemBackground),
                                    in: RoundedRectangle(cornerRadius: 10))
                    }
                    ForEach(Array((document.edges ?? []).filter { $0.f == unit.id && $0.t != nil }.enumerated()), id: \.offset) { _, link in
                        if let target = link.t {
                            Button(link.rel?.capitalized ?? "Related passage", systemImage: "arrow.turn.down.right") { jump(target) }
                        }
                    }
                } else {
                    ContentUnavailableView("Select a passage", systemImage: "text.quote")
                }
            }
            .padding()
        }
    }

    @ViewBuilder private var original: some View {
        if let url = opened.original {
            OriginalDocumentView(url: url, location: unit.flatMap { document.pdfmap?[$0.id] })
        } else if let url = document.meta.url {
            VStack(spacing: 12) {
                Text("Source page").font(.headline)
                Link(url.host ?? "Open original", destination: url)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView("Original file unavailable", systemImage: "doc", description: Text("Import the original file or a desktop transfer folder to view it here."))
        }
    }

    @ViewBuilder private func sheetContent(_ item: Sheet) -> some View {
        switch item {
        case .outline:
            List(document.chunks) { section in
                Button(section.title.isEmpty ? "Introduction" : section.title) {
                    sheet = nil
                    jump(section.id)
                }
                .padding(.leading, CGFloat(min(3, max(0, (section.level ?? 2) - 2))) * 12)
            }
            .navigationTitle("Sections")
        case .search:
            let matches = document.search(search, language: language) { unit, level, code in
                generatedText(unit, at: level, in: code)
            }
            List(matches) { result in
                Button {
                    sheet = nil
                    reading.level = result.level
                    reading.language = result.language
                    jump(result.id)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(result.unit.chunk.flatMap { document.sectionTitles[$0] } ?? "Passage").font(.headline)
                        Text(result.text).lineLimit(4)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .overlay {
                if !search.isEmpty && matches.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
            .searchable(text: $search, prompt: "Find a word or phrase")
            .navigationTitle("Find")
        case .original:
            original.navigationTitle("Original")
        case .intelligence:
            if let engine {
                VStack(spacing: 0) {
                    if !shownAskHistory.isEmpty {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(shownAskHistory.indices, id: \.self) { index in
                                    Text(shownAskHistory[index].question).font(.headline)
                                    Text(shownAskHistory[index].answer)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                        }
                        .frame(maxHeight: 168)
                    }
                    IntelligenceActionsView(
                        engine: engine, documentID: document.meta.id, units: wholeDocument ? document.documentSources : sources, folds: reading.folds,
                        history: askHistory, allowsQuestions: !wholeDocument,
                        onFold: { result in
                            if result.provenance != .firstSentence || document.units[result.unitID]?.lad?.model == nil {
                                reading.folds[result.unitID] = result
                            }
                        },
                        onTranslation: { result in
                            reading.translations[result.language, default: [:]][result.unitID] = result
                            reading.language = result.language
                        },
                        onAnswer: storeAnswer,
                        onCitation: { source in
                            sheet = nil
                            showSentence(source.id.unitID, Int(source.id.sentenceID))
                        }
                    )
                }
                .navigationTitle(wholeDocument ? "Entire document" : "Reading tools")
            }
        }
    }

    private var askHistory: [TextFoldIntelligence.AskTurn] {
        (focusedAsk?.turns ?? []).map { .init(question: $0.question, answer: $0.answer) }
    }

    private var currentAnchor: NoteAnchor {
        guard let unit else { return .paper(language: language, level: reading.level.rawValue) }
        if let sentence = reading.sentence,
           let source = document.source(unit).sentences.first(where: { $0.id == String(sentence) }) {
            return document.anchor(unit, level: .full, sentence: sentence,
                                   language: document.sourceLanguage, displayed: source.text)
        }
        let displayed = generatedText(unit, at: reading.level) ?? document.text(document.tokens(unit, at: reading.level, language: language))
        return document.anchor(unit, level: reading.level, sentence: reading.sentence, language: language, displayed: displayed)
    }

    private func setLevel(_ level: ReadingLevel) {
        guard reading.level != level else { return }
        reading.level = level
        if let id = reading.unitID { position.scrollTo(id: id, anchor: .top) }
    }

    private func jump(_ anchor: String) {
        if document.units[anchor] != nil {
            reading.unitID = anchor
        } else if let first = document.chunks.first(where: { $0.id == anchor })?.units.first,
                  document.units[first] != nil {
            reading.unitID = first
        }
        reading.sentence = nil
        if pane == .notes || pane == .evidence { pane = nil }
        activeNoteID = nil
        position.scrollTo(id: anchor, anchor: .top)
    }

    private func showSentence(_ id: String, _ index: Int?) {
        jump(id)
        reading.level = .full
        reading.language = document.sourceLanguage
        reading.sentence = index
    }

    private func showEvidence() {
        originalTab = false
        pane = .evidence
    }

    static let paperAnchor = "textfold-document-title"

    struct AnnotationDestination: Equatable {
        let row: String
        let unit: String?
        var sentence: Int? = nil
    }

    static func destination(for anchor: NoteAnchor, in document: NativeDocument,
                            equationIDs: Set<String>, sectionIDs: Set<String>) -> AnnotationDestination? {
        if anchor.on == "paper" { return AnnotationDestination(row: paperAnchor, unit: nil) }
        if let id = anchor.unit, let unit = document.units[id] {
            let sentenceIDs = Set(document.source(unit).sentences.map(\.id))
            let sentence = anchor.lost == nil
                ? anchor.sentences?.first { sentenceIDs.contains(String($0)) } : nil
            let equation = anchor.lost == nil ? anchor.equation : nil
            let row = equation.flatMap { equationIDs.contains($0) ? $0 : nil } ?? id
            return AnnotationDestination(row: row, unit: id, sentence: sentence)
        }
        if let id = anchor.section, sectionIDs.contains(id) {
            let first = document.chunks.first { $0.id == id }?.units.first { document.units[$0] != nil }
            return AnnotationDestination(row: id, unit: first)
        }
        return nil
    }

    private func openNote(_ note: Annotation) {
        if let target = Self.destination(for: note.anchor, in: document,
                                         equationIDs: equationIDs, sectionIDs: sectionIDs) {
            if let id = target.unit {
                reading.unitID = id
                reading.sentence = target.sentence
            }
            activeNoteID = note.id
            if pane == .notes || pane == .evidence { pane = nil }
            position.scrollTo(id: target.row, anchor: .top)
        } else if note.kind != .ask {
            error = "This annotation’s passage is unavailable."
        }
        if note.kind == .ask { showIntelligence(thread: note) }
    }

    private var equationIDs: Set<String> {
        Set(opened.richBlocks.blocks.filter { $0.kind == "eq" }.compactMap(\.anchor))
    }

    private var sectionIDs: Set<String> {
        Set(opened.richBlocks.blocks.filter { $0.kind == "h" }.compactMap(\.anchor))
    }

    @ViewBuilder
    private func annotationMarks(at row: String) -> some View {
        ForEach(annotationsByAnchor[row] ?? []) { note in
            let description = Self.annotationDescription(note)
            Button {
                openNote(note)
                if note.kind != .ask { editingNote = note }
            } label: {
                Label(description, systemImage: note.kind == .ask ? "sparkle.magnifyingglass" : "note.text")
                    .font(.footnote)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color.accentColor.opacity(activeNoteID == note.id ? 0.23 : 0.10),
                                in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(description)
            .accessibilityHint(note.kind == .ask ? "Opens the saved conversation" : "Opens the annotation editor")
            .accessibilityAddTraits(activeNoteID == note.id ? .isSelected : [])
            .accessibilityIdentifier("reader-annotation-\(note.id)")
        }
    }

    static func annotationDescription(_ note: Annotation) -> String {
        let kind: String
        switch note.kind {
        case .ask: kind = "Saved question"
        case .highlight: kind = "Highlight"
        case .note: kind = "Note"
        }
        let quote = note.anchor.shown?.exact ?? note.anchor.quote.exact
        let summary = [note.turns.first?.question ?? "", note.text, quote]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return [kind, summary, note.anchor.lost == nil ? nil : "Original passage unavailable"]
            .compactMap { $0 }.joined(separator: ". ")
    }

    private func observeAnnotations() async {
        // The notes store atomically replaces the file, so watch its parent directory.
        let descriptor = open(opened.directory.path, O_EVTONLY)
        guard descriptor >= 0 else {
            await reloadAnnotations()
            return
        }
        let changes = AsyncStream<Void>(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write,
                                                                   queue: .global())
            source.setEventHandler { continuation.yield(()) }
            source.setCancelHandler { close(descriptor) }
            continuation.onTermination = { _ in source.cancel() }
            source.resume()
            continuation.yield(())
        }
        for await _ in changes { await reloadAnnotations() }
    }

    private func reloadAnnotations() async {
        do {
            let notes = try await opened.notes.load()
            guard !Task.isCancelled else { return }
            let equations = equationIDs
            let sections = sectionIDs
            var marks: [String: [Annotation]] = [:]
            for note in notes.notes {
                if let target = Self.destination(for: note.anchor, in: document,
                                                 equationIDs: equations, sectionIDs: sections) {
                    marks[target.row, default: []].append(note)
                }
            }
            if marks != annotationsByAnchor { annotationsByAnchor = marks }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func showIntelligence(thread: Annotation? = nil, wholeDocument: Bool = false) {
        do {
            let provider = try settings.makeProvider(keychain: keychain)
            self.wholeDocument = wholeDocument
            focusedAsk = thread
            shownAskHistory = thread?.turns ?? []
            engine = IntelligenceEngine(resultsDirectory: opened.directory.appendingPathComponent("intelligence"), provider: provider)
            sheet = .intelligence
        } catch { self.error = error.localizedDescription }
    }

    private func storeAnswer(_ answer: AskAnswer) {
        let turn = TextFoldAnnotations.AskTurn(fields: [
            "q": .string(answer.turn.question), "a": .string(answer.turn.answer), "model": .string(answer.model),
            "lang": .string(language), "at": .string(ISO8601DateFormatter().string(from: .now)),
            "cites": .array(answer.citations.map { .string($0.id.unitID) })
        ])
        var note = focusedAsk ?? Annotation(kind: .ask, anchor: currentAnchor)
        note.turns += [turn]
        focusedAsk = note
        let saved = note
        Task {
            do {
                _ = try await opened.notes.put(saved)
                refreshNotes += 1
            } catch { self.error = error.localizedDescription }
        }
    }

    private func generatedText(_ unit: NativeDocument.Unit, at level: ReadingLevel, in requestedLanguage: String? = nil) -> String? {
        let language = requestedLanguage ?? self.language
        if let translated = reading.translations[language]?[unit.id] {
            switch level {
            case .full: return translated.sentences.map(\.text).joined(separator: " ")
            case .brief:
                let cited = Set((reading.folds[unit.id]?.citations.compactMap { Int($0.id.sentenceID) }) ?? document.evidence(unit))
                return translated.sentences.filter { Int($0.id).map(cited.contains) == true }.map(\.text).joined(separator: " ")
            case .key: return translated.fold?.key ?? translated.sentences.first?.text
            case .takeaway: return translated.fold?.takeaway ?? translated.sentences.first?.text
            case .topic: return translated.fold?.topic ?? translated.sentences.first?.text
            }
        }
        guard language == document.sourceLanguage, let fold = reading.folds[unit.id] else { return nil }
        switch level {
        case .full: return nil
        case .brief: return fold.brief
        case .key: return fold.key
        case .takeaway: return fold.takeaway
        case .topic: return fold.topic
        }
    }

    private func save(_ value: NativeReadingState) {
        let previous = saveTask
        saveTask = Task {
            await previous?.value
            do { try await library.save(value, for: opened.entry.id) }
            catch { self.error = error.localizedDescription }
        }
    }

    private func importNotes(_ result: Result<URL, Error>) async {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            _ = try await opened.notes.importJSON(Data(contentsOf: url))
            refreshNotes += 1
            pane = .notes
        } catch { self.error = error.localizedDescription }
    }

    private func followLink() async {
        guard let incomingLink else { return }
        do {
            if let id = incomingLink.note {
                let notes = try await opened.notes.load()
                guard let note = notes.notes.first(where: { $0.id == id }) else { throw NativeError.missingDocument }
                openNote(note)
            } else if let id = incomingLink.unit {
                jump(id)
            }
        } catch { self.error = error.localizedDescription }
    }

    private func localAsset(_ reference: String) -> Data? {
        guard let bundleID = opened.entry.bundleID, !reference.hasPrefix("data:") else { return nil }
        let desktopName = reference.components(separatedBy: "/").last?
            .replacingOccurrences(of: #"[^\p{L}\p{N}_.-]"#, with: "_", options: .regularExpression) ?? ""
        var candidates: [String] = []
        if !desktopName.isEmpty, desktopName != ".", desktopName != ".." {
            candidates = ["img/" + desktopName, "img/" + desktopName + ".webp"]
        }
        if let decoded = reference.removingPercentEncoding {
            let name = decoded.replacingOccurrences(of: #"^(?:\./|/)+"#, with: "", options: .regularExpression)
            if !name.isEmpty, !name.contains(":"), !name.contains("\\"), !name.contains("?"), !name.contains("#"),
               !name.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) {
                candidates += [name, "figures/" + name, "assets/" + name]
            }
        }
        let folder = opened.directory.deletingLastPathComponent().appending(path: ".bundles", directoryHint: .isDirectory)
            .appending(path: bundleID, directoryHint: .isDirectory)
            .appending(path: "documents", directoryHint: .isDirectory)
            .appending(path: opened.entry.documentID, directoryHint: .isDirectory)
            .appending(path: "files", directoryHint: .isDirectory)
        for path in candidates {
            let candidate = folder.appending(path: path).resolvingSymlinksInPath()
            if candidate.pathComponents.starts(with: folder.resolvingSymlinksInPath().pathComponents),
               let bytes = try? Data(contentsOf: candidate, options: .mappedIfSafe) {
                return bytes
            }
        }
        return nil
    }

    private func export(_ format: Export) {
        Task {
            do {
                let id = opened.entry.documentID.replacingOccurrences(of: #"[^a-zA-Z0-9._-]"#, with: "-", options: .regularExpression)
                switch format {
                case .rich:
                    exported = NativeExportFile(data: try await library.richExport(opened.entry.id), type: .json, name: id + ".json")
                case .notes:
                    exported = NativeExportFile(data: try await opened.notes.exportJSON(), type: .json, name: id + ".notes.json")
                case .obsidian:
                    let notes = try await opened.notes.load()
                    let out = ObsidianExport.notes(notes, sectionTitles: document.sectionTitles)
                    let markdown = out.markdown.replacingOccurrences(of: "(textfold://open?", with: "(textfold-native://open?")
                    exported = NativeExportFile(data: Data(markdown.utf8),
                                                type: UTType(filenameExtension: "md") ?? .plainText, name: out.filename)
                case .original:
                    guard let url = opened.original else { throw NativeError.missingDocument }
                    exported = NativeExportFile(data: try Data(contentsOf: url),
                                                type: UTType(filenameExtension: url.pathExtension) ?? .data, name: url.lastPathComponent)
                case .desktop:
                    let notes = try await opened.notes.load()
                    let data = try await library.editsExport(opened, notes: notes)
                    exported = NativeExportFile(data: data, type: .json, name: id + ".mobile-edits.json")
                }
                exporting = true
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct NativeReadingPinch {
    private let start: ReadingLevel
    let nearest: ReadingLevel
    private let depth: Double

    init(from start: ReadingLevel, magnification: Double) {
        self.start = start
        nearest = start.zoomed(by: magnification)
        let offset = magnification.isFinite && magnification > 0 ? log(magnification) * 4 : 0
        depth = Self.clamp(Double(start.rawValue) + offset)
    }

    var lower: ReadingLevel { ReadingLevel(rawValue: Int(depth.rounded(.down))) ?? start }
    var upper: ReadingLevel { ReadingLevel(rawValue: Int(depth.rounded(.up))) ?? start }
    var fraction: Double { depth - Double(lower.rawValue) }

    private static func clamp(_ depth: Double) -> Double {
        min(Double(ReadingLevel.full.rawValue), max(Double(ReadingLevel.topic.rawValue), depth))
    }
}

private struct ReadingLevelBlend: Layout {
    let progress: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lower = subviews[0].sizeThatFits(proposal)
        let upper = subviews[1].sizeThatFits(proposal)
        return CGSize(width: max(lower.width, upper.width),
                      height: lower.height + (upper.height - lower.height) * progress)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, anchor: .topLeading, proposal: proposal)
        }
    }
}

struct NativeExportFile: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let data: Data
    let type: UTType
    let name: String

    init(data: Data, type: UTType, name: String) {
        self.data = data
        self.type = type
        self.name = name
    }

    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw NativeError.invalidDocument }
        self.init(data: bytes, type: configuration.contentType, name: configuration.file.filename ?? "document")
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
