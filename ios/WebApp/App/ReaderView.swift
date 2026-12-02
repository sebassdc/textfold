import PDFKit
import SwiftUI
import TextFoldDuoLayout

struct ReaderView: View {
    @State private var session: ReaderSession
    @State private var pane: DuoReaderPane?
    @State private var showingBookmarks = false
    @State private var showingSettings = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    private let openLink: (URL) -> Void

    init(entry: WebLibraryStore.Entry, store: WebLibraryStore, resources: ReaderResources,
         fragment: String, openLink: @escaping (URL) -> Void) {
        _session = State(initialValue: ReaderSession(entry: entry, store: store, resources: resources, fragment: fragment))
        self.openLink = openLink
    }

    var body: some View {
        @Bindable var session = session
        DuoReaderLayout(selection: $pane) {
            canvas
        } evidence: {
            sourcePane
        } notes: {
            notesPane
        }
        .ignoresSafeArea(session.laptop ? .keyboard : [], edges: .bottom)
        .background {
            if #available(iOS 27.1, *) {
                GeometryReader { geometry in
                    let horizontalDivision = geometry.reservedRegions(kind: .division).contains {
                        $0.frame.width > $0.frame.height
                    }
                    Color.clear.onChange(of: horizontalDivision, initial: true) { _, laptop in
                        session.laptop = laptop
                    }
                }.ignoresSafeArea(.keyboard, edges: .bottom)
            }
        }
        .navigationTitle(session.entry.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if session.status == .ready {
                    Button {
                        session.reader?.action("find")
                    } label: { Label("Find", systemImage: "magnifyingglass") }
                    .keyboardShortcut("f", modifiers: .command)

                    Menu {
                        Button("Passage Actions", systemImage: "sparkles") { session.reader?.action("passage") }
                        Button("Ask About This Passage", systemImage: "questionmark.bubble") { session.reader?.action("ask") }
                        Button("Add Note", systemImage: "square.and.pencil") { session.reader?.action("note") }
                        Button("Show Notes", systemImage: "note.text") { session.reader?.action("notes") }
                        Button("Bookmark This Passage", systemImage: "bookmark") { Task { await session.saveBookmark() } }
                        Button("Show Bookmarks", systemImage: "book") { showingBookmarks = true }
                        Button("Focus", systemImage: "viewfinder") { session.reader?.action("focus") }
                        Button("AI Settings", systemImage: "gearshape") { showingSettings = true }
                        Section("Share") {
                            Button("Interactive HTML", systemImage: "safari") { session.exportHTML() }
                            Button("PDF, Markdown or Notes…", systemImage: "square.and.arrow.up") { session.reader?.action("save") }
                            if session.supportsDesktopEdits {
                                Button("Desktop Annotation Edits", systemImage: "arrow.uturn.left") { session.exportDesktopEdits() }
                            }
                            if session.original != nil {
                                Button("Original File", systemImage: "doc") { session.exportOriginal() }
                            }
                        }
                    } label: {
                        Label("Reader actions", systemImage: "ellipsis.circle")
                    }
                }
            }
        }
        .task { session.load(openLink: openLink) }
        .onChange(of: phase) { _, phase in if phase != .active { session.reader?.action("flush") } }
        .onDisappear {
            session.reader?.action("flush")
            session.cancelAsks()
        }
        .onChange(of: session.noteDraft?.id) { _, id in if id != nil { pane = .notes } }
        .sheet(item: $session.passageActions) { ReaderAIView(session: session, passage: $0) }
        .sheet(isPresented: $showingSettings) { ReaderModelSettings() }
        .sheet(isPresented: $showingBookmarks) { bookmarkSheet }
        .sheet(item: $session.export) { item in
            ShareFile(file: item.url) { session.clean(item) }
        }
        .confirmationDialog("Open external link?", isPresented: Binding(
            get: { session.externalLink != nil }, set: { if !$0 { session.externalLink = nil } }),
            titleVisibility: .visible, presenting: session.externalLink) { url in
                Button("Open") { openURL(url) }
            } message: { url in Text(url.absoluteString) }
        .alert("TextFold", isPresented: Binding(get: { session.failure != nil }, set: { if !$0 { session.failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(session.failure ?? "") }
    }

    private var canvas: some View {
        ZStack {
            if let reader = session.reader {
                OfflineWebView(reader: reader).id(ObjectIdentifier(reader))
            }
            switch session.status {
            case .loading: ProgressView("Opening document").padding().background(.regularMaterial, in: Capsule())
            case .ready: EmptyView()
            case .failed(let message):
                ContentUnavailableView {
                    Label("Document Unavailable", systemImage: "doc.badge.exclamationmark")
                } description: { Text(message) } actions: {
                    Button("Reload") { session.load(openLink: openLink) }.buttonStyle(.borderedProminent)
                }
                .background(.background)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var sourcePane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Source").font(.headline)
                Spacer()
                if pane == .evidence {
                    Button("Back to Reader", systemImage: "xmark") { pane = .reader }.labelStyle(.iconOnly)
                }
            }
            .padding()
            List {
                if let passage = session.sourcePassage {
                    Section("Author’s Passage") {
                        Text(passage.quote)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("textfold.source.passage")
                    }
                    if !session.sourceCitations.isEmpty {
                        Section("Evidence") {
                            ForEach(session.sourceCitations) { Text($0.quote).textSelection(.enabled) }
                        }
                    }
                }
                Section("Document") {
                    Text(session.entry.originalTitle).font(.headline)
                    if !session.entry.authors.isEmpty { Text(session.entry.authors.joined(separator: ", ")) }
                    if let coverage = session.sourceCoverage { Text(coverage).foregroundStyle(.secondary) }
                    if let source = session.source {
                        Button("Open Source Website", systemImage: "arrow.up.right.square") { session.externalLink = source }
                    }
                    if let pdf = session.sourcePDF, session.original?.pathExtension.lowercased() != "pdf" {
                        Button("Open Source PDF", systemImage: "doc") { session.externalLink = pdf }
                    }
                    if session.original != nil {
                        Button("Share Original File", systemImage: "square.and.arrow.up") { session.exportOriginal() }
                    }
                }
            }
            if let url = session.original, url.pathExtension.lowercased() == "pdf" {
                OriginalPDF(url: url)
            }
        }
        .background(.background)
    }

    private var notesPane: some View {
        Group {
            if let draft = session.noteDraft {
                NoteComposer(note: draft, laptop: session.laptop, save: { text in
                    session.noteDraft?.text = text
                    session.reader?.editNote(id: draft.id, text: text) { error in
                        if let error { session.failure = error.localizedDescription }
                    }
                }, done: {
                    session.noteDraft = nil
                }).id(draft.id)
            } else {
                notesList
            }
        }
        .background(.background)
    }

    private var notesList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Notes").font(.headline)
                Spacer()
                Button("Add Note", systemImage: "square.and.pencil") {
                    if pane == .notes && !session.laptop { pane = .reader }
                    session.reader?.action("note")
                }.labelStyle(.iconOnly)
                if pane == .notes {
                    Button("Back to Reader", systemImage: "xmark") { pane = .reader }.labelStyle(.iconOnly)
                }
            }.padding()
            if session.notes.isEmpty {
                ContentUnavailableView("No Notes", systemImage: "note.text",
                                       description: Text("Select text in the reader to highlight it or add a note."))
            } else {
                List(session.notes) { note in
                    Button {
                        if pane == .notes && (!session.laptop || note.isQuestion) { pane = .reader }
                        session.reader?.note(id: note.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            if !note.text.isEmpty { Text(note.text).font(.body) }
                            if !note.quote.isEmpty { Text(note.quote).font(.footnote).foregroundStyle(.secondary).lineLimit(3) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain)
                }
            }
        }
        .background(.background)
    }

    private var bookmarkSheet: some View {
        NavigationStack {
            List {
                ForEach(session.bookmarks) { item in
                    Button(item.title) {
                        showingBookmarks = false
                        Task { await session.showBookmark(item) }
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) { session.deleteBookmark(item) }
                    }
                }
            }
            .overlay {
                if session.bookmarks.isEmpty {
                    ContentUnavailableView("No Bookmarks", systemImage: "bookmark",
                                           description: Text("Bookmark a passage from the reader menu."))
                }
            }
            .navigationTitle("Bookmarks")
            .toolbar { Button("Done") { showingBookmarks = false } }
        }
    }
}

