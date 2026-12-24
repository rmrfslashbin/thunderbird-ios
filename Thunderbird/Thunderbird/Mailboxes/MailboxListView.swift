// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI

/// Every account's mailboxes, with unread counts, and the way to Settings.
struct MailboxListView: View {
    /// - Parameters:
    ///   - shown: The mailbox whose emails are on screen.
    ///   - select: Called with the mailbox that was tapped.
    init(shown: MailboxSelection?, select: @escaping (MailboxSelection) -> Void) {
        self.shown = shown
        self.select = select
    }

    @Environment(AccountManager.self) private var accountManager: AccountManager
    @Environment(UnifiedMailboxManager.self) private var mailboxManager: UnifiedMailboxManager
    @Environment(\.scenePhase) private var scenePhase: ScenePhase
    @State private var refreshed: Date = .now
    @State private var showsSettings: Bool = false
    private let shown: MailboxSelection?
    private let select: (MailboxSelection) -> Void

    // MARK: View
    var body: some View {
        List {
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
            ToolbarItem(placement: .primaryAction) {
                Button("settings_header", systemImage: "gearshape") {
                    showsSettings = true
                }
            }
        }
        .sheet(isPresented: $showsSettings) {
            GeneralSettingsView()
        }
        .refreshable {
            await mailboxManager.refreshMailboxes()
        }
        .onChange(of: scenePhase) {
            guard scenePhase == .active, -refreshed.timeIntervalSinceNow > 30.0 else { return }
            refreshed = .now
            Task { await mailboxManager.refreshMailboxes() }  // For the numbers of unread emails
        }
        .task(id: accountManager.allAccounts) {
            mailboxManager.update(accounts: accountManager.allAccounts)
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
        ForEach(MailboxRow.rows(manager.folderManager.folders)) { row in
            if let mailbox: Mailbox = row.folder.mailbox {
                let selection: MailboxSelection = MailboxSelection(accountID: manager.account.id, mailbox: mailbox)
                Button {
                    select(selection)
                } label: {
                    MailboxRowView(row: row)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .listRowBackground(selection.isSame(as: shown) ? Color.accentColor.opacity(0.15) : nil)
                .accessibilityAddTraits(selection.isSame(as: shown) ? .isSelected : [])
            } else {
                MailboxRowView(row: row)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// One mailbox's icon, name and number of unread emails.
struct MailboxRowView: View {
    let row: MailboxRow
    var showsCount: Bool = true

    @ScaledMetric private var indent: CGFloat = 20.0

    // MARK: View
    var body: some View {
        Label {
            Text(verbatim: row.name)
        } icon: {
            Image(systemName: row.systemImage)
                .foregroundStyle(.tint)
        }
        .padding(.leading, indent * CGFloat(row.depth))
        .badge(showsCount ? row.folder.unreadEmails ?? 0 : 0)
    }
}

/// A folder's place in the list.
struct MailboxRow: Identifiable {
    let folder: Folder
    let depth: Int

    var id: String { folder.id }

    var name: String { folder.mailbox?.role == .inbox ? String(localized: "inbox_header") : folder.name ?? "" }

    var systemImage: String {
        switch folder.mailbox?.role {
        case .inbox: "tray"
        case .drafts: "doc"
        case .sent: "paperplane"
        case .archive: "archivebox"
        case .junk: "xmark.bin"
        case .trash: "trash"
        default: "folder"
        }
    }

    /// Folders and their subfolders as rows, with the standard mailboxes first and the rest by name.
    static func rows(_ folders: [Folder], depth: Int = 0) -> [Self] {
        folders
            .sorted { a, b in
                let (first, second): (Int, Int) = (order(a), order(b))
                return first == second ? (a.name ?? "").localizedStandardCompare(b.name ?? "") == .orderedAscending : first < second
            }
            .flatMap { [Self(folder: $0, depth: depth)] + rows($0.subfolders, depth: depth + 1) }
    }

    private static func order(_ folder: Folder) -> Int {
        let roles: [Mailbox.Role] = [.inbox, .drafts, .sent, .archive, .junk, .trash]
        return folder.mailbox?.role.flatMap { roles.firstIndex(of: $0) } ?? roles.count
    }
}
