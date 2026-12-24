// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

extension EnvironmentValues {
    /// Opens a message to write.
    @Entry var compose: @MainActor (OutgoingMessage) -> Void = { _ in }
}

/// Writes and sends one message.
///
/// The text is never dropped without asking: a failure leaves it here, and what's unsaved survives if the app is closed.
struct ComposeView: View {
    /// - Parameters:
    ///   - message: The message to start with.
    ///   - isReturned: Whether it was written before, so it's never dropped without asking.
    ///   - problem: Why it's back, such as an error when it was sent.
    ///   - didFinish: Called after the message was sent or saved.
    init(_ message: OutgoingMessage, isReturned: Bool = false, problem: Error? = nil, didFinish: @escaping () -> Void = {}) {
        original = message
        self.isReturned = isReturned
        self.didFinish = didFinish
        _message = State(initialValue: message)
        _error = State(initialValue: problem)
        _showsCopies = State(initialValue: !message.cc.isEmpty || !message.bcc.isEmpty)
    }

    @Environment(AccountManager.self) private var accountManager: AccountManager
    @Environment(\.dismiss) private var dismiss: DismissAction
    @Environment(\.scenePhase) private var scenePhase: ScenePhase
    @FocusState private var focus: Field?
    @State private var book: AddressBook = AddressBook()
    @State private var format: ComposeFormat = ComposeFormat()
    @State private var message: OutgoingMessage
    @State private var typed: [Field: String] = [:]  // Addresses that aren't finished
    @State private var activity: LocalizedStringKey?
    @State private var error: Error?
    @State private var copyError: Error?
    @State private var showsCopies: Bool
    @State private var asksToSave: Bool = false
    @State private var picksFiles: Bool = false
    @State private var picksPhotos: Bool = false
    @State private var photos: [PhotosPickerItem] = []
    @ScaledMetric private var editorHeight: CGFloat = 240.0
    @AppStorage(Outbox.delayKey) private var undoDelay: Int = Outbox.defaultDelay
    @Environment(Outbox.self) private var outbox: Outbox?
    private let original: OutgoingMessage
    private let isReturned: Bool
    private let didFinish: () -> Void

    enum Field: Hashable {
        case to, cc, bcc, subject, text
    }

    private var account: Account? { accountManager.account(for: message.accountID) }

    // The message with the addresses that were typed but not finished with a comma or return
    private var current: OutgoingMessage {
        var message: OutgoingMessage = message
        message.to += EmailAddress.list(typed[.to] ?? "")
        message.cc += EmailAddress.list(typed[.cc] ?? "")
        message.bcc += EmailAddress.list(typed[.bcc] ?? "")
        return message
    }

    private var isUnchanged: Bool { !isReturned && current.isUnchanged(from: original) }

    private var hasRecipients: Bool { !(current.to + current.cc + current.bcc).isEmpty }

    private func finish() async {
        await UnfinishedMessage.shared.remove(message.id)
        didFinish()
        dismiss()
    }

    private func perform(_ activity: LocalizedStringKey, _ operation: @escaping (Account, OutgoingMessage) async throws -> Error?) {
        guard let account, self.activity == nil else { return }
        message = current
        typed = [:]
        focus = nil
        self.activity = activity
        Task {
            await withBackgroundTime {
                do {
                    copyError = try await operation(account, message)
                    self.activity = nil
                    if copyError == nil { await finish() }
                } catch {
                    self.activity = nil
                    self.error = AccountError(error) ?? error
                    await UnfinishedMessage.shared.save(message)
                }
            }
        }
    }

    private func send() {
        let delay: Int = undoDelay
        perform("compose_sending") { [outbox] account, message in
            try account.check(message)
            let send: @Sendable () async throws -> Error? = {
                let error: Error? = try await account.send(message)
                await MailCache.shared.addRecipients(message.to + message.cc + message.bcc, in: account.id)
                return error
            }
            if delay > 0, let outbox {
                await outbox.send(message, after: .seconds(delay), send)
                return nil
            }
            await UnfinishedMessage.shared.save(message, isSending: true)
            return try await send()
        }
    }

