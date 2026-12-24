// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI

/// Creates a folder, or renames or moves one.
struct FolderEditor: View {
    /// What to edit.
    struct Subject: Identifiable {
        /// The account that the folder is in, or that a new one is suggested for.
        let accountID: UUID?
        /// The folder to change; `nil` for a new one.
        var folder: Mailbox?
        /// Where a new folder is suggested to be.
        var parent: Mailbox?

        // MARK: Identifiable
        let id: UUID = UUID()
    }

    init(_ subject: Subject) {
        self.subject = subject
    }

    @Environment(\.dismiss) private var dismiss: DismissAction
    @Environment(UnifiedMailboxManager.self) private var mailboxManager: UnifiedMailboxManager
    @FocusState private var isNameFocused: Bool
    @State private var name: String = ""
    @State private var location: Location?
    @State private var original: Location?
    @State private var isSaving: Bool = false
    @State private var error: Error?
    private let subject: Subject

    /// An account, or a folder in it, that can hold the folder.
    struct Location: Hashable {
        let accountID: UUID
        let mailboxID: String?
    }

    private struct Choice: Identifiable {
        let id: Location
        let name: String
        let depth: Int
    }

    private var managers: [MailboxManager] {
        mailboxManager.mailboxManagers.filter { !$0.mailboxes.isEmpty && (subject.folder == nil || $0.account.id == subject.accountID) }
    }

    private func choices(_ manager: MailboxManager) -> [Choice] {
        // A folder can't be inside itself
        let excluded: Set<String> = Set(subject.folder.map { [$0.id] + manager.mailboxes.descendants(of: $0).map(\.id) } ?? [])
        func choices(_ folders: [Folder], _ depth: Int) -> [Choice] {
            MailboxRow.sorted(folders).flatMap { folder in
                guard !excluded.contains(folder.id) else { return [Choice]() }
                let isPossible: Bool = folder.mailbox?.rights.mayCreateChild == true
                let name: String = MailboxRow(folder: folder, depth: depth, key: "", isExpanded: nil).name
                let own: [Choice] = isPossible ? [Choice(id: Location(accountID: manager.account.id, mailboxID: folder.id), name: name, depth: depth)] : []
                return own + choices(folder.subfolders, depth + 1)
            }
        }
        let top: Choice = Choice(
            id: Location(accountID: manager.account.id, mailboxID: nil), name: String(format: String(localized: "folder_top"), manager.account.name), depth: 0)
        return [top] + choices(manager.folderManager.folders, 1)
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canSave: Bool {
        !trimmedName.isEmpty && location != nil && !isSaving && (subject.folder == nil || trimmedName != subject.folder?.ownName || location != original)
    }

    private func prepare() {
        guard location == nil, let manager: MailboxManager = managers.first(where: { $0.account.id == subject.accountID }) ?? managers.first else { return }
        let parent: Mailbox? = subject.folder.map { manager.mailboxes.parent(of: $0) } ?? subject.parent
        location = Location(accountID: manager.account.id, mailboxID: parent?.id)
        original = location
        name = subject.folder?.ownName ?? ""
        isNameFocused = true
    }

    private func save() {
        guard canSave, let location, let manager: MailboxManager = managers.first(where: { $0.account.id == location.accountID }) else { return }
        let name: String = trimmedName
        let parent: Mailbox? = location.mailboxID.flatMap { manager.mailbox(for: $0) }
        isSaving = true
        Task {
            do {
                if let folder: Mailbox = subject.folder {
                    try await manager.account.changeFolder(folder, to: name, in: parent)
                } else {
                    try await manager.account.createFolder(name, in: parent)
                }
                await manager.refreshMailboxes()
                if let parent { FolderExpansion.shared.open(parent, in: manager) }
                dismiss()
            } catch {
                self.error = AccountError(error) ?? error
            }
            isSaving = false
        }
    }

    // MARK: View
    var body: some View {
        NavigationStack {
            Form {
                TextField("folder_name", text: $name)
                    .focused($isNameFocused)
                    .submitLabel(.done)
                    .onSubmit(save)
                Picker("folder_location", selection: $location) {
                    ForEach(managers, id: \.account.id) { manager in
                        ForEach(choices(manager)) { choice in
                            Text(verbatim: String(repeating: "    ", count: choice.depth) + choice.name)
                                .tag(Optional(choice.id))
                        }
                    }
                }
                #if os(iOS)
                .pickerStyle(.navigationLink)
                #endif
            }
            .disabled(isSaving)
            .navigationTitle(subject.folder == nil ? "folder_new" : "folder_edit")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("cancel_button") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("save_button", action: save)
                            .disabled(!canSave)
                    }
                }
            }
            .alert("folder_failed", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            } message: {
                Text(verbatim: error?.message ?? "")
            }
        }
        .interactiveDismissDisabled(isSaving)
        .onAppear(perform: prepare)
    }
}

/// A folder that is about to be deleted.
@MainActor
struct FolderDeletion {
    let folder: Mailbox
    let manager: MailboxManager
    let removal: FolderRemoval

    init(folder: Mailbox, manager: MailboxManager) {
        self.folder = folder
        self.manager = manager
        removal = manager.account.removal(of: folder, in: manager.mailboxes)
    }

    fileprivate var message: LocalizedStringKey {
        switch removal {
        case .trash: "folder_delete_trash"
        case .permanent: "folder_delete_permanent"
        case .label: "folder_delete_label"
        }
    }
}

extension View {
    /// Asks before a folder is deleted, and says so if it couldn't be.
    func deletesFolder(_ deletion: Binding<FolderDeletion?>) -> some View { modifier(FolderDeleter(deletion: deletion)) }
}

private struct FolderDeleter: ViewModifier {
    @Binding var deletion: FolderDeletion?
    @State private var error: Error?

    private func delete(_ deletion: FolderDeletion) {
        Task {
            do {
                try await deletion.manager.account.deleteFolder(deletion.folder, deletion.removal)
            } catch {
                self.error = AccountError(error) ?? error
            }
            await deletion.manager.refreshMailboxes()  // Some of the folders in it can be gone even then
        }
    }

    // MARK: ViewModifier
    func body(content: Content) -> some View {
        content
            .alert(
                "folder_delete_title \(deletion?.folder.ownName ?? "")", isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }),
                presenting: deletion
            ) { deletion in
                Button("folder_delete", role: .destructive) { delete(deletion) }
                Button("cancel_button", role: .cancel) {}
            } message: { deletion in
                Text(deletion.message)
            }
            .alert("folder_failed", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            } message: {
                Text(verbatim: error?.message ?? "")
            }
    }
}
