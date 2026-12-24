// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import Foundation
import Testing
@testable import Thunderbird

@MainActor @Suite("Mailbox list tests") struct MailboxListTests {
    @Test func rows_putStandardMailboxesFirst_andIndentSubfolders() {
        func folder(_ name: String, role: Mailbox.Role? = nil, subfolders: [Folder] = []) -> Folder {
            let mailbox: Mailbox = Mailbox(name, role: role)
            return Folder(name: name, path: name, unreadEmails: 0, totalEmails: 0, id: name, mailbox: mailbox, subfolders: subfolders)
        }
        let folders: [Folder] = [
            folder("Trash", role: .trash), folder("work 10"), folder("Work 2", subfolders: [folder("Zeta"), folder("Alpha")]), folder("INBOX", role: .inbox)
        ]
        let defaults: UserDefaults = UserDefaults(suiteName: "MailboxListTests")!
        defer { defaults.removePersistentDomain(forName: "MailboxListTests") }
        let (id, expansion): (UUID, FolderExpansion) = (UUID(), FolderExpansion(defaults))
        #expect(MailboxRow.rows(folders, in: id, expansion: expansion).map(\.name) == ["Inbox", "Trash", "Work 2", "work 10"])
        #expect(MailboxRow.rows(folders, in: id, expansion: expansion).map(\.isExpanded) == [nil, nil, false, nil])
        expansion.toggle("\(id)/Work 2")
        #expect(FolderExpansion(defaults).isExpanded("\(id)/Work 2"))
        #expect(!expansion.isExpanded("\(UUID())/Work 2"))
        let rows: [MailboxRow] = MailboxRow.rows(folders, in: id, expansion: expansion)
        #expect(rows.map(\.name) == ["Inbox", "Trash", "Work 2", "Alpha", "Zeta", "work 10"])
        #expect(rows.map(\.depth) == [0, 0, 0, 1, 1, 0])
        #expect(rows.map(\.systemImage) == ["tray", "trash", "folder", "folder", "folder", "folder"])
    }

    @Test func selection_isSame_whenOnlyCountsDiffer() {
        let id: UUID = UUID()
        let shown: MailboxSelection = MailboxSelection(accountID: id, mailbox: Mailbox("INBOX", role: .inbox))
        #expect(MailboxSelection(accountID: id, mailbox: Mailbox("Inbox", role: .inbox, unreadEmails: 4)).isSame(as: shown))
        #expect(!MailboxSelection(accountID: UUID(), mailbox: shown.mailbox).isSame(as: shown))
        #expect(!MailboxSelection(accountID: id, mailbox: Mailbox("Sent", role: .sent)).isSame(as: shown))
    }
}