    private func save() {
        perform("compose_saving") { account, message in
            try await account.save(message)
            return nil
        }
    }

    private func cancel() {
        if isUnchanged {
            Task { await finish() }
        } else {
            focus = nil
            asksToSave = true
        }
    }

    private func attach(_ result: Result<[URL], Error>) {
        do {
            for url in try result.get() {
                let isScoped: Bool = url.startAccessingSecurityScopedResource()
                defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
                let type: UTType = UTType(filenameExtension: url.pathExtension) ?? .data
                message.files.append(
                    OutgoingMessage.File(name: url.lastPathComponent, type: type.preferredMIMEType ?? "application/octet-stream", data: try Data(contentsOf: url)))
            }
        } catch {
            self.error = error
        }
    }

    private func attachPhotos() async {
        let items: [PhotosPickerItem] = photos
        guard !items.isEmpty else { return }
        photos = []
        for item in items {
            do {
                guard let data: Data = try await item.loadTransferable(type: Data.self) else { continue }
                let type: UTType = item.supportedContentTypes.first ?? .jpeg
                let name: String = "\(String(localized: "compose_photo_name \(message.files.count + 1)")).\(type.preferredFilenameExtension ?? "jpg")"
                message.files.append(OutgoingMessage.File(name: name, type: type.preferredMIMEType ?? "image/jpeg", data: data))
            } catch {
                self.error = error
            }
        }
    }

