import SwiftUI
import TextFoldIntelligence

struct ReaderModelSettings: View {
    @Environment(\.dismiss) private var dismiss
    @State private var settings = ReaderAISettings.read()
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            ModelSettingsView(settings: $settings, keychain: ReaderAISettings.keychain)
                .navigationTitle("AI Settings")
                .toolbar { Button("Done") { dismiss() } }
                .onChange(of: settings) { _, settings in
                    do {
                        let data = try JSONEncoder().encode(settings)
                        UserDefaults.standard.set(data, forKey: ReaderAISettings.defaultsKey)
                    } catch { failure = error.localizedDescription }
                }
                .alert("Could Not Save AI Settings", isPresented: Binding(
                    get: { failure != nil }, set: { if !$0 { failure = nil } }
                )) { Button("OK", role: .cancel) {} } message: { Text(failure ?? "") }
        }
    }
}

struct ReaderAIView: View {
    let session: ReaderSession
    let passage: ReaderSession.Passage
    @Environment(\.dismiss) private var dismiss
    @State private var showingSettings = false
    @State private var language = ""
    @State private var translation: TranslationResult?
    @State private var message: String?
    @State private var job: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section("Author’s Passage") {
                    Text(passage.quote)
                        .textSelection(.enabled)
                }
                Section("Fold") {
                    Button("Generate Five Reading Levels") {
                        run {
                            let result = try await session.fold(passage)
                            message = result.provenance == .firstSentence
                                ? "Saved a first-sentence fold. Open Brief for the source sentence."
                                : "Saved generated levels. Use the reader’s zoom controls to compare them."
                        }
                    }
                    .disabled(job != nil)
                    if let result = session.folded(passage) {
                        DisclosureGroup("Evidence for the Fold") {
                            ForEach(result.citations) { Text($0.quote) }
                        }
                    }
                }
                Section("Translate") {
                    TextField("Language tag, for example es", text: $language)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    Button("Translate Passage") {
                        let requested = language
                        run {
                            translation = try await session.translate(passage, language: requested)
                            message = "Saved the translation. Change languages from the reader."
                        }
                    }
                    .disabled(job != nil || language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let translation {
                        DisclosureGroup("Translation (\(translation.language))") {
                            ForEach(translation.sentences) { Text($0.text) }
                        }
                    }
                }
                if let job {
                    ProgressView("Working…")
                    Button("Cancel", role: .cancel) { job.cancel() }
                }
                if let message { Text(message).foregroundStyle(.secondary) }
                Button("AI Settings", systemImage: "gearshape") { showingSettings = true }
            }
            .navigationTitle("Passage Actions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { job?.cancel(); dismiss() } }
            .sheet(isPresented: $showingSettings) { ReaderModelSettings() }
        }
        .onDisappear { job?.cancel() }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        message = nil
        job = Task {
            defer { job = nil }
            do { try await work() }
            catch where Task.isCancelled { message = "Canceled." }
            catch { message = error.localizedDescription }
        }
    }
}
