// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import Account
import Foundation
import Testing

struct AllInboxesTests {
    private let one: Account = Account("one@example.com")
    private let two: Account = Account("two@example.com")

    private func email(_ day: Double, in account: Account, uid: UInt32? = nil) -> Email {
        var email: Email = Email(received: Date(timeIntervalSince1970: day * 86_400.0), uid: uid.map { .init(rawValue: $0) }, id: "\(Int(day))")
        email.accountID = account.id
        return email
    }

    private func days(_ emails: [Email]) -> [String] { emails.map(\.serverID) }

    //Expect: Sort by date, and stop where one account's emails aren't all known.
    @Test func merged() {
        let page: EmailPage = .merged([
            EmailPage(emails: [email(9, in: one), email(7, in: one)], hasOlder: true),
            EmailPage(emails: [email(8, in: two), email(7, in: two), email(3, in: two)])
        ])
        #expect(days(page.emails) == ["9", "8", "7", "7"])
        #expect(page.hasOlder)
        let rest: EmailPage = .merged([EmailPage(emails: [email(2, in: one)]), EmailPage(emails: [email(3, in: two)])])
        #expect(days(rest.emails) == ["3", "2"])
        #expect(!rest.hasOlder)
        #expect(EmailPage.merged([]).emails.isEmpty)
    }

    //Expect: Go on after the last email that was kept, without losing one.
    //Case: When an old email was moved to the inbox lately.
    @Test func merged_unsorted() throws {
        let emails: [Email] = [email(9, in: one, uid: 5), email(1, in: one, uid: 4), email(8, in: one, uid: 3)]
        let page: EmailPage = .merged([EmailPage(emails: emails), EmailPage(emails: [email(6, in: two)], hasOlder: true)])
        #expect(days(page.emails) == ["9", "6"])
        #expect(try #require(page.emails.last(of: one)).uid?.rawValue == 5)
        #expect(days(try #require(EmailPage.merged([EmailPage(emails: emails, hasOlder: true)])).emails) == ["9", "8", "1"])
        #expect(emails.last(of: one)?.uid?.rawValue == 3)
    }

    //Expect: Tell apart what different accounts call the same, but call it that on the server.
    @Test func id() {
        #expect(email(1, in: one).id != email(1, in: two).id)
        #expect(EmailReference(email(1, in: one), in: one).id == "1")
    }

    //Expect: Fail if no account can be read.
    @Test func inboxPage() async {
        await #expect(throws: (any Error).self) { try await [one, two].inboxPage() }
    }

    //Expect: Keep the account with the email, and forget all of it with any account.
    @Test func cache() async {
        let cache: MailCache = MailCache(.temporaryDirectory.appending(path: "\(UUID())", directoryHint: .isDirectory))
        let inbox: Mailbox = Mailbox("INBOX", role: .inbox)
        await cache.save(EmailPage(emails: [email(1, in: one)]), of: inbox, in: .allInboxes)
        #expect(await cache.page(of: inbox, in: .allInboxes)?.emails.first?.accountID == one.id)
        #expect(await cache.page(of: inbox, in: .allInboxes)?.emails.first?.serverID == "1")
        await cache.remove(one.id)
        #expect(await cache.page(of: inbox, in: .allInboxes) == nil)
    }
}