    private func row(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 0.0) {
            content()
                .padding(.horizontal)
                .frame(minHeight: 44.0)
            Divider()
                .padding(.leading)
        }
    }

    // An address of one of the accounts
    private struct Sender: Hashable, Identifiable {
        let accountID: UUID
        let address: EmailAddress

        var id: String { "\(accountID)/\(address.value)" }
    }

    private var senders: [Sender] {
        accountManager.allAccounts.flatMap { account in account.identities.map { Sender(accountID: account.id, address: $0) } }
    }

    private var sender: Binding<String> {
        Binding(
            get: {
                let address: String = message.sender?.value ?? account?.sender?.value ?? ""
                return senders.first { $0.accountID == message.accountID && $0.address.value.lowercased() == address.lowercased() }?.id ?? ""
            },
            set: { id in
                guard let sender: Sender = senders.first(where: { $0.id == id }), let account: Account = accountManager.account(for: sender.accountID) else { return }
                message.setSender(sender.address, in: account)
            })
    }

    @ViewBuilder private var addresses: some View {
        if senders.count > 1 {
            row {
                HStack {
                    Text("from_header")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Menu {
                        Picker("from_header", selection: sender) {
                            ForEach(senders) { sender in
                                Text(verbatim: sender.address.value).tag(sender.id)
                            }
                        }
                    } label: {
                        HStack(spacing: 4.0) {
                            Text(verbatim: message.sender?.value ?? account?.sender?.value ?? "")
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption)
                                .accessibilityHidden(true)
                            Spacer(minLength: 0.0)
                        }
                        .frame(minHeight: 44.0)
                        .contentShape(.rect)
                    }
                    .accessibilityLabel("from_header")
                    .accessibilityValue(Text(verbatim: message.sender?.value ?? account?.sender?.value ?? ""))
                }
            }
        }
        row {
            HStack(alignment: .top) {
                AddressField("to_header", field: .to, addresses: $message.to, typed: $typed[.to], focus: $focus, book: book)
                if !showsCopies {
                    Button("compose_copies") {
                        showsCopies = true
                        focus = .cc
                    }
                    .foregroundStyle(.tint)
                    .buttonStyle(.plain)
                    .frame(minHeight: 44.0)
                }
            }
        }
        if showsCopies {
            row { AddressField("cc_header", field: .cc, addresses: $message.cc, typed: $typed[.cc], focus: $focus, book: book) }
            row { AddressField("bcc_header", field: .bcc, addresses: $message.bcc, typed: $typed[.bcc], focus: $focus, book: book) }
        }
        row {
            HStack(alignment: .firstTextBaseline) {
                Text("subject_header")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("subject_header", text: $message.subject, prompt: Text(verbatim: ""))
                    .focused($focus, equals: .subject)
                    .accessibilityLabel("subject_header")
                    .submitLabel(.next)
                    .onSubmit { focus = .text }
            }
        }
    }

    private var files: some View {
        ForEach(message.files) { file in
            row {
                HStack {
                    Image(systemName: "paperclip")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading) {
                        Text(verbatim: file.name.isEmpty ? String(localized: "attachment_unnamed") : file.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(Int64(file.data.count), format: .byteCount(style: .file))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("compose_remove \(file.name)", systemImage: "xmark.circle.fill") {
                        message.files.removeAll { $0.id == file.id }
                    }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
                    .frame(minWidth: 44.0, minHeight: 44.0)
                }
            }
        }
    }

    // MARK: View
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0.0) {
                    addresses
                    files
                    ComposeEditor($message, format: format)
                        .id(sender.wrappedValue)  // Reads the text again, which has another signature
                        .focused($focus, equals: .text)
                        .scrollDisabled(true)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: editorHeight, alignment: .top)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 11.0)  // Lines up with the rows: the editor insets its text by 5
                        .padding(.vertical, 8.0)
                        .accessibilityLabel("compose_text")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0.0) {
                if focus == .text, format.current != nil { ComposeFormatBar(format) }
            }
            .disabled(activity != nil)
            .overlay {
                if let activity {
                    ProgressView(activity)
                        .padding(24.0)
                        .background(.regularMaterial, in: .rect(cornerRadius: 16.0))
                }
            }
            .navigationTitle(message.subject.isEmpty ? String(localized: "compose_title") : message.subject)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("cancel_button", action: cancel)
                        .disabled(activity != nil)
                        .confirmationDialog("compose_cancel_title", isPresented: $asksToSave, titleVisibility: .visible) {
                            Button("compose_save", action: save)
                            Button("compose_discard", role: .destructive) {
                                Task { await finish() }
                            }
                        }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu("compose_attach", systemImage: "paperclip") {
                        Button("compose_photos", systemImage: "photo.on.rectangle") { picksPhotos = true }
                        Button("compose_files", systemImage: "folder") { picksFiles = true }
                    }
                    .disabled(activity != nil)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("compose_send", systemImage: "paperplane.fill", action: send)
                        .disabled(!hasRecipients || activity != nil)
                        .keyboardShortcut("d", modifiers: [.command, .shift])
                }
            }
        }
        .interactiveDismissDisabled(activity != nil || !isUnchanged)
        .photosPicker(isPresented: $picksPhotos, selection: $photos, matching: .images)
        .fileImporter(isPresented: $picksFiles, allowedContentTypes: [.item], allowsMultipleSelection: true, onCompletion: attach)
        .alert(
            "compose_failed",
            isPresented: Binding {
                error != nil
            } set: {
                if !$0 { error = nil }
            }
        ) {
        } message: {
            Text(verbatim: error?.message ?? "")
        }
        .alert(
            "compose_no_copy",
            isPresented: Binding {
                copyError != nil
            } set: {
                if !$0 { copyError = nil }
            }
        ) {
            Button("done_button") {
                Task { await finish() }
            }
        } message: {
            Text(verbatim: copyError?.message ?? "")
        }
        .onChange(of: photos) {
            Task { await attachPhotos() }
        }
        .task {
            if message.to.isEmpty {
                focus = .to
            } else {
                focus = .text
            }
        }
        .task { await book.load(accountManager.allAccounts) }
        .task(id: current) {
            guard activity == nil, !current.isUnchanged(from: original) else { return }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, activity == nil else { return }
            await UnfinishedMessage.shared.save(current)
        }
        .onChange(of: scenePhase) {
            guard scenePhase != .active, activity == nil, !current.isUnchanged(from: original) else { return }
            let message: OutgoingMessage = current
            Task { await UnfinishedMessage.shared.save(message) }
        }
    }
}
