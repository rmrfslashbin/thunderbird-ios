// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import Account
import Testing

struct AccountFoldersTests {
    private static func imap(_ names: String...) -> [Mailbox] {
        names.map { Mailbox($0, pathSeparator: "/", role: $0 == "Trash" ? .trash : $0 == "INBOX" ? .inbox : nil) }
    }

    private static let jmap: [Mailbox] = [
        Mailbox("Trash", role: .trash, id: "t"), Mailbox("Old", parentID: "t", id: "o"), Mailbox("Older", parentID: "o", id: "p"), Mailbox("A/B", id: "a"),
        Mailbox("Old", parentID: "a", id: "b")
    ]

    //Expect: Say what a server calls a folder.
    @Test func path() throws {
        let mailboxes: [Mailbox] = Self.imap("INBOX", "Trash", "Work")
        #expect(try mailboxes.path("New", in: nil) == "New")
        #expect(try mailboxes.path("New", in: mailboxes[2]) == "Work/New")
        #expect(try Self.imap("INBOX", "INBOX/Work").path("New", in: nil) == "INBOX/New")
        #expect(try Self.imap("INBOX").path("New", in: nil) == "New")
        #expect(try Self.jmap.path("C/D", in: Self.jmap[3]) == "C/D")
    }

    //Expect: Refuse a name that is taken in the same place, or that would make two folders.
    //Case: A folder that keeps its name.
    @Test func path_refused() throws {
        let mailboxes: [Mailbox] = Self.imap("INBOX", "Trash", "Work", "Work/New")
        #expect(throws: FolderError.exists("Work")) { try mailboxes.path("Work", in: nil) }
        #expect(throws: FolderError.exists("New")) { try mailboxes.path("New", in: mailboxes[2]) }
        #expect(throws: FolderError.separator("/")) { try mailboxes.path("a/b", in: nil) }
        #expect(throws: FolderError.exists("Old")) { try Self.jmap.path("Old", in: Self.jmap[3]) }
        #expect(try mailboxes.path("New", in: nil) == "New")
        #expect(try mailboxes.path("Work", in: nil, for: mailboxes[2]) == "Work")
    }

    //Expect: Find all that is inside a folder, the ones that hold others first.
    //Case: Levels that aren't mailboxes, and names that only begin alike.
    @Test func descendants() {
        let mailboxes: [Mailbox] = Self.imap("Work/a/b", "Work", "Workshop", "Work/a", "Work/x/y")
        #expect(mailboxes.descendants(of: mailboxes[1]).map(\.name) == ["Work/a", "Work/a/b", "Work/x/y"])
        #expect(Self.jmap.descendants(of: Self.jmap[0]).map(\.id) == ["o", "p"])
        #expect(Self.jmap.parent(of: Self.jmap[2])?.id == "o")
        #expect(Self.jmap.parent(of: Self.jmap[0]) == nil)
    }

    //Expect: Delete for good only what is in the trash already, or if there is none.
    @Test func removal() {
        let account: Account = Account(name: "Me", servers: [Server(.jmap, connectionSecurity: .tls, username: "me", hostname: "example.com")])
        #expect(account.removal(of: Self.jmap[3], in: Self.jmap) == .trash)
        #expect(account.removal(of: Self.jmap[4], in: Self.jmap) == .trash)
        #expect(account.removal(of: Self.jmap[2], in: Self.jmap) == .permanent)
        #expect(account.removal(of: Self.jmap[3], in: [Self.jmap[3]]) == .permanent)
        let gmail: Account = Account(name: "Me", servers: [Server(.smtp, connectionSecurity: .tls, username: "me", hostname: "smtp.gmail.com")])
        #expect(gmail.removal(of: Self.jmap[3], in: Self.jmap) == .label)
    }

    //Expect: Leave out the trash and junk, unless the search starts there, and name the folder that an email is in.
    @Test func searchEverywhere() {
        let inbox: Mailbox = Mailbox("INBOX", role: .inbox, id: "i")
        let archive: Mailbox = Mailbox("Archives", id: "a")
        let year: Mailbox = Mailbox("2026", parentID: "a", id: "y")
        let trash: Mailbox = Mailbox("Trash", role: .trash, id: "t")
        let junk: Mailbox = Mailbox("Junk", role: .junk, id: "j")
        let mailboxes: [Mailbox] = [inbox, archive, year, trash, junk]
        #expect(mailboxes.leftOut(of: inbox) == [trash, junk])
        #expect(mailboxes.leftOut(of: trash) == [junk])
        #expect(mailboxes.location(of: ["y": true], besides: [trash, junk])?.path == "Archives/2026")
        #expect(mailboxes.location(of: ["t": true, "y": true], besides: [trash, junk])?.mailbox == year)
        #expect(mailboxes.location(of: ["y": true, "i": true], besides: [])?.mailbox == inbox)
        #expect(mailboxes.location(of: ["t": true], besides: [trash]) == nil)
    }
}
