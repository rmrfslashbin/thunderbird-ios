// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import IMAP
import Testing

struct MailboxNameTests {
    @Test func stringInit() {
        #expect(Mailbox.Name("Inbox") == .inbox)
        #expect(Mailbox.Name("").debugDescription == "")
    }

    // MARK: CustomStringConvertible
    @Test func description() {
        #expect(Mailbox.Name.inbox.description == "INBOX")
        #expect(Mailbox.Name("Deleted Items").description == "Deleted Items")
        #expect(Mailbox.Name("Sent").description == "Sent")
    }

    //Expect: Show the name that a person gave, and send it as servers expect.
    @Test(arguments: [("Café", "Caf&AOk-"), ("Work/日本", "Work/&ZeVnLA-"), ("Q&A", "Q&-A"), ("🎄", "&2DzfhA-"), ("Plain", "Plain")]) func encoding(_ name: String, _ encoded: String) {
        #expect(Mailbox.Name(name).bytes == Array(encoded.utf8))
        #expect(Mailbox.Name(Array(encoded.utf8)).description == name)
    }
}

struct MailboxPathTests {
    @Test func lastPathComponents() throws {
        #expect(try Mailbox.Path(name: "[Gmail]/INBOX", pathSeparator: "/").lastPathComponent == "INBOX")
        #expect(try Mailbox.Path(name: "Saved:Saved IMs", pathSeparator: ":").lastPathComponent == "Saved IMs")
        #expect(try Mailbox.Path(name: "Deleted Items", pathSeparator: nil).lastPathComponent == "Deleted Items")
        #expect(try Mailbox.Path(name: "Archived", pathSeparator: "/").lastPathComponent == "Archived")
    }
}
