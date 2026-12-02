import AVFoundation
import SwiftUI
import VisionKit

struct DesktopPairingView: View {
    let onPair: (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var scanning = false
    @State private var requestingCamera = false
    @State private var message: String?
    @State private var pairing: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if scanning {
                        PairingScanner(onCode: pair, onError: scannerFailed)
                            .frame(minHeight: 220)
                            .accessibilityLabel("Pairing QR code scanner")
                        Button("Stop scanning") { scanning = false }
                    } else {
                        Button("Scan desktop QR code", systemImage: "qrcode.viewfinder") {
                            Task { await startScanning() }
                        }
                        .disabled(requestingCamera || pairing != nil)
                    }
                } footer: {
                    Text("On your desktop, open Connect iPhone. Keep both devices on the same Wi-Fi.")
                }

                Section("Pairing code") {
                    SecureField("Paste code from desktop", text: $code)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    PasteButton(payloadType: String.self) { values in
                        if let value = values.first { code = value }
                    }
                    Button("Connect") { pair(code) }
                        .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .disabled(pairing != nil || scanning || requestingCamera)

                if pairing != nil { ProgressView("Connecting to desktop…") }
                if let message { Text(message).foregroundStyle(.secondary) }
            }
            .navigationTitle("Connect to desktop")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .onDisappear {
                scanning = false
                pairing?.cancel()
            }
        }
    }

    @MainActor private func startScanning() async {
        guard !requestingCamera else { return }
        requestingCamera = true
        defer { requestingCamera = false }
        message = nil
        guard DataScannerViewController.isSupported else {
            scannerFailed("This device cannot scan QR codes. Paste the pairing code from your desktop.")
            return
        }
        let authorized: Bool
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: authorized = true
        case .notDetermined: authorized = await AVCaptureDevice.requestAccess(for: .video)
        default: authorized = false
        }
        guard authorized else {
            scannerFailed("Allow camera access in Settings, or paste the pairing code from your desktop.")
            return
        }
        guard DataScannerViewController.isAvailable else {
            scannerFailed("The camera is unavailable. Try scanning again or paste the pairing code.")
            return
        }
        scanning = true
    }

    private func scannerFailed(_ explanation: String) {
        scanning = false
        message = explanation
    }

    @MainActor private func pair(_ value: String) {
        guard pairing == nil else { return }
        scanning = false
        message = nil
        let payload = value.trimmingCharacters(in: .whitespacesAndNewlines)
        pairing = Task { @MainActor in
            defer { pairing = nil }
            do {
                try await onPair(payload)
                guard !Task.isCancelled else { return }
                code = ""
                dismiss()
            } catch {
                guard !Task.isCancelled else { return }
                message = error.localizedDescription
            }
        }
    }
}

private struct PairingScanner: UIViewControllerRepresentable {
    let onCode: @MainActor (String) -> Void
    let onError: @MainActor (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                  recognizesMultipleItems: false,
                                                  isHighlightingEnabled: true)
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {
        guard !controller.isScanning, !context.coordinator.finished else { return }
        do { try controller.startScanning() }
        catch { context.coordinator.fail() }
    }

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        coordinator.finished = true
        controller.delegate = nil
        controller.stopScanning()
    }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let parent: PairingScanner
        var finished = false

        init(_ parent: PairingScanner) { self.parent = parent }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            guard !finished else { return }
            for item in addedItems {
                if case let .barcode(barcode) = item, let payload = barcode.payloadStringValue {
                    finished = true
                    dataScanner.stopScanning()
                    parent.onCode(payload)
                    return
                }
            }
        }

        func dataScanner(_ dataScanner: DataScannerViewController,
                         becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            fail()
        }

        func fail() {
            guard !finished else { return }
            finished = true
            Task { @MainActor in
                parent.onError("The camera is unavailable. Try scanning again or paste the pairing code.")
            }
        }
    }
}
