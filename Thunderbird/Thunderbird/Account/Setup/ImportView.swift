// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

#if os(iOS)
import Core
import AVFoundation
import CoreImage
import PhotosUI
import SwiftUI
import VisionKit

/// Takes accounts over from Thunderbird on a computer, by scanning the QR codes it shows.
struct ImportView: View {
    /// - Parameter didFinish: Called when accounts were taken over and the view closes.
    init(didFinish: @escaping () -> Void = {}) {
        self.didFinish = didFinish
    }

    @Environment(AccountManager.self) private var accountManager: AccountManager
    @Environment(\.dismiss) private var dismiss: DismissAction
    @State private var exports: [Int: AccountExport] = [:]
    @State private var isOther: Bool = false
    @State private var pictures: [PhotosPickerItem] = []
    @State private var adding: AccountExport.Item?
    @State private var updated: Set<UUID> = []
    @State private var canScan: Bool = DataScannerViewController.isSupported
    private let didFinish: () -> Void

    private var count: Int? { exports.values.first?.count }
    private var isComplete: Bool { count == exports.count }
    private var items: [AccountExport.Item] { exports.keys.sorted().flatMap { exports[$0]?.accounts ?? [] } }

    private func read(_ payloads: [String]) {
        guard !isComplete else { return }
        for payload in payloads {
            guard let export: AccountExport = AccountExport(payload) else {
                isOther = true
                continue
            }
            isOther = false
            if export.count != count { exports = [:] }  // From another export
            exports[export.part] = export
        }
        if isComplete { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    }

    private func readPictures() async {
        guard !pictures.isEmpty else { return }
        var payloads: [String] = []
        for picture in pictures {
            guard let data: Data = try? await picture.loadTransferable(type: Data.self), let image: CIImage = CIImage(data: data) else { continue }
            let detector: CIDetector? = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
            payloads += (detector?.features(in: image) ?? []).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        }
        pictures = []
        isOther = payloads.isEmpty
        read(payloads)
    }

    private func existing(_ item: AccountExport.Item) -> Account? { accountManager.allAccounts.first { $0.isSame(as: item.account) } }

    private func newAddresses(_ item: AccountExport.Item, in account: Account) -> [String] {
        item.account.identities.map(\.value).filter { account.identity($0) == nil }
    }

    // MARK: View
    var body: some View {
        NavigationStack {
            Group {
                if isComplete {
                    results
                } else {
                    scanner
                }
            }
            .navigationTitle("import_title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !isComplete {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("cancel_button", role: .cancel) { dismiss() }
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("done_button") {
                            dismiss()
                            didFinish()
                        }
                    }
                }
            }
        }
        .sheet(
            isPresented: Binding {
                adding != nil
            } set: {
                guard !$0 else { return }
                if let adding, let account: Account = existing(adding) { updated.insert(account.id) }
                adding = nil
            }
        ) {
            if let adding { AccountView(adding: adding.account, password: adding.password ?? "") }
        }
        .onChange(of: pictures) {
            Task { await readPictures() }
        }
    }

    private var scanner: some View {
        VStack(spacing: 0.0) {
            VStack(alignment: .leading, spacing: 8.0) {
                Text("import_instructions")
                if let count {
                    Text("import_progress \(exports.count) \(count)")
                        .font(.headline)
                } else if isOther {
                    Label("import_other", systemImage: "exclamationmark.triangle")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            if canScan {
                CodeScanner(isAvailable: $canScan, didScan: read)
                    .accessibilityLabel("import_camera")
            } else {
                ContentUnavailableView("import_no_camera", systemImage: "camera", description: Text("import_no_camera_description"))
            }
            PhotosPicker("import_picture", selection: $pictures, matching: .images)
                .frame(minHeight: 44.0)
                .padding()
        }
    }

    private var results: some View {
        List {
            if items.isEmpty {
                Text("import_empty")
                    .foregroundStyle(.secondary)
            }
            ForEach(items, id: \.account.id) { item in
                Section {
                    ForEach(item.account.identities) { Text(verbatim: $0.value) }
                    if let account: Account = existing(item) {
                        let new: [String] = newAddresses(item, in: account)
                        if updated.contains(account.id) || new.isEmpty {
                            Label(updated.contains(account.id) ? "import_added" : "import_nothing_new", systemImage: "checkmark")
                                .foregroundStyle(.secondary)
                        } else {
                            Button("import_add_addresses \(new.count)") {
                                var account: Account = account
                                account.addIdentities(from: item.account)
                                accountManager.set(account)
                                updated.insert(account.id)
                            }
                        }
                    } else {
                        Button("import_add_account") { adding = item }
                    }
                } header: {
                    Text(verbatim: item.account.name)
                        .textCase(nil)
                } footer: {
                    if existing(item) != nil { Text("import_existing_footer") }
                }
            }
        }
    }
}

/// The camera, looking for QR codes.
private struct CodeScanner: UIViewControllerRepresentable {
    @Binding var isAvailable: Bool
    let didScan: ([String]) -> Void

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var didScan: ([String]) -> Void = { _ in }

        // MARK: DataScannerViewControllerDelegate
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            didScan(
                addedItems.compactMap { item in
                    guard case .barcode(let code) = item else { return nil }
                    return code.payloadStringValue
                })
        }
    }

    // MARK: UIViewControllerRepresentable
    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner: DataScannerViewController = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .accurate, recognizesMultipleItems: true, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        Task {
            // Asks the first time
            guard await AVCaptureDevice.requestAccess(for: .video), (try? scanner.startScanning()) != nil else {
                isAvailable = false
                return
            }
        }
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.didScan = didScan
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }
}
#endif
