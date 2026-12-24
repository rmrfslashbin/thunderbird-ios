// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI

/// Every account's mailboxes, with unread counts, and the way to Settings.
struct MailboxListView: View {
    /// - Parameters:
    ///   - shown: The mailbox whose emails are on screen.
    ///   - allInboxes: What to choose for the inboxes of all accounts.
    ///   - select: Called with the mailbox that was tapped.
    init(shown: MailboxSelection?, allInboxes: MailboxSelection, select: @escaping (MailboxSelection) -> Void) {
        self.shown = shown
        self.allInboxes = allInboxes
        self.select = select
    }

    @Environment(UnifiedMailboxManager.self) private var mailboxManager: UnifiedMailboxManager
    @State private var showsSettings: Bool = false
    @State private var editing: FolderEditor.Subject?
    @State private var deleting: FolderDeletion?
    private let shown: MailboxSelection?
    private let allInboxes: MailboxSelection
    private let select: (MailboxSelection) -> Void

    // MARK: View
    var body: some View {
        List {
            if mailboxManager.mailboxManagers.count > 1 {
                MailboxRowView(row: .allInboxes(unread: mailboxManager.unreadInInboxes)) { select(allInboxes) }
                    .listRowBackground(allInboxes == shown ? Color.accentColor.opacity(0.15) : nil)
                    .accessibilityAddTraits(allInboxes == shown ? .isSelected : [])
            }
            ForEach(mailboxManager.mailboxManagers, id: \.account.id) { manager in
                Section {
                    rows(manager)
                } header: {
                    Text(verbatim: manager.account.name)
                        .textCase(nil)
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("mailboxes_header")
        .toolbar {
            if mailboxManager.mailboxManagers.contains(where: { !$0.mailboxes.isEmpty }) {
                ToolbarItem {
                    Button("folder_new", systemImage: "folder.badge.plus") {
                        editing = FolderEditor.Subject(accountID: shown?.accountID)
                    }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("settings_header", systemImage: "gearshape") {
                    showsSettings = true
                }
            }
        }
        .sheet(isPresented: $showsSettings) {
            GeneralSettingsView()
        }
        .sheet(item: $editing) { FolderEditor($0) }
        .deletesFolder($deleting)
        .refreshable {
            await mailboxManager.refreshMailboxes()
        }
    }

    @ViewBuilder private func rows(_ manager: MailboxManager) -> some View {
        if let error: AccountError = manager.error {
            VStack(alignment: .leading, spacing: 8.0) {
                Label(manager.mailboxes.isEmpty ? "mailboxes_failed" : "mailbox_outdated", systemImage: "exclamationmark.triangle")
                Text(verbatim: error.message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("retry_button") {
                    Task { await manager.refreshMailboxes() }
                }
                .buttonStyle(.bordered)
            }
            .padding(.vertical, 4.0)
        } else if manager.mailboxes.isEmpty {
            ProgressView()
                .accessibilityLabel("mailboxes_loading")
        }
        ForEach(MailboxRow.rows(manager.folderManager.folders, in: manager.account.id)) { row in
            let selection: MailboxSelection? = row.folder.mailbox.map { MailboxSelection(accountID: manager.account.id, mailbox: $0) }
            let isShown: Bool = selection?.isSame(as: shown) == true
            MailboxRowView(row: row, select: selection.map { selection in { select(selection) } })
                .listRowBackground(isShown ? Color.accentColor.opacity(0.15) : nil)
                .accessibilityAddTraits(isShown ? .isSelected : [])
                .contextMenu {
                    if let mailbox: Mailbox = row.folder.mailbox { menu(mailbox, manager) }
                }
        }
    }

    @ViewBuilder private func menu(_ mailbox: Mailbox, _ manager: MailboxManager) -> some View {
        if mailbox.rights.mayCreateChild {
            Button("folder_new_inside", systemImage: "folder.badge.plus") {
                editing = FolderEditor.Subject(accountID: manager.account.id, parent: mailbox)
            }
        }
        if mailbox.role == nil, mailbox.rights.mayRename {
            Button("folder_edit", systemImage: "pencil") {
                editing = FolderEditor.Subject(accountID: manager.account.id, folder: mailbox)
            }
        }
        if mailbox.role == nil, mailbox.rights.mayDelete {
            Button("folder_delete", systemImage: "trash", role: .destructive) {
                deleting = FolderDeletion(folder: mailbox, manager: manager)
            }
        }
    }
}

/// One mailbox's icon, name and number of unread emails, and a button that shows or hides its subfolders.
struct MailboxRowView: View {
    let row: MailboxRow
    var showsCount: Bool = true
    /// Called when the mailbox is tapped; `nil` if it can't be chosen.
    let select: (() -> Void)?

    @ScaledMetric private var indent: CGFloat = 20.0
    @ScaledMetric private var iconWidth: CGFloat = 28.0

    // What a closed folder hides counts too, or new mail in it would go unnoticed
    private var count: Int { row.isExpanded == false ? row.folder.aggregatedUnreadCount() : row.folder.unreadEmails ?? 0 }

    private var label: some View {
        HStack {
            Image(systemName: row.systemImage)
                .foregroundStyle(.tint)
                .frame(width: iconWidth)
                .accessibilityHidden(true)
            Text(verbatim: row.name)
                .foregroundStyle(select == nil ? .secondary : .primary)
            Spacer(minLength: 8.0)
            if showsCount, count > 0 {
                Text(count, format: .number)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .accessibilityLabel("mailbox_unread \(count)")
            }
        }
        .padding(.leading, indent * CGFloat(row.depth))
        .frame(maxHeight: .infinity)
        .contentShape(.rect)
    }

    private func toggle() {
        withAnimation { FolderExpansion.shared.toggle(row.key) }
    }

    // MARK: View
    var body: some View {
        HStack(spacing: 0.0) {
            if let select {
                Button(action: select) { label }
            } else if row.isExpanded != nil {
                Button(action: toggle) { label }
            } else {
                label
            }
            if let isExpanded: Bool = row.isExpanded {
                Button(action: toggle) {
                    Image(systemName: "chevron.forward")
                        .font(.footnote.bold())
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90.0 : 0.0))
                        .frame(width: 44.0)
                        .frame(maxHeight: .infinity)
                        .contentShape(.rect)
                }
                .accessibilityLabel(isExpanded ? "folder_collapse \(row.name)" : "folder_expand \(row.name)")
            }
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44.0)
        .listRowInsets(EdgeInsets(top: 0.0, leading: 16.0, bottom: 0.0, trailing: row.isExpanded == nil ? 16.0 : 0.0))
    }
}

/// Remembers which folders show their subfolders. They're closed until someone opens them.
@MainActor
@Observable
final class FolderExpansion {
    static let shared: FolderExpansion = FolderExpansion()

    /// - Parameter defaults: Where to remember them between launches.
    init(_ defaults: UserDefaults = .standard) {
        self.defaults = defaults
        expanded = Set(defaults.stringArray(forKey: Self.key) ?? [])
    }

    private static let key: String = "expandedFolders"
    private let defaults: UserDefaults
    private var expanded: Set<String>

    func isExpanded(_ folder: String) -> Bool { expanded.contains(folder) }

    /// Shows what is in a mailbox.
    func open(_ mailbox: Mailbox, in manager: MailboxManager) {
        func path(_ folders: [Folder]) -> String? {
            folders.lazy.compactMap { $0.id == mailbox.id ? $0.path ?? $0.id : path($0.subfolders) }.first
        }
        guard let path: String = path(manager.folderManager.folders), !isExpanded("\(manager.account.id)/\(path)") else { return }
        toggle("\(manager.account.id)/\(path)")
    }

    func toggle(_ folder: String) {
        expanded.formSymmetricDifference([folder])
        defaults.set(expanded.sorted(), forKey: Self.key)
    }
}

/// A folder's place in the list.
struct MailboxRow: Identifiable {
    let folder: Folder
    let depth: Int
    /// What ``FolderExpansion`` knows the folder by: its account and path.
    let key: String
    /// Whether its subfolders are shown; `nil` if it has none.
    let isExpanded: Bool?

    var id: String { folder.id }

    /// The row for the inboxes of all accounts.
    static func allInboxes(unread: Int?) -> Self {
        let name: String = String(localized: "all_inboxes")
        let folder: Folder = Folder(name: name, path: nil, unreadEmails: unread, totalEmails: nil, id: "all", mailbox: nil)
        return Self(folder: folder, depth: 0, key: "all", isExpanded: nil)
    }

    var name: String { folder.mailbox?.role == .inbox ? String(localized: "inbox_header") : folder.name ?? "" }

    var systemImage: String {
        if key == "all" { return "tray.2" }
        return switch folder.mailbox?.role {
        case .inbox: "tray"
        case .drafts: "doc"
        case .sent: "paperplane"
        case .archive: "archivebox"
        case .junk: "xmark.bin"
        case .trash: "trash"
        default: "folder"
        }
    }

    /// Folders as rows, with the standard mailboxes first and the rest by name. Subfolders follow a folder that is open.
    @MainActor static func rows(_ folders: [Folder], in accountID: UUID, depth: Int = 0, expansion: FolderExpansion = .shared) -> [Self] {
        sorted(folders)
            .flatMap { folder in
                let key: String = "\(accountID)/\(folder.path ?? folder.id)"
                let isExpanded: Bool? = folder.subfolders.isEmpty ? nil : expansion.isExpanded(key)
                let row: Self = Self(folder: folder, depth: depth, key: key, isExpanded: isExpanded)
                return [row] + (isExpanded == true ? rows(folder.subfolders, in: accountID, depth: depth + 1, expansion: expansion) : [])
            }
    }

    /// Puts the standard mailboxes first and the rest by name.
    static func sorted(_ folders: [Folder]) -> [Folder] {
        folders.sorted { a, b in
            let (first, second): (Int, Int) = (order(a), order(b))
            return first == second ? (a.name ?? "").localizedStandardCompare(b.name ?? "") == .orderedAscending : first < second
        }
    }

    private static func order(_ folder: Folder) -> Int {
        let roles: [Mailbox.Role] = [.inbox, .drafts, .sent, .archive, .junk, .trash]
        return folder.mailbox?.role.flatMap { roles.firstIndex(of: $0) } ?? roles.count
    }
}
