// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import EmailAddress
import Foundation
import MIME
@testable import SMTP
import Testing

struct EmailTests {
    @Test func contentType() {
        #expect(Email.example.contentType == .text(.plain, .ascii))
    }

    @Test func messageID() {
        let id: UUID = UUID(uuidString: "A51D5B17-CA61-4FF1-A4A8-C717289B8F9E")!
        let date: Date = Date(timeIntervalSince1970: 1762463150.82521)
        #expect(Email(sender: "user@example.com", date: date, id: id).messageID == "<1762463150.A51D5B17@example.com>")
        #expect(Email(sender: "abc@", date: date, id: id).messageID == "<1762463150.A51D5B17>")
    }

    @Test func allRecipients() {
        #expect(
            Email.example.allRecipients == [
                "Recipient Name <recipient@example.com>",
                "no.name@exmaple.com",
                "Copied Recipient <cc@example.com>",
                "bcc@example.com"
            ]
        )
    }
}

struct MessageTests {
    private func headers(_ email: Email, includesBlindCopied: Bool = false) throws -> [String] {
        let source: String = String(decoding: try email.message(includesBlindCopied: includesBlindCopied), as: UTF8.self)
        return source.components(separatedBy: "\r\n\r\n")[0].replacingOccurrences(of: "\r\n ", with: " ").components(separatedBy: "\r\n")
    }

    //Expect: List To and Cc, and keep Bcc out of what is sent.
    @Test func message_listsRecipients() throws {
        let actual: [String] = try headers(.example)
        #expect(actual.contains("From: Sender Name <sender@example.com>"))
        #expect(actual.contains("To: Recipient Name <recipient@example.com>, no.name@exmaple.com"))
        #expect(actual.contains("Cc: Copied Recipient <cc@example.com>"))
        #expect(actual.contains("MIME-Version: 1.0"))
        #expect(!String(decoding: try Email.example.message(), as: UTF8.self).contains("bcc@example.com"))
        #expect(try headers(.example, includesBlindCopied: true).contains("Bcc: bcc@example.com"))
    }

    //Expect: Encode names and subjects that aren't ASCII, and quote names with special characters.
    @Test func message_encodesNames() throws {
        let email: Email = Email(
            sender: EmailAddress("jose@example.com", label: "José Núñez"), recipients: [EmailAddress("a@bücher.example", label: "Doe, \"J\" (Sales)")],
            subject: "Réunion à 9h — café ☕️ 👩‍👩‍👧‍👦 et encore beaucoup d'autres choses à discuter ensemble")
        let actual: [String] = try headers(email)
        #expect(actual.contains(#"To: "Doe, \"J\" (Sales)" <a@xn--bcher-kva.example>"#))
        let subject: String = try #require(actual.first { $0.hasPrefix("Subject: ") })
        #expect(try subject.headerDecoded() == "Subject: \(email.subject)")
        #expect(try #require(actual.first { $0.hasPrefix("From: ") }).headerDecoded() == "From: José Núñez <jose@example.com>")
        let source: String = String(decoding: try email.message(), as: UTF8.self)
        #expect(source.utf8.allSatisfy { $0 < 0x80 })
        #expect(source.components(separatedBy: "\r\n").allSatisfy { $0.count <= 78 })
    }

    //Expect: Never let text start a header of its own.
    //Case: When a subject, a name or an id from another email has line breaks in it.
    @Test func message_removesLineBreaks() throws {
        let email: Email = Email(
            sender: EmailAddress("a@example.com", label: "A\r\nBcc: x@example.com"), recipients: ["b@example.com"], subject: "Hi\r\nBcc: x@example.com\n\nBody",
            inReplyTo: ["<1@example.com>", "2@example.com>\r\nBcc: <x@example.com"], references: ["0@example.com", "<1@example.com>"])
        let actual: [String] = try headers(email)
        #expect(!actual.contains { $0.hasPrefix("Bcc") })
        #expect(actual.contains("In-Reply-To: <1@example.com>"))
        #expect(actual.contains("References: <0@example.com> <1@example.com>"))
    }

    //Expect: Refuse addresses that can't be sent to or that hold commands.
    @Test(arguments: ["a", "a@", "@b.example", "a b@c.example", "a>\r\nDATA@c.example", "a@b@c.example", "jösé@example.com", "a@c.example>"])
    func message_refusesInvalidAddress(_ address: String) {
        #expect(throws: SMTPError.self) { try Email(sender: "s@example.com", recipients: [EmailAddress(address, label: "x")]).message() }
    }

    //Expect: Fold a long subject where it has spaces, so that it reads the same.
    @Test func message_foldsLongSubject() throws {
        let subject: String = Array(repeating: "lorem ipsum", count: 30).joined(separator: " ")
        let source: String = String(decoding: try Email(sender: "s@example.com", recipients: ["r@example.com"], subject: subject).message(), as: UTF8.self)
        #expect(source.components(separatedBy: "\r\n").allSatisfy { $0.count <= 78 })
        #expect(source.replacingOccurrences(of: "\r\n ", with: " ").contains("Subject: \(subject)\r\n"))
    }

    //Expect: Double leading dots, and end every line the same way.
    @Test(arguments: [
        (".first\r\nmiddle\r\n.\r\n..two\r\nend.", "..first\r\nmiddle\r\n..\r\n...two\r\nend.\r\n"), ("a\n.\nb", "a\r\n..\r\nb\r\n"), ("a\r.\rb\r\n", "a\r\n..\r\nb\r\n"),
        ("a\n\r\nb", "a\r\n\r\nb\r\n"), ("", "")
    ]) func dotStuffed(_ input: String, _ expected: String) {
        #expect(String(decoding: Data(input.utf8).dotStuffed, as: UTF8.self) == expected)
    }

    //Expect: Read the text back as it was typed.
    @Test func textPart_keepsText() throws {
        let text: String = "Hé! 1 = 1  \n.\n\nFrom here \t\n" + String(repeating: "très long ", count: 40) + "👋"
        let part: Part = Part(text: text)
        #expect(part.decodedText.replacingOccurrences(of: "\r\n", with: "\n") == text)
        #expect(String(decoding: part.data, as: UTF8.self).components(separatedBy: "\r\n").allSatisfy { $0.count <= 76 })
    }
}

extension Email {
    static var example: Self {
        Self(
            sender: "Sender Name <sender@example.com>",
            recipients: [
                "Recipient Name <recipient@example.com>",
                "no.name@exmaple.com"
            ],
            copied: [
                "Copied Recipient <cc@example.com>"
            ],
            blindCopied: [
                "bcc@example.com"
            ],
            subject: "Example email subject",
            date: Date(timeIntervalSince1970: 1762463150.82521),
            body: try! Body("Content-Type: text/plain; charset=\"US-ASCII\"\(crlf)\(crlf)Plain text body content (using only US-ASCII characters)\(crlf)"),
            id: UUID(uuidString: "A51D5B17-CA61-4FF1-A4A8-C717289B8F9E")!
        )
    }
}
