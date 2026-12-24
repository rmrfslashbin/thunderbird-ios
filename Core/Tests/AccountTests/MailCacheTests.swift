// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import Account
import EmailAddress
import Foundation
import IMAP
import MIME
import Testing

struct MailCacheTests {
    private let url: URL = .temporaryDirectory.appending(path: "MailCacheTests-\(UUID())", directoryHint: .isDirectory)
    private let accountID: UUID = UUID()

    //Expect: Everything the list, the reader and a reply need survives.
    @Test func page() async throws {
        let cache: MailCache = MailCache(url)
        defer { try? FileManager.default.removeItem(at: url) }
        let email: Email = Email(
            from: [EmailAddress("zoë@example.com", label: "Zoë")], to: [EmailAddress("a@example.com")], received: Date(timeIntervalSince1970: 1.5),
            messageID: ["<1@x>"], inReplyTo: ["<0@x>"], references: ["<0@x>"], subject: "Café 👋", flags: [.seen, .flagged, Flag("$Forwarded")], hasAttachments: true,
            preview: "Hé", blobID: "b", uid: 7, mailboxName: "INBOX", uidValidity: 9, id: "INBOX.9.7")
        await cache.save(EmailPage(emails: [email], hasOlder: true, state: "s"), of: Mailbox("INBOX", role: .inbox), in: accountID)
        let page: EmailPage = try #require(await MailCache(url).page(of: Mailbox("Inbox", role: .inbox, id: "x"), in: accountID))
        let saved: Email = try #require(page.emails.first)
        #expect(page.hasOlder)
        #expect(page.state == "s")
        #expect(saved.from.flatMap(\.addresses) == [EmailAddress("zoë@example.com", label: "Zoë")])
        #expect(saved.received == email.received)
        #expect(saved.references == email.references)
        #expect(saved.subject == email.subject)
        #expect(saved.flags == email.flags)
        #expect(saved.uid == email.uid)
        #expect(saved.uidValidity == email.uidValidity)
        #expect(saved.id == email.id)
        #expect(await cache.page(of: Mailbox("Sent"), in: accountID) == nil)
        #expect(await cache.page(of: Mailbox("INBOX", role: .inbox), in: UUID()) == nil)
    }

    //Expect: Keep how to leave a mailing list, and know which emails were kept before that was read.
    @Test func body_unsubscribe() async throws {
        let cache: MailCache = MailCache(url)
        defer { try? FileManager.default.removeItem(at: url) }
        let email: Email = Email(id: "1")
        await cache.save(EmailBody(text: "Hi", unsubscribe: .page(URL(string: "https://example.com")!)), of: email, in: accountID)
        let body: EmailBody = try #require(await cache.body(of: email, in: accountID))
        #expect(body.unsubscribe == .page(URL(string: "https://example.com")!))
        #expect(!body.isIncomplete)
        let folder: URL = url.appending(path: "\(accountID)/messages")
        let file: URL = try #require(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        try Data(#"{"text": "Hi", "attachments": []}"#.utf8).write(to: file)
        #expect(await cache.body(of: email, in: accountID)?.isIncomplete == true)
        #expect(await cache.body(of: email, in: accountID)?.text == "Hi")
    }

    //Expect: The text, pictures and files come back as they were.
    @Test func body() async throws {
        let cache: MailCache = MailCache(url)
        defer { try? FileManager.default.removeItem(at: url) }
        let source: String = """
            Content-Type: multipart/mixed; boundary="b"

            --b
            Content-Type: text/html; charset=utf-8

            <p>Hé</p><img src="cid:logo@x">
            --b
            Content-Type: image/png
            Content-ID: <logo@x>
            Content-Disposition: inline
            Content-Transfer-Encoding: base64

            AAEC
            --b
            Content-Type: application/pdf; name="Zoë; 1.pdf"
            Content-Disposition: attachment; filename="Zoë; 1.pdf"
            Content-Transfer-Encoding: base64

            AwQF
            --b--
            """
        let body: EmailBody = try EmailBody(body: try MIME.Body(Data(source.replacingOccurrences(of: "\n", with: "\r\n").utf8)))
        try #require(body.attachments.count == 2)
        let email: Email = Email(id: "a/../b")
        await cache.save(body, of: email, in: accountID)
        let saved: EmailBody = try #require(await cache.body(of: email, in: accountID))
        #expect(saved.html() == body.html())
        #expect(saved.files.map(\.filename) == body.files.map(\.filename))
        #expect(saved.attachments.map(\.data) == body.attachments.map(\.data))
        #expect(await cache.hasBody(of: email, in: accountID))
        #expect(await !cache.hasBody(of: Email(id: "c"), in: accountID))
    }

    //Expect: Remove what was saved first once there is too much.
    @Test func prune() async throws {
        let cache: MailCache = MailCache(url, limit: 5_000)
        defer { try? FileManager.default.removeItem(at: url) }
        for id in ["1", "2", "3"] {
            await cache.save(EmailBody(text: String(repeating: "x", count: 2_000)), of: Email(id: id), in: accountID)
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await !cache.hasBody(of: Email(id: "1"), in: accountID))
        #expect(await cache.hasBody(of: Email(id: "2"), in: accountID))
        #expect(await cache.hasBody(of: Email(id: "3"), in: accountID))
    }

    //Expect: Keep nothing of a removed account, even if a save comes late.
    @Test func remove() async {
        let cache: MailCache = MailCache(url)
        defer { try? FileManager.default.removeItem(at: url) }
        let mailbox = Mailbox("A/B", pathSeparator: "/", role: .archive, unreadEmails: 3, id: "m")
        await cache.save([mailbox], in: accountID)
        #expect(await cache.mailboxes(in: accountID) == [mailbox])
        await cache.remove(accountID)
        await cache.save([mailbox], in: accountID)
        #expect(await cache.mailboxes(in: accountID).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.appending(path: accountID.uuidString).path()))
    }

    //Expect: Put the people one writes to first, and leave out machines.
    @Test func correspondents() async {
        let account: Account = Account(identities: ["me@example.com"])
        let cache: MailCache = MailCache(.temporaryDirectory.appending(path: "\(UUID())", directoryHint: .isDirectory))
        let inbox: [Email] = [
            Email(from: [EmailAddress("news@example.com")]), Email(from: [EmailAddress("news@example.com")]), Email(from: [EmailAddress("no-reply@example.com")]),
            Email(from: [EmailAddress("Bob@example.com", label: "Bob")])
        ]
        await cache.save(EmailPage(emails: inbox), of: Mailbox("INBOX", role: .inbox), in: account.id)
        await cache.save(EmailPage(emails: [Email(from: [EmailAddress("ME@example.com")], to: [EmailAddress("bob@example.com")])]), of: Mailbox("Sent", role: .sent), in: account.id)
        #expect(await cache.correspondents(of: account).map(\.value) == ["Bob@example.com", "news@example.com"])
        await cache.addRecipients(["cat@example.com"], in: account.id)
        await cache.addRecipients(["dan@example.com", "CAT@example.com"], in: account.id)
        #expect(Set(await cache.correspondents(of: account).prefix(2).map(\.value)) == ["CAT@example.com", "dan@example.com"])
    }
}
