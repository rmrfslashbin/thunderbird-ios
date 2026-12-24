// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import EmailAddress
import Foundation
import IMAP
import MIME
import SMTP

/// Where an email is on the server, to change it later.
public struct EmailReference: Codable, Equatable, Hashable, Sendable {
    public let accountID: UUID
    let id: String
    let uid: UInt32?
    let mailboxName: String?
    let uidValidity: UInt32?

    public init(_ email: Email, in account: Account) {
        accountID = account.id
        id = email.serverID
        uid = email.uid?.rawValue
        mailboxName = email.mailboxName
        uidValidity = email.uidValidity.map { UInt32($0) }
    }
}

/// An email that is being written.
public struct OutgoingMessage: Codable, Equatable, Identifiable, Sendable {
    public struct File: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let name: String
        /// The media type, such as `image/jpeg`.
        public let type: String
        public let data: Data

        public init(name: String, type: String, data: Data) {
            id = UUID()
            self.name = name
            self.type = type
            self.data = data
        }
    }

    /// Where the sender's signature is in the text.
    private struct Signature: Codable, Equatable, Sendable {
        /// The signature with the lines around it, as it is in the text; empty if the sender has none.
        var block: String
        /// What it goes above; empty for the end of the text.
        let quote: String

        // Mail programs hide what follows the dashes, so they can't be above a quoted email
        func block(_ signature: String) -> String { signature.isEmpty ? "" : quote.isEmpty ? "\n\n-- \n\(signature)" : "\n\n\(signature)" }
    }

    public let id: UUID
    /// The account to send from.
    public private(set) var accountID: UUID
    /// Which of the account's addresses to send from; `nil` for its usual one.
    public private(set) var sender: EmailAddress?
    public var to: [EmailAddress] = []
    public var cc: [EmailAddress] = []
    public var bcc: [EmailAddress] = []
    public var subject: String = ""
    /// The text without its formatting. Set ``runs`` to change both.
    public private(set) var text: String = ""
    private var formatting: [TextRun]?
    private var signature: Signature?  // `nil` to leave the text as it is
    public var files: [File] = []
    /// The saved draft that this message continues. It's replaced when the message is saved, and removed when it's sent.
    public private(set) var draft: EmailReference?
    /// The email that this message answers.
    public private(set) var answered: EmailReference?
    var inReplyTo: [String] = []
    var references: [String] = []

    /// The text with its formatting.
    public var runs: [TextRun] {
        get { formatting ?? (text.isEmpty ? [] : [TextRun(text)]) }
        set {
            text = newValue.map(\.text).joined()
            formatting = newValue.contains(where: \.isFormatted) ? newValue.merged : nil
        }
    }

    /// The text of a message without formatting.
    public var plainText: String {
        get { text }
        set {
            guard newValue != text else { return }
            runs = [TextRun(newValue)]
        }
    }

    /// A new message.
    public init(from account: Account) {
        id = UUID()
        accountID = account.id
        sender = account.sender
        sign(above: "", in: account)
    }

    /// Sends the message from another address, with that one's signature.
    public mutating func setSender(_ address: EmailAddress, in account: Account) {
        accountID = account.id
        sender = address
        guard var signature: Signature else { return }
        let block: String = signature.block(account.signature(for: address.value))
        var runs: [TextRun] = runs
        if !signature.block.isEmpty {
            // Whoever changed it wants to keep it
            guard let index: Int = runs.firstIndex(where: { $0.text.contains(signature.block) }), let range = runs[index].text.range(of: signature.block) else { return }
            runs[index].text.replaceSubrange(range, with: block)
        } else if signature.quote.isEmpty {
            runs.append(TextRun(block))
        } else {
            guard let index: Int = runs.firstIndex(where: { $0.text.contains(signature.quote) }), let range = runs[index].text.range(of: signature.quote) else { return }
            runs[index].text.insert(contentsOf: block, at: range.lowerBound)
        }
        signature.block = block
        self.signature = signature
        self.runs = runs.filter { !$0.text.isEmpty }
    }

    private mutating func sign(above quote: String, in account: Account) {
        var signature: Signature = Signature(block: "", quote: quote)
        signature.block = signature.block(sender.map { account.signature(for: $0.value) } ?? "")
        text = signature.block + quote
        self.signature = signature
    }

    /// Continues a saved draft.
    ///
    /// - Parameter email: The draft, with its body.
    public init(draft email: Email, in account: Account) {
        self.init(from: account)
        sender = account.identity(in: email.from) ?? sender
        to = email.to.flatMap(\.addresses).compactMap(\.asTyped)
        cc = email.cc.flatMap(\.addresses).compactMap(\.asTyped)
        bcc = email.bcc.flatMap(\.addresses).compactMap(\.asTyped)
        subject = email.subject ?? ""
        text = email.body?.plainText ?? ""
        signature = nil  // It has the one that it was saved with
        files = email.body?.attachments.map { File($0) } ?? []
        inReplyTo = email.inReplyTo
        references = email.references.isEmpty ? email.inReplyTo : email.references
        let html: String? = email.body?.html(.none)
        let written: [TextRun]? = html.flatMap { [TextRun](html: $0, text: text) }
        if let written { runs = written }
        // A draft that another app formatted can lose something here, so it's kept next to the new one
        draft = html == nil || written != nil ? EmailReference(email, in: account) : nil
    }

    /// Answers an email.
    ///
    /// - Parameters:
    ///   - email: The email to answer, with its body.
    ///   - all: Whether to include everyone who received it.
    ///   - introduction: The line above the quoted text, such as "On Monday, Alice wrote:".
    public init(replyingTo email: Email, all: Bool, introduction: String, in account: Account) {
        self.init(from: account)
        let own: Set<String> = Set(account.identities.map { $0.value.lowercased() })
        let author: [EmailAddress] = (email.from.isEmpty ? email.sender : email.from).flatMap(\.addresses)
        // From the address that the email came to, or that one's own email came from
        sender = account.identity(in: email.from) ?? account.identity(in: email.to + email.cc + email.bcc) ?? sender
        var seen: Set<String> = own
        func others(_ addresses: [EmailAddress]) -> [EmailAddress] {
            addresses.filter { seen.insert($0.value.lowercased()).inserted }
        }
        if !author.isEmpty, author.allSatisfy({ own.contains($0.value.lowercased()) }) {
            to = others(email.to.flatMap(\.addresses))  // One's own email: continue the conversation with the same people
            if to.isEmpty { to = author }
        } else {
            let replyTo: [EmailAddress] = email.replyTo.flatMap(\.addresses)
            to = replyTo.isEmpty ? author : replyTo
            to.forEach { seen.insert($0.value.lowercased()) }
            if all { to += others(email.to.flatMap(\.addresses)) }
        }
        if all { cc = others(email.cc.flatMap(\.addresses)) }
        subject = (email.subject ?? "").prefixed("Re:")
        let quoted: String = (email.body?.plainText ?? "").trimmingCharacters(in: .newlines)
            .components(separatedBy: "\n").map { $0.isEmpty || $0.hasPrefix(">") ? ">\($0)" : "> \($0)" }.joined(separator: "\n")
        sign(above: "\n\n\(introduction)\n\(quoted)\n", in: account)
        // Message ids only; Gmail's own numbers are listed with them
        let id: [String] = Array(email.messageID.filter { UInt64($0) == nil }.prefix(1))
        inReplyTo = id
        references = (email.references.isEmpty ? email.inReplyTo : email.references) + id
        answered = EmailReference(email, in: account)
    }

    /// Passes an email on, with its files.
    ///
    /// - Parameters:
    ///   - email: The email to forward, with its body.
    ///   - introduction: The lines above its text, which say who wrote it and when.
    public init(forwarding email: Email, introduction: String, in account: Account) {
        self.init(from: account)
        sender = account.identity(in: email.to + email.cc + email.bcc) ?? sender
        subject = (email.subject ?? "").prefixed("Fwd:")
        sign(above: "\n\n\(introduction)\n\n\(email.body?.plainText ?? "")", in: account)
        files = email.body?.attachments.map { File($0) } ?? []
    }

    /// Whether nothing would be lost by discarding the message.
    public func isUnchanged(from original: Self) -> Bool {
        to == original.to && cc == original.cc && bcc == original.bcc && subject == original.subject && runs == original.runs && files == original.files
    }

    /// The email as it is sent.
    func email(from sender: EmailAddress) throws -> SMTP.Email {
        let text: MIME.Part = try formatting.map { try MIME.Part(text: text, html: $0.html) } ?? MIME.Part(text: text)
        let part: MIME.Part = files.isEmpty ? text : try MIME.Part(parts: [text] + files.map(\.part))
        return SMTP.Email(
            sender: sender, recipients: to, copied: cc, blindCopied: bcc, subject: subject, inReplyTo: inReplyTo, references: references,
            body: try MIME.Body(part: part))
    }
}

