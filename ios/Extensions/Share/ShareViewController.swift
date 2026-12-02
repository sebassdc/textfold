import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController, UIDocumentPickerDelegate {
    private enum Source {
        case file(NSItemProvider, type: String, suggestedName: String?, suffix: String)
        case item(NSItemProvider, type: UTType)
    }

    private let status = UILabel()
    private let save = UIButton(type: .system)
    private var inbox: SharedInbox?
    private var progress: Progress?
    private var item: SharedImport?
    private var exportDirectory: URL?
    private var finished = false

    deinit {
        progress?.cancel()
        if let exportDirectory { try? FileManager.default.removeItem(at: exportDirectory) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        status.font = .preferredFont(forTextStyle: .body)
        status.adjustsFontForContentSizeCategory = true
        status.numberOfLines = 0
        status.text = "Reading the shared item…"

        inbox = SharedInbox.configured()
        save.setTitle(inbox == nil ? "Save Transfer File" : "Save to TextFold", for: .normal)
        save.addTarget(self, action: #selector(saveItem), for: .touchUpInside)
        save.isEnabled = false
        let cancel = UIButton(type: .system)
        cancel.setTitle("Cancel", for: .normal)
        cancel.addTarget(self, action: #selector(cancelShare), for: .touchUpInside)

        let actions = UIStackView(arrangedSubviews: [status, save, cancel])
        actions.axis = .vertical
        actions.spacing = 12
        actions.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(actions)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            actions.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
            actions.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24),
            actions.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 24),
            actions.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            actions.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48),
            save.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            cancel.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
        loadShare()
    }

    private func loadShare() {
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        guard let source = Self.source(in: providers) else {
            status.text = SharedImportError.unsupportedFile.localizedDescription
            return
        }
        let deliver: @Sendable (Result<SharedImport, Error>) -> Void = { [weak self] result in
            Task { @MainActor in
                guard let self, !self.finished else { return }
                self.progress = nil
                switch result {
                case .success(let item):
                    self.item = item
                    self.status.text = self.inbox == nil
                        ? "Save a transfer file to Files, then import it in TextFold."
                        : "Save this item, then open TextFold to import it."
                    self.save.isEnabled = true
                case .failure(let error):
                    self.status.text = (error as? SharedImportError)?.localizedDescription ??
                        "TextFold couldn’t read this item. Make it available in the original app and share it again."
                }
            }
        }
        switch source {
        case .file(let provider, let type, let suggestedName, let suffix):
            progress = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                deliver(Result {
                    guard let url else { throw error ?? SharedImportError.malformed }
                    return try Self.file(at: url, suggestedName: suggestedName, suffix: suffix)
                })
            }
        case .item(let provider, let type):
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { value, error in
                deliver(Result {
                    guard let value else { throw error ?? SharedImportError.malformed }
                    if let url = value as? URL {
                        if url.isFileURL {
                            return try Self.file(at: url, suggestedName: nil, suffix: "")
                        }
                        return try SharedImport(.link(url))
                    }
                    guard type != .fileURL else { throw SharedImportError.malformed }
                    let string: String
                    if let text = value as? String {
                        string = text
                    } else if let data = value as? Data {
                        guard data.count <= SharedImport.maxTextBytes else { throw SharedImportError.tooLarge }
                        guard let text = String(data: data, encoding: .utf8) else { throw SharedImportError.malformed }
                        string = text
                    } else {
                        throw SharedImportError.malformed
                    }
                    if type == .url {
                        guard let url = URL(string: string, encodingInvalidCharacters: false) else {
                            throw SharedImportError.malformed
                        }
                        return try SharedImport(.link(url))
                    }
                    return try SharedImport(.text(string))
                })
            }
        }
    }

    private static func source(in providers: [NSItemProvider]) -> Source? {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                return .item(provider, type: .fileURL)
            }
            let name = provider.suggestedName
            for identifier in provider.registeredTypeIdentifiers {
                guard let type = UTType(identifier), !type.conforms(to: .url) else { continue }
                let suffix = type.preferredFilenameExtension ?? ""
                if let name, SharedImport.isSupportedFilename(name) {
                    return .file(provider, type: identifier, suggestedName: name, suffix: suffix)
                }
                if !type.conforms(to: .plainText), SharedImport.fileExtensions.contains(suffix) {
                    return .file(provider, type: identifier, suggestedName: name, suffix: suffix)
                }
            }
        }
        for type in [UTType.url, .plainText] {
            if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(type.identifier) }) {
                return .item(provider, type: type)
            }
        }
        return nil
    }

    nonisolated private static func file(at url: URL, suggestedName: String?, suffix: String) throws -> SharedImport {
        guard url.isFileURL else { throw SharedImportError.malformed }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name: String
        if let suggestedName, SharedImport.isSupportedFilename(suggestedName) {
            name = suggestedName
        } else if SharedImport.isSupportedFilename(url.lastPathComponent) {
            name = url.lastPathComponent
        } else {
            name = "Shared document." + suffix
        }
        guard SharedImport.isSupportedFilename(name) else { throw SharedImportError.unsupportedFile }
        let bytes = try SharedImport.readFile(url, limit: SharedImport.maxFileBytes)
        return try SharedImport(.file(name: name, data: bytes))
    }

    @objc private func saveItem() {
        guard !finished, let item else { return }
        if let inbox {
            do {
                _ = try inbox.enqueue(item)
                finish()
            } catch {
                self.inbox = nil
                save.setTitle("Save Transfer File", for: .normal)
                status.text = "The inbox is unavailable. Save a transfer file, then import it in TextFold."
            }
            return
        }
        do {
            let id = UUID().uuidString
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            exportDirectory = directory
            let file = directory.appendingPathComponent("TextFold-" + id + SharedImport.transferSuffix)
            try item.encoded().write(to: file, options: [.atomic, .completeFileProtection])
            let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
            picker.delegate = self
            save.isEnabled = false
            present(picker, animated: true)
        } catch {
            removeExport()
            status.text = "TextFold couldn’t create the transfer file. Free some space and try again."
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        finish()
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        removeExport()
        save.isEnabled = true
    }

    private func removeExport() {
        if let exportDirectory { try? FileManager.default.removeItem(at: exportDirectory) }
        exportDirectory = nil
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        removeExport()
        extensionContext?.completeRequest(returningItems: nil)
    }

    @objc private func cancelShare() {
        guard !finished else { return }
        finished = true
        progress?.cancel()
        removeExport()
        extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
    }
}
