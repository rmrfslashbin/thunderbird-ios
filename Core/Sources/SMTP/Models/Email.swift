// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import EmailAddress
import Foundation
import MIME

/// An email to send: its addresses, subject, date and MIME body. ``SMTPClient`` sends `Email`.
public struct Email: Identifiable, Sendable {
    /// The From address, also used for `MAIL FROM`.
    public let sender: EmailAddress
    /// The To addresses.
    public let recipients: [EmailAddress]
    /// The Cc addresses. They receive the email, but no `Cc` header is written; see `RequestEncoder`.
    public let copied: [EmailAddress]
    /// The Bcc addresses. They receive the email and, as Bcc should be, aren't listed in its headers.
    public let blindCopied: [EmailAddress]
    public let subject: String
    /// When the email was written. It's sent as the `Date` header and is part of the ``messageID``.
    public let date: Date
    /// The ids of the email that this one answers, and of the emails before it.
    public let inReplyTo: [String]
    public let references: [String]
    /// The MIME body, written after the headers.
    public let body: Body

    /// The content type of the body.
    public var contentType: MIME.ContentType { body.contentType }

    /// The `Message-ID` header, made from the sender's host, the date and ``id``, so the same email always has the
    /// same ID, such as `<1762463150.A51D5B17@example.com>`.
    ///
    /// - Note: If the sender's address has no host, the ID has no `@` part, which
    ///   [RFC 5322](https://www.rfc-editor.org/rfc/rfc5322#section-3.6.4) doesn't allow.
    public var messageID: MessageID {
        MessageID(sender.host ?? "", date: date, uuid: id)
    }

    /// Make an email.
    ///
    /// - Parameters:
    ///   - sender: The From address.
    ///   - recipients: The To addresses.
    ///   - copied: The Cc addresses.
    ///   - blindCopied: The Bcc addresses.
    ///   - subject: The subject. Empty by default.
    ///   - date: When the email was written. Defaults to now.
    ///   - body: The MIME body. Defaults to an empty plain text body.
    ///   - id: The email's identity, used for the ``messageID``. Defaults to a new UUID.
    public init(
        sender: EmailAddress,
        recipients: [EmailAddress] = [],
        copied: [EmailAddress] = [],
        blindCopied: [EmailAddress] = [],
        subject: String = "",
        date: Date = Date(),
        inReplyTo: [String] = [],
        references: [String] = [],
        body: Body = .empty,
        id: UUID = UUID()
    ) {
        self.sender = sender
        self.recipients = recipients
        self.copied = copied
        self.blindCopied = blindCopied
        self.subject = subject
        self.date = date
        self.inReplyTo = inReplyTo
        self.references = references
        self.body = body
        self.id = id
    }

    /// Everyone who receives the email: To, then Cc, then Bcc.
    var allRecipients: [EmailAddress] { recipients + copied + blindCopied }

    // MARK: Identifiable
    /// The email's identity, also the source of the unique part of the ``messageID``.
    public let id: UUID
}

extension Email {
    /// The email's source: https://www.rfc-editor.org/rfc/rfc5322
    ///
    /// - Parameters:
    ///   - includesBlindCopied: Whether to list the Bcc recipients. Only for the sender's own copy; the others must not learn
    ///     of them.
    ///   - isDraft: Whether to keep addresses that aren't complete yet, instead of refusing them.
    /// - Throws: ``SMTPError/invalidAddress(_:)``
    public func message(includesBlindCopied: Bool = false, isDraft: Bool = false) throws -> Data {
        var headers: [String] = ["From: \(try sender.headerValue)"]
        for (name, addresses) in [("To", recipients), ("Cc", copied), ("Bcc", includesBlindCopied ? blindCopied : [])] where !addresses.isEmpty {
            headers.append("\(name): \(try addresses.map { isDraft ? $0.draftHeaderValue : try $0.headerValue }.joined(separator: ",\(crlf) "))")
        }
        headers.append("Date: \(date.rfc822Format())")
        headers.append("Message-ID: \(messageID)")
        for (name, ids) in [("In-Reply-To", inReplyTo), ("References", references)] {
            let ids: [String] = ids.compactMap(\.asMessageID)
            guard !ids.isEmpty else { continue }
            headers.append("\(name): \(ids.joined(separator: "\(crlf) "))")
        }
        headers.append("Subject: \(subject.unstructuredHeaderValue(after: "Subject: ".count))")
        if !body.headers.contains(.mimeVersion) {
            headers.append("\(Header.mimeVersion)")
        }
        return Data((headers.joined(separator: crlf) + crlf).utf8) + body.rawValue
    }