extension Account {
    /// The first of the account's own addresses among some.
    func identity(in addresses: [EmailAddressProtocol]) -> EmailAddress? {
        addresses.lazy.flatMap(\.addresses).compactMap { self.identity($0.value) }.first
    }
}

extension OutgoingMessage.File {
    init(_ attachment: EmailAttachment) {
        let type: String = "\(attachment.contentType)".components(separatedBy: ";")[0]
        self.init(name: attachment.filename ?? "", type: type, data: attachment.data)
    }

    var part: MIME.Part {
        // Without parameters, which only text and multipart types need
        let type: MIME.ContentType = MIME.ContentType(rawValue: type).flatMap { $0.isMultipart ? nil : $0 } ?? .application("octet-stream")
        return MIME.Part(
            data: data.base64EncodedData(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed]),
            contentDisposition: .attachment(MIME.ContentDisposition.File(filename: name)), contentTransferEncoding: .base64, contentType: type)
    }
}

private extension EmailAddress {
    /// The address, or what was typed of it: some servers list that as a name without an address, or with an empty one.
    var asTyped: Self? {
        guard value.isEmpty || value == "@" else { return self }
        return label.map { Self($0) }
    }
}

extension EmailBody {
    /// The text without formatting, to write in: the sender's own plain version, or one made from the HTML.
    public var plainText: String {
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text.replacingOccurrences(of: "\r\n", with: "\n")
        }
        return html(.none)?.htmlPlainText ?? ""
    }
}