private struct NoteComposer: View {
    let note: ReaderSession.Note
    let laptop: Bool
    let save: (String) -> Void
    let done: () -> Void
    @State private var text = ""
    @State private var keyboard: CGRect = .null
    @FocusState private var focused: Bool

    var body: some View {
        GeometryReader { geometry in
            let frame = geometry.frame(in: .global)
            let overlap = laptop && keyboard.intersects(frame) ? frame.maxY - keyboard.minY : 0
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Edit Note").font(.headline)
                    Spacer()
                    Button("Done") { focused = false; done() }
                }
                if overlap == 0 && !note.quote.isEmpty {
                    Text(note.quote).lineLimit(2).font(.caption).foregroundStyle(.secondary)
                }
                TextEditor(text: Binding(get: { text }, set: { value in
                    text = value
                    save(value)
                }))
                .accessibilityLabel("Note text")
                .accessibilityIdentifier("textfold.note.composer")
                .focused($focused)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .padding(.bottom, max(0, overlap))
        }
        .onAppear {
            text = note.text
            focused = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { notification in
            guard let rect = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                  let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                    .first(where: { $0.keyWindow != nil })?.keyWindow else { return }
            keyboard = window.convert(rect, from: window.screen.coordinateSpace)
        }
    }
}

private struct OriginalPDF: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = PDFDocument(url: url)
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {}
}

private struct ShareFile: UIViewControllerRepresentable {
    let file: URL
    let finished: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let view = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        view.completionWithItemsHandler = { _, _, _, _ in finished() }
        return view
    }

    func updateUIViewController(_ view: UIActivityViewController, context: Context) {}
}
