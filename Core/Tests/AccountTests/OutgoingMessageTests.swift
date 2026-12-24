// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import Account
import Foundation
@testable import MIME
import Testing

struct OutgoingMessageTests {
    private let account: Account = Account(identities: [EmailAddress("me@example.com", label: "Me")])

    private func email(
        from: EmailAddress = EmailAddress("ann@example.com", label: "Ann"), replyTo: [EmailAddress] = [], to: [EmailAddress] = ["ME@example.com", "bob@example.com"],
        cc: [EmailAddress] = ["cat@example.com", "ann@example.com"], subject: String = "Lunch", text: String = "Hi\n> old\n\nAnn\n"
    ) -> Email {
        Email(
            from: [from], replyTo: replyTo, to: to, cc: cc, messageID: ["<2@example.com>", "1234567890123456"], inReplyTo: ["<1@example.com>"], subject: subject,
            body: EmailBody(text: text))
    }

    //Expect: Answer the author, with the text quoted and the conversation continued.
    @Test func reply() {
        let message: OutgoingMessage = OutgoingMessage(replyingTo: email(), all: false, introduction: "Ann wrote:", in: account)
        #expect(message.to == [EmailAddress("ann@example.com", label: "Ann")])
        #expect(message.cc.isEmpty)
        #expect(message.subject == "Re: Lunch")
        #expect(message.text == "\n\nAnn wrote:\n> Hi\n>> old\n>\n> Ann\n")
        #expect(message.inReplyTo == ["<2@example.com>"])
        #expect(message.references == ["<1@example.com>", "<2@example.com>"])
        #expect(OutgoingMessage(replyingTo: email(subject: "RE: Lunch"), all: false, introduction: "", in: account).subject == "RE: Lunch")
    }

    //Expect: Include everyone once, and leave out one's own address.
    @Test func replyToAll() {
        let message: OutgoingMessage = OutgoingMessage(replyingTo: email(), all: true, introduction: "", in: account)
        #expect(message.to.map(\.value) == ["ann@example.com", "bob@example.com"])
        #expect(message.cc.map(\.value) == ["cat@example.com"])
    }

    //Expect: Answer where the author asks for it.
    @Test func reply_usesReplyTo() {
        #expect(OutgoingMessage(replyingTo: email(replyTo: ["list@example.com"]), all: false, introduction: "", in: account).to == ["list@example.com"])
    }

    //Expect: Write to the same people again.
    //Case: When answering one's own email.
    @Test func reply_toOwnEmail() {
        #expect(OutgoingMessage(replyingTo: email(from: "me@example.com", to: ["bob@example.com"]), all: false, introduction: "", in: account).to == ["bob@example.com"])
        #expect(OutgoingMessage(replyingTo: email(from: "me@example.com", to: ["me@example.com"]), all: false, introduction: "", in: account).to == ["me@example.com"])
    }

    //Expect: Read files back with the same name and content, whatever the name.
    @Test(arguments: ["a.pdf", "Größe.pdf", "say \"hi\".txt", "a\r\nBcc: x@example.com", "back\\slash.txt", ""]) func email_keepsFiles(_ name: String) throws {
        var message: OutgoingMessage = OutgoingMessage(from: account)
        message.to = ["bob@example.com"]
        message.text = "Voilà"
        let data: Data = Data((0..<1000).map { UInt8($0 % 256) })
        message.files = [OutgoingMessage.File(name: name, type: "application/pdf", data: data)]
        let source: Data = try message.email(from: "me@example.com").message()
        let body: EmailBody = try EmailBody(body: try MIME.Body(source))
        #expect(body.text == "Voilà")
        #expect(body.attachments.map(\.data) == [data])
        #expect(body.attachments.first?.filename ?? "" == name)
        #expect(!String(decoding: source, as: UTF8.self).contains("\nBcc"))
    }