extension String {
    /// The text that a reader of this HTML sees, one line per paragraph or row.
    var htmlPlainText: String {
        var text: String = self
        for (pattern, replacement) in [
            ("(?s)<!--.*?-->", ""), ("(?is)<(head|style|script|title)\\b.*?</\\1\\s*>", ""), ("\\s+", " "), ("(?i)<br\\b[^>]*>", "\n"),
            ("(?i)<li\\b[^>]*>", "\n• "), ("(?i)</?(p|h[1-6]|blockquote|ul|ol|table)\\b[^>]*>", "\n\n"), ("(?i)</?(div|tr|section|article|hr)\\b[^>]*>", "\n"),
            ("(?i)</t[dh]\\s*>", " "), ("<[^>]*>", "")
        ] {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return text.htmlEntitiesDecoded()
            .replacingOccurrences(of: "[\\u00AD\\u034F\\u200B-\\u200D\\u2060\\uFEFF]+(?=\\s|$)", with: "", options: .regularExpression)  // Padding that newsletters hide
            .replacingOccurrences(of: "[ \\t\\u00A0]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: " ?\\n ?", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // "Re: Re: Re:" helps nobody
    func prefixed(_ prefix: String) -> String {
        lowercased().hasPrefix(prefix.lowercased()) ? self : "\(prefix) \(self)".trimmingCharacters(in: .whitespaces)
    }
}