    /// Every recipient once, as the server needs them.
    public var envelopeRecipients: [String] {
        get throws {
            var seen: Set<String> = []
            return try allRecipients.map { try $0.envelopeAddress }.filter { seen.insert($0.lowercased()).inserted }
        }
    }
}

extension EmailAddress {
    /// The address alone, in ASCII.
    public var envelopeAddress: String {
        get throws {
            let parts: [Substring] = value.split(separator: "@", omittingEmptySubsequences: false)
            guard parts.count == 2, let local: Substring = parts.first, !local.isEmpty,
                // Quoted names with spaces and the like exist in the standard only; here they'd be a way to add commands
                local.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F && !"<>()[]\\,;:\"".utf8.contains($0) }),
                let host: String = URLComponents(string: "http://\(parts[1])")?.encodedHost, !host.isEmpty,  // Names like bücher.example in ASCII
                host.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F && !"<>()\\,;\"%".utf8.contains($0) })
            else {
                throw SMTPError.invalidAddress(value)
            }
            return "\(local)@\(host)"
        }
    }

    /// The address with its name, or whatever has been typed so far.
    var draftHeaderValue: String {
        if let value: String = try? headerValue { return value }
        let value: String = value.withoutControlCharacters.replacing(/[<>",;:()\\]/, with: " ")
        return value.isPlainHeaderText ? value : value.encodedWords(after: 6)
    }

    /// The address with its name.
    var headerValue: String {
        get throws {
            let address: String = try envelopeAddress
            let name: String = (label ?? "").withoutControlCharacters
            guard !name.isEmpty else { return address }
            if !name.isPlainHeaderText {
                return "\(name.encodedWords(after: 6)) <\(address)>"
            }
            let isSimple: Bool = name.utf8.allSatisfy { Character(UnicodeScalar($0)).isLetter || Character(UnicodeScalar($0)).isNumber || " -'".utf8.contains($0) }
            return isSimple ? "\(name) <\(address)>" : "\"\(name.replacing("\\", with: "\\\\").replacing("\"", with: "\\\""))\" <\(address)>"
        }
    }
}

extension String {
    /// Text from an email or a text field, without anything that could end a header and start another.
    var withoutControlCharacters: String {
        String(String.UnicodeScalarView(unicodeScalars.map { $0.properties.generalCategory == .control || "\u{2028}\u{2029}".unicodeScalars.contains($0) ? " " : $0 }))
            .trimmingCharacters(in: .whitespaces)
    }

    /// Whether the text can be written as it is.
    var isPlainHeaderText: Bool { utf8.allSatisfy { $0 < 0x7F } && !contains("=?") }

    /// A subject, on lines short enough to send.
    func unstructuredHeaderValue(after offset: Int) -> String {
        let text: String = withoutControlCharacters
        guard text.isPlainHeaderText, !text.split(separator: " ").contains(where: { $0.count > 900 }) else {
            return text.encodedWords(after: offset)
        }
        var result: String = ""
        var length: Int = offset
        for (index, word) in text.split(separator: " ", omittingEmptySubsequences: false).enumerated() {
            if index > 0 {
                let folds: Bool = length + word.count + 1 > 76 && !word.isEmpty && result.last != " "
                result += folds ? "\(String.crlf) " : " "
                length = folds ? 1 : length + 1
            }
            result += word
            length += word.count
        }
        return result
    }

    /// The text as encoded words, each with whole characters and at most 75 long: https://www.rfc-editor.org/rfc/rfc2047#section-2
    func encodedWords(after offset: Int) -> String {
        var words: [Data] = [Data()]
        for character in self {
            let bytes: Data = Data(String(character).utf8)
            let limit: Int = words.count == 1 ? max(45 - offset, 12) : 45  // 45 bytes are 60 characters in base64
            if !words[words.count - 1].isEmpty, words[words.count - 1].count + bytes.count > limit {
                words.append(Data())
            }
            words[words.count - 1].append(bytes)
        }
        return words.map { "=?UTF-8?B?\($0.base64EncodedString())?=" }.joined(separator: "\(String.crlf) ")
    }

    /// A message id in the form headers use, or `nil` if it isn't one. It comes from an email somebody else wrote.
    var asMessageID: String? {
        let id: String = trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\r\n"))
        guard !id.isEmpty, id.count < 900, id.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F && $0 != UInt8(ascii: "<") && $0 != UInt8(ascii: ">") }) else { return nil }
        return "<\(id)>"
    }
}
