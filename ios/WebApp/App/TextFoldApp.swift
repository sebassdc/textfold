import SwiftUI
import UniformTypeIdentifiers
import TextFoldZotero

@main
struct TextFoldApp: App {
    @State private var model = LibraryModel()

    var body: some Scene {
        WindowGroup {
            LibraryView(model: model)
        }
    }
}

struct ReaderRoute: Identifiable, Hashable {
    var id = UUID()
    let document: UUID
    var fragment = ""
}

struct LibraryView: View {
    @Bindable var model: LibraryModel
    @Environment(\.scenePhase) private var phase
    @State private var route: ReaderRoute?
    @State private var search = ""
    @State private var order = LibraryOrder.recent
    @State private var pickingFiles = false
    @State private var showingTrash = false
    @State private var showingSettings = false
    @State private var showingZotero = false
    @State private var zoteroEntry: LibraryModel.Entry?
    @State private var entryToRename: LibraryModel.Entry?
    @State private var name = ""
    @State private var input: InputKind?
    @AppStorage("lastReaderDocument") private var lastReader = ""
    @State private var restored = false

    private var visible: [LibraryModel.Entry] {
        let filtered = model.entries.filter {
            search.isEmpty || ([$0.title, $0.documentID] + $0.authors).contains { $0.localizedStandardContains(search) }
        }
        switch order {
        case .recent: return filtered.sorted {
            ($0.lastOpenedAt ?? $0.addedAt) > ($1.lastOpenedAt ?? $1.addedAt)
        }
        case .added: return filtered
        case .title: return filtered.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .kind: return filtered.sorted {
            let left = $0.sourceKind ?? ""
            let right = $1.sourceKind ?? ""
            if left != right { return left.localizedStandardCompare(right) == .orderedAscending }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if model.isImporting {
                    ProgressView("Importing")
                }
                if let notice = model.notice {
                    Text(notice).font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(visible) { entry in
                    Button { open(entry) } label: { row(entry) }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Rename", systemImage: "pencil") { rename(entry) }
                            Button("Move to Recently Deleted", systemImage: "trash", role: .destructive) { model.delete(entry) }
                        }
                        .swipeActions {
                            Button("Delete", role: .destructive) { model.delete(entry) }
                            Button("Rename") { rename(entry) }.tint(.indigo)
                        }
                }
            }
            .overlay {
                if model.library == nil && model.failure == nil {
                    ProgressView("Opening your library")
                } else if visible.isEmpty && !model.isImporting {
                    ContentUnavailableView(
                        search.isEmpty ? "No documents" : "No matches",
                        systemImage: search.isEmpty ? "books.vertical" : "magnifyingglass",
                        description: Text(search.isEmpty ? "Import a document from Files to start reading." : "Search by title, author, or document ID.")
                    )
                }
            }
            .navigationTitle("TextFold")
            .searchable(text: $search, prompt: "Search library")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker("Sort by", selection: $order) {
                            ForEach(LibraryOrder.allCases) { option in Text(option.rawValue).tag(option) }
                        }
                        Button("Recently Deleted", systemImage: "trash") { showingTrash = true }
                        Button("AI Settings", systemImage: "gearshape") { showingSettings = true }
                    } label: {
                        Label("Library options", systemImage: "ellipsis.circle")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Choose Files", systemImage: "folder") { pickingFiles = true }
                        Button("Import Link", systemImage: "link") { input = .link }
                        Button("Import from Zotero", systemImage: "books.vertical") { showingZotero = true }
                        Button("Paste Text", systemImage: "text.alignleft") { input = .text }
                    } label: {
                        Label("Import", systemImage: "plus")
                    }
                    .disabled(model.isImporting || model.library == nil)
                }
            }
            .navigationDestination(item: $route) { destination in
                if let entry = model.entry(id: destination.document), let library = model.library,
                   let resources = model.resources {
                    ReaderView(entry: entry, store: library, resources: resources,
                               fragment: destination.fragment, openLink: handleURL)
                        .id(destination.id)
                }
            }
            .fileImporter(isPresented: $pickingFiles,
                          allowedContentTypes: [.folder, .data, .text, .html, .pdf, .image],
                          allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): importFiles(urls)
                case .failure(let error): model.failure = error.localizedDescription
                }
            }
            .sheet(isPresented: $showingTrash) { recentlyDeleted }
            .sheet(item: $input) { kind in
                TextIntake(kind: kind, onImport: { try await model.importText($0, isLink: kind == .link) }) {
                    input = nil
                    open($0)
                }
            }
            .sheet(isPresented: $showingSettings) { ReaderModelSettings() }
            .sheet(isPresented: $showingZotero, onDismiss: {
                if let zoteroEntry { open(zoteroEntry) }
                zoteroEntry = nil
            }) {
                ZoteroBrowser { source in
                    let entry = try await model.importZotero(source)
                    try Task.checkCancellation()
                    zoteroEntry = entry
                    showingZotero = false
                }
            }
            .alert("Rename document", isPresented: Binding(get: { entryToRename != nil }, set: { if !$0 { entryToRename = nil } })) {
                TextField("Title", text: $name)
                Button("Save") { if let entry = entryToRename { model.rename(entry, to: name) } }
                Button("Cancel", role: .cancel) {}
            }
            .alert("TextFold", isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.failure ?? "")
            }
        }
        .tint(Color(red: 0.36, green: 0.28, blue: 0.73))
        .task {
            model.start()
            if !restored {
                restored = true
                if let uuid = UUID(uuidString: lastReader), let entry = model.entry(id: uuid) { open(entry) }
            }
            await model.receiveShared()
        }
        .onChange(of: phase) { _, phase in
            if phase == .active { Task { await model.receiveShared() } }
        }
        .onChange(of: route) { _, route in lastReader = route?.document.uuidString ?? "" }
        .onOpenURL(perform: handleURL)
    }

    private func row(_ entry: LibraryModel.Entry) -> some View {
        HStack(spacing: 14) {
            Image(systemName: entry.isExample ? "book.pages" : "doc.text")
                .font(.title3).foregroundStyle(.indigo)
                .frame(width: 42, height: 46)
                .background(.indigo.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title).font(.headline).lineLimit(2)
                if entry.isExample {
                    Text("Example document").font(.subheadline).foregroundStyle(.secondary)
                } else if !entry.authors.isEmpty {
                    Text(entry.authors.joined(separator: ", ")).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                } else if let opened = entry.lastOpenedAt {
                    Text(opened.formatted(date: .abbreviated, time: .omitted)).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary).accessibilityHidden(true)
        }
        .frame(minHeight: 56)
        .contentShape(Rectangle())
    }

    private var recentlyDeleted: some View {
        NavigationStack {
            List {
                ForEach(model.trash) { entry in
                    HStack {
                        Text(entry.title)
                        Spacer()
                        Button("Restore") { model.restore(entry) }.buttonStyle(.bordered)
                    }
                }
            }
            .overlay {
                if model.trash.isEmpty { ContentUnavailableView("No deleted documents", systemImage: "trash") }
            }
            .navigationTitle("Recently Deleted")
            .toolbar { Button("Done") { showingTrash = false } }
        }
    }

    private func open(_ entry: LibraryModel.Entry, fragment: String = "") {
        guard entry.trashedAt == nil else { return }
        route = ReaderRoute(document: entry.id, fragment: fragment)
    }

    private func rename(_ entry: LibraryModel.Entry) {
        name = entry.title
        entryToRename = entry
    }

    private func importFiles(_ urls: [URL]) {
        Task { if let entry = await model.importFiles(urls) { open(entry) } }
    }

    private func handleURL(_ url: URL) {
        model.start()
        if url.isFileURL { importFiles([url]); return }
        guard let link = ReaderLink(url: url) else { model.failure = ReaderError.invalidLink.localizedDescription; return }
        if let entry = model.entries.first(where: { $0.documentID == link.paper }) {
            open(entry, fragment: link.fragment)
        } else {
            model.failure = ReaderError.missingDocument.localizedDescription
        }
    }
}

