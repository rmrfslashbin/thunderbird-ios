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
        message.plainText = "Voilà"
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

    //Expect: Send formatted text in both versions, next to the files, and read it back the same to continue a draft.
    @Test(arguments: [
        [TextRun("Hi "), TextRun("Bob", style: .bold), TextRun(",\n\nall "), TextRun("of it", style: [.bold, .italic, .underline, .strikethrough]), TextRun(" <b>&amp;\n")],
        [TextRun("  two  spaces\u{A0}\n "), TextRun("a", style: .italic), TextRun("\n\nAnn wrote:\n> one\n>> two\n>\n> three\nend")],
        [TextRun("see "), TextRun("this", link: URL(string: "https://example.com/?a=1&b=\u{22}2")), TextRun("\n\n\n")]
    ]) func formatting(_ runs: [TextRun]) throws {
        var message: OutgoingMessage = OutgoingMessage(from: account)
        message.to = ["bob@example.com"]
        message.runs = runs
        message.files = [OutgoingMessage.File(name: "a", type: "application/pdf", data: Data([1, 2]))]
        #expect(try JSONDecoder().decode(OutgoingMessage.self, from: try JSONEncoder().encode(message)) == message)
        let body: EmailBody = try EmailBody(body: try MIME.Body(try message.email(from: "me@example.com").message()))
        #expect(body.text?.replacingOccurrences(of: "\r\n", with: "\n") == runs.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(body.attachments.count == 1)
        let draft: OutgoingMessage = OutgoingMessage(draft: Email(body: body), in: account)
        #expect(draft.runs == runs)
        #expect(draft.draft != nil)
    }

    //Expect: Keep the text of formatted quotes. The marks themselves and line ends have no formatting.
    @Test func formatting_quoted() throws {
        let runs: [TextRun] = [TextRun("> x\n> y", style: .bold)]
        #expect([TextRun](html: runs.html, text: "> x\n> y") == [TextRun("> "), TextRun("x", style: .bold), TextRun("\n> "), TextRun("y", style: .bold)])
    }

    //Expect: Write HTML that others show as intended, without anything that isn't a web or mail link.
    @Test func html() {
        let runs: [TextRun] = [TextRun("a <\n> b\n"), TextRun("c", style: .bold, link: URL(string: "javascript:x()")), TextRun("\nd", link: URL(string: "mailto:x@example.com"))]
        #expect(
            runs.html.contains(
                "<body class=\"underveil-mail\">a &lt;<br>\n<blockquote type=\"cite\">b<br>\n</blockquote><b>c</b><br>\n<a href=\"mailto:x@example.com\">d</a></body>"))
    }

    //Expect: Keep a message plain when it has no formatting, or none any more.
    @Test func formatting_removed() throws {
        var message: OutgoingMessage = OutgoingMessage(from: account)
        message.to = ["bob@example.com"]
        message.runs = [TextRun("a", style: .bold)]
        message.runs = [TextRun("a"), TextRun("b")]
        #expect(message.plainText == "ab")
        #expect(try !String(decoding: message.email(from: "me@example.com").message(), as: UTF8.self).contains("multipart"))
    }

    //Expect: Leave a draft alone that another app changed after it was written here.
    @Test func formatting_changedElsewhere() {
        let html: String = [TextRun("Hi", style: .bold)].html
        #expect([TextRun](html: html, text: "Hi") == [TextRun("Hi", style: .bold)])
        #expect([TextRun](html: html, text: "Hi!") == nil)
        #expect([TextRun](html: html.replacing("<b>", with: "<b><img src=\"x\">"), text: "Hi") == nil)
    }

    private var signing: Account {
        var account: Account = Account(identities: ["me@example.com", "shop@example.com", "bare@example.com"])
        account.setSignature(" Me\nMain St \n", for: "ME@example.com")
        account.setSignature("The Shop", for: "shop@example.com")
        return account
    }

    //Expect: End a new message with the sender's signature, and change it with the sender.
    @Test func signature() throws {
        var message: OutgoingMessage = OutgoingMessage(from: signing)
        #expect(message.text == "\n\n-- \nMe\nMain St")
        #expect(message.isUnchanged(from: message))
        message.runs = [TextRun("Hi", style: .bold), TextRun(message.text)]
        message.setSender("shop@example.com", in: signing)
        #expect(message.runs == [TextRun("Hi", style: .bold), TextRun("\n\n-- \nThe Shop")])
        message.setSender("bare@example.com", in: signing)
        #expect(message.runs == [TextRun("Hi", style: .bold)])
        message = try JSONDecoder().decode(OutgoingMessage.self, from: JSONEncoder().encode(message))
        message.setSender("me@example.com", in: signing)
        #expect(message.text == "Hi\n\n-- \nMe\nMain St")
    }

    //Expect: Leave the text alone.
    //Case: When the signature was changed by hand.
    @Test func signature_edited() {
        var message: OutgoingMessage = OutgoingMessage(from: signing)
        message.plainText = "Hi, Me"
        message.setSender("shop@example.com", in: signing)
        #expect(message.text == "Hi, Me")
        #expect(message.sender?.value == "shop@example.com")
    }

    //Expect: Sign above the quoted email, without the dashes that would hide it.
    @Test func signature_reply() {
        let quote: String = "\n\nAnn wrote:\n> Hi\n>> old\n>\n> Ann\n"
        var message: OutgoingMessage = OutgoingMessage(replyingTo: email(), all: false, introduction: "Ann wrote:", in: signing)
        #expect(message.text == "\n\nMe\nMain St" + quote)
        message.setSender("bare@example.com", in: signing)
        #expect(message.text == quote)
        message.plainText = "Yes" + quote
        message.setSender("shop@example.com", in: signing)
        #expect(message.text == "Yes\n\nThe Shop" + quote)
    }

    //Expect: Continue a draft with the signature that it has, once.
    @Test func signature_draft() throws {
        var message: OutgoingMessage = OutgoingMessage(from: signing)
        message.runs = [TextRun("Hi", style: .bold), TextRun(message.text)]
        let part: MIME.Part = try MIME.Part(text: message.text, html: message.runs.html)
        #expect(part.data.count > 0)
        let draft: OutgoingMessage = OutgoingMessage(draft: email(text: message.text), in: signing)
        #expect(draft.text == message.text)
        #expect([TextRun](html: message.runs.html, text: message.text)?.map(\.text).joined() == message.text)
    }
}
