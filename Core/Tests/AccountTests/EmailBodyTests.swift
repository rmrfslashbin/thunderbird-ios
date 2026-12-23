// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import Account
import Testing
import Foundation

struct EmailBodyTests {
    private func body(_ source: String, encoding: String.Encoding = .utf8) throws -> EmailBody {
        try EmailBody(body: try Body(source.data(using: encoding)!))
    }

    @Test func text_isRead_whenSentAs8Bit() throws {
        #expect(try body("Content-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: 8bit\r\n\r\nCafé ☕").text == "Café ☕")
        #expect(try body("Content-Type: text/plain; charset=windows-1252\r\n\r\nIt’s €20", encoding: .windowsCP1252).text == "It’s €20")
        #expect(try body("Content-Type: text/plain; charset=koi8-r\r\n\r\nПривет", encoding: .init(rawValue: 0x8000_0A02)).text == "Привет")
    }

    @Test func text_isRead_whenCharsetIsWrongOrMissing() throws {
        #expect(try body("Subject: x\r\n\r\nHello").text == "Hello")
        #expect(try body("Content-Type: text/plain; charset=us-ascii\r\n\r\nCafé").text == "Café")
        #expect(try body("Content-Type: text/plain; charset=no-such\r\n\r\nIt’s", encoding: .windowsCP1252).text == "It’s")
    }

    @Test func text_keepsItsOwnIndentation() throws {
        #expect(try body("Content-Type: text/plain\r\n\r\nList:\r\n\tone\r\n <b>\r\n beta").text == "List:\n\tone\n <b>\n beta")
    }

    @Test func attachments_includeAttachedTextAndMessages() throws {
        let source: String = """
            Content-Type: multipart/mixed; boundary=b

            --b
            Content-Type: text/plain

            Hello
            --b
            Content-Type: text/plain; name="notes.txt"
            Content-Disposition: attachment; filename="notes; final.txt"

            Notes
            --b
            Content-Type: message/rfc822

            Subject: Forwarded

            Inner
            --b
            Content-Type: text/calendar; name="invite.ics"

            BEGIN:VCALENDAR
            --b--
            """
        let body: EmailBody = try body(source)
        #expect(body.text == "Hello")
        #expect(body.attachments.map(\.filename) == ["notes; final.txt", nil, "invite.ics"])
        #expect(body.attachments[1].contentType == .message("rfc822"))
    }

    @Test func attachments_haveTheFile_whenMessageIsOnlyAFile() throws {
        let body: EmailBody = try body("Content-Type: application/pdf; name=scan.pdf\nContent-Transfer-Encoding: base64\n\nSGVsbG8=")
        #expect(body.text == nil)
        #expect(body.attachments.first?.filename == "scan.pdf")
        #expect(body.attachments.first?.data == Data("Hello".utf8))
    }

    @Test func files_leaveOutPicturesShownInPlace() {
        let logo: EmailAttachment = EmailAttachment(data: Data("x".utf8), contentType: .image("png"), contentDisposition: .inline(.init(filename: "a.png")), contentID: "<logo@x>")
        let other: EmailAttachment = EmailAttachment(data: Data("y".utf8), contentType: .image("png"), contentID: "<other@x>")
        let body: EmailBody = EmailBody(html: "<img src=\"cid:logo%40x\"> See a.png", attachments: [logo, other])
        #expect(body.files.map(\.contentID) == ["<other@x>"])
        #expect(body.html() == "<img src=\"data:image/png;base64,eA==\"> See a.png")
    }

    @Test func text_isRead_whenMessageIsCutShort() throws {
        #expect(try body("Content-Type: multipart/mixed; boundary=b\n\n--b\n\nHello\n--bc\nStill hello").text == "Hello\n--bc\nStill hello")
    }
}

extension EmailBodyTests {
    @Test(arguments: uuids) func bodyInit(_ uuid: String) throws {
        let body: EmailBody = try EmailBody(body: try Body(.mock(uuid)))
        switch uuid {
        case "2EA571DD":
            #expect(body.attachments.isEmpty == true)
            #expect(body.html(.none)?.count == 4239)
            #expect(body.text == nil)
        case "976C6A94":
            #expect(body.attachments.isEmpty == true)
            #expect(body.html(.none)?.count == 27277)
            #expect(body.text?.count == 1842)
        case "86925F24":
            #expect(body.attachments.isEmpty == true)
            #expect(body.html(.none)?.count == 3243)
            #expect(body.text?.count == 2172)
        case "7A690F43":
            #expect(body.attachments.isEmpty == true)
            #expect(body.html(.none) == nil)
            #expect(body.text?.count == 1591)
        case "60EB5CAE":
            #expect(body.attachments.isEmpty == true)
            #expect(body.html(.none) == nil)
            #expect(body.text?.count == 2387)
        case "F02140B7":
            #expect(body.attachments.count == 1)
            #expect(body.html(.none)?.count == 2742)
            #expect(body.text == nil)
        case "BFA06D93":
            #expect(body.attachments.isEmpty == true)
            #expect(body.html(.none)?.count == 65625)
            #expect(body.text?.count == 599)
        case "89526045":
            #expect(body.attachments.isEmpty == true)
            #expect(body.html(.none)?.count == 8072)
            #expect(body.text == nil)
        case "E18BEE81":
            #expect(body.attachments.isEmpty == true)
            #expect(body.html(.none)?.count == 18084)
            #expect(body.text?.count == 962)
        case "2874E3C9":
            #expect(body.attachments.count == 1)
            #expect(body.html(.none)?.count == 34179)
            #expect(body.text == nil)
        case "1759430F":
            #expect(body.attachments.isEmpty == true)
            #expect(body.html(.none)?.count == 15687)
            #expect(body.text?.count == 2916)
        case "E1FA0690":
            #expect(body.attachments.isEmpty == true)
            #expect(body.html(.none)?.count == 126076)
            #expect(body.text?.count == 15450)
        case "CFD4D3A3":
            #expect(body.attachments.count == 5)
            #expect(body.html(.none)?.count == 5351)
            #expect(body.text?.count == 1492)
        default:
            throw URLError(.fileDoesNotExist)
        }
    }
}

extension Data {
    static func mock(_ uuid: String) throws -> Self {
        try Bundle.module.data(forResource: "mime-body-\(uuid).eml")
    }
}

// Short UUID strings correspond to `mime-body`-prefixed `.eml` file in test `Resources`
private let uuids: [String] = [
    "2EA571DD",
    "976C6A94",
    "86925F24",
    "7A690F43",
    "60EB5CAE",
    "F02140B7",
    "BFA06D93",
    "89526045",
    "E18BEE81",
    "2874E3C9",
    "1759430F",
    "E1FA0690",
    "CFD4D3A3"
]