private enum LibraryOrder: String, Identifiable, CaseIterable {
    case recent = "Last opened"
    case added = "Date added"
    case title = "Title"
    case kind = "Document kind"
    var id: Self { self }
}

private enum InputKind: String, Identifiable {
    case link, text
    var id: Self { self }
    var title: String { self == .link ? "Import Link" : "Paste Text" }
}

private struct TextIntake: View {
    let kind: InputKind
    let onImport: (String) async throws -> LibraryModel.Entry
    let onOpen: (LibraryModel.Entry) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var text = ""
    @State private var pending: String?
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                if kind == .link {
                    TextField("URL, DOI, arXiv or PMC identifier", text: $text)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .focused($focused)
                } else {
                    TextEditor(text: $text).frame(minHeight: 180).focused($focused).accessibilityLabel("Document text")
                }
                if pending != nil { ProgressView("Importing…") }
                if let message { Text(message).foregroundStyle(.secondary) }
            }
            .navigationTitle(kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") {
                        focused = false
                        pending = text
                    }
                    .disabled(pending != nil || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear { focused = true }
            .task(id: pending) {
                guard let pending else { return }
                message = nil
                defer { self.pending = nil }
                do {
                    let entry = try await onImport(pending)
                    try Task.checkCancellation()
                    onOpen(entry)
                } catch {
                    if !Task.isCancelled { message = error.localizedDescription }
                }
            }
        }
    }
}