    //Expect: Keep what was typed so far in a draft.
    @Test func draft_keepsUnfinishedAddresses() throws {
        var message: OutgoingMessage = OutgoingMessage(from: account)
        message.to = ["bo", "ann@example.com"]
        message.bcc = ["cat@example.com"]
        let source: String = String(decoding: try message.email(from: "me@example.com").message(includesBlindCopied: true, isDraft: true), as: UTF8.self)
        #expect(source.contains("To: bo,\r\n ann@example.com\r\n"))
        #expect(source.contains("Bcc: cat@example.com\r\n"))
        #expect(throws: SMTPError.invalidAddress("bo")) { try message.email(from: "me@example.com").message() }
    }

    //Expect: Replace a draft, unless it has formatting that would be lost.
    @Test func draft_keepsFormattedOriginal() {
        #expect(OutgoingMessage(draft: email(), in: account).draft != nil)
        let formatted: OutgoingMessage = OutgoingMessage(draft: Email(body: EmailBody(html: "<b>Hi</b>")), in: account)
        #expect(formatted.text == "Hi")
        #expect(formatted.draft == nil)
    }

    //Expect: Quote what a reader sees, without the code around it.
    @Test func htmlPlainText() {
        let html: String = """
            <html><head><title>T</title><style>p { color: red }</style></head><body><!-- no --><p>Hello&nbsp;Bob,</p>
            <p>Fish &amp; chips<br>at 5 &lt; 6</p><ul><li>One</li><li>Two</li></ul><script>x()</script><table><tr><td>A</td><td>B</td></tr><tr><td>C</td></tr></table></body></html>
            """
        #expect(html.htmlPlainText == "Hello Bob,\n\nFish & chips\nat 5 < 6\n\n• One\n• Two\n\nA B\n\nC")
    }

    //Expect: Come back the same after the app was closed.
    @Test func codable() throws {
        var message: OutgoingMessage = OutgoingMessage(replyingTo: email(), all: true, introduction: "", in: account)
        message.files = [OutgoingMessage.File(name: "a", type: "text/plain", data: Data([1, 2]))]
        #expect(try JSONDecoder().decode(OutgoingMessage.self, from: try JSONEncoder().encode(message)) == message)
    }

    //Expect: Send from the address that the email came to, with the name the account has for it.
    @Test func sender() throws {
        var account: Account = Account(identities: ["login@example.com", EmailAddress("me@example.com", label: "Me"), "shop@example.com"])
        #expect(OutgoingMessage(from: account).sender?.value == "login@example.com")
        account.set(EmailAddress("shop@example.com", label: "Shop"), replacing: "shop@example.com", isDefault: true)
        #expect(OutgoingMessage(from: account).sender == EmailAddress("shop@example.com", label: "Shop"))
        #expect(OutgoingMessage(replyingTo: email(), all: false, introduction: "", in: account).sender == EmailAddress("me@example.com", label: "Me"))
        #expect(OutgoingMessage(forwarding: email(), introduction: "", in: account).sender?.value == "me@example.com")
        #expect(OutgoingMessage(draft: email(from: "me@example.com", to: ["shop@example.com"]), in: account).sender?.value == "me@example.com")
        #expect(OutgoingMessage(replyingTo: email(to: ["list@example.com"]), all: false, introduction: "", in: account).sender?.value == "shop@example.com")
    }

    //Expect: Keep the address that signs in, and fall back on it when the default is removed.
    @Test func identities() throws {
        var account: Account = Account(identities: ["login@example.com"])
        account.set(EmailAddress("other@example.com", label: "New Name"), replacing: "login@example.com", isDefault: false)
        #expect(account.identities == [EmailAddress("login@example.com", label: "New Name")])
        account.set("me@example.com", replacing: nil, isDefault: true)
        account.set("me@example.com", replacing: nil, isDefault: true)
        #expect(account.identities.map(\.value) == ["login@example.com", "me@example.com"])
        account.set("I@example.com", replacing: "me@example.com", isDefault: true)
        #expect(account.sender?.value == "I@example.com")
        account.identities.removeLast()
        #expect(account.sender?.value == "login@example.com")
    }
}
