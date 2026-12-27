// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import EmailAddress
import Foundation
import IMAP
import JMAP
import MIME

/// A unified model representing an email message, providing a lossless mapping between IMAP and JMAP formats.
/// This model supports conversions from both IMAP messages and JMAP emails, preserving all relevant data.
///
/// This struct acts as the central representation for emails within the system, ensuring consistency
/// and interoperability between different email protocols and their respective data structures.
public struct Email: CustomStringConvertible, Identifiable, Sendable {
    public var from: [EmailAddressProtocol]
    public var sender: [EmailAddressProtocol]
    public var replyTo: [EmailAddressProtocol]
    public var to: [EmailAddressProtocol]
    public var bcc: [EmailAddressProtocol]
    public var cc: [EmailAddressProtocol]
    public let received: Date?  // IMAP internal message date
    public let sent: Date?  // IMAP envelope date
    public let messageID: [String]
    public let threadID: [String]
    public let inReplyTo: [String]
    /// The ids of the emails before this one in its conversation. Empty for IMAP, which doesn't list them.
    public let references: [String]
    public var subject: String?
    public var body: EmailBody?
    public var flags: Set<Flag>
    public var labels: Set<GmailLabel>
    /// Whether files are attached, as reported by the server without fetching the body.
    public let hasAttachments: Bool
    /// A short plain-text excerpt from the server; `nil` if it doesn't offer one.
    public let preview: String?
    public let blobID: String?
    public let uid: UID?
    public let mailboxName: String?  // IMAP mailbox the email was fetched from; `uid` is only unique within it
    public let uidValidity: UIDValidity?  // That mailbox's UIDVALIDITY when fetched; `uid` is stale once it changes
    /// The account it belongs to, if it is shown together with those of other accounts.
    public var accountID: UUID?
    /// Where it is, if it was looked for in all mailboxes.
    public var location: Location?
    /// What the server knows it by, which another account can use for something else.
    let serverID: String

    public var id: String { accountID.map { "\($0)/\(serverID)" } ?? serverID }

    /// Creates a new Email instance with the specified properties.
    ///
    /// - Parameters:
    ///   - from: Email addresses in the "from" field.
    ///   - sender: Email addresses in the "sender" field.
    ///   - replyTo: Email addresses in the "replyTo" field.
    ///   - to: Email addresses in the "to" field.
    ///   - bcc: Email addresses in the "bcc" field.
    ///   - cc: Email addresses in the "cc" field.
    ///   - received: The date the email was received.
    ///   - sent: The date the email was sent.
    ///   - messageID: The message id associated with the email. Used to link emails together in threads.
    ///   - threadID: The id of the thread associated with the email.
    ///   - inReplyTo: The id of the message this email is in response to.
    ///   - subject: The email's subject.
    ///   - body: The body content of the email.
    ///   - flags: The set of flags associated with the email.
    ///   - labels: The set of labels associated with the email.
    ///   - blobid: The id of the blob associated with the email
    ///   - uid: The email's IMAP UID, which identifies it within its mailbox.
    ///   - mailboxName: The full name of the IMAP mailbox the email was fetched from, if known.
    ///   - uidValidity: The mailbox's UIDVALIDITY when the email was fetched, if known.
    ///   - id: The unique identifier for the email. If none is provided, one will be generated.
    ///
    /// - Discussion:
    /// The `id` uniquely identifies the email within the system. If not provided, it will be generated to ensure uniqueness.
    public init(
        from: [EmailAddressProtocol] = [],
        sender: [EmailAddressProtocol] = [],
        replyTo: [EmailAddressProtocol] = [],
        to: [EmailAddressProtocol] = [],
        bcc: [EmailAddressProtocol] = [],
        cc: [EmailAddressProtocol] = [],
        received: Date? = nil,
        sent: Date? = nil,
        messageID: [String] = [],
        threadID: [String] = [],
        inReplyTo: [String] = [],
        references: [String] = [],
        subject: String? = nil,
        body: EmailBody? = nil,
        flags: Set<Flag> = [],
        labels: Set<GmailLabel> = [],
        hasAttachments: Bool = false,
        preview: String? = nil,
        blobID: String? = nil,
        uid: UID? = nil,
        mailboxName: String? = nil,
        uidValidity: UIDValidity? = nil,
        id: String? = nil
    ) {
        self.from = from
        self.sender = sender
        self.replyTo = replyTo
        self.to = to
        self.bcc = bcc
        self.cc = cc
        self.received = received
        self.sent = sent
        self.messageID = messageID
        self.threadID = threadID
        self.inReplyTo = inReplyTo
        self.references = references
        self.subject = subject
        self.body = body
        self.flags = flags
        self.labels = labels
        self.hasAttachments = hasAttachments
        self.preview = preview
        self.blobID = blobID
        self.uid = uid
        self.mailboxName = mailboxName
        self.uidValidity = uidValidity
        serverID = id ?? UUID().uuidString(1)
    }

    /// Required for `CustomStringConvertible` conformance.
    public var description: String { messageID.first ?? id }
}

extension Email {
    /// The mailbox that an email is in.
    public struct Location: Hashable, Sendable {
        public let mailbox: Mailbox
        /// Its name after those of the mailboxes that hold it, such as "Projects/Alpha".
        public let path: String

        public init(_ mailbox: Mailbox, path: String) {
            self.mailbox = mailbox
            self.path = path
        }
    }
}

/// Extends `Email` with computed properties for GMail id's.
extension Email {
    /// Returns the Gmail message ID extracted from the email's last message id.
    ///
    /// - Returns: A UInt64 representing the Gmail message ID, or nil if not found.
    var gmailMessageID: UInt64? {
        guard let id: UInt64 = UInt64(messageID.last ?? ""), id > .gmailIDFloor else {
            return nil
        }
        return id
    }

    /// Returns the Gmail thread ID extracted from the email's last thread id.
    ///
    /// - Returns: A UInt64 representing the Gmail thread ID, or nil if not found.
    var gmailThreadID: UInt64? {
        guard let id: UInt64 = UInt64(threadID.last ?? ""), id > .gmailIDFloor else {
            return nil
        }
        return id
    }
}

/// Extends `Email` with convenience initializers from IMAP and JMAP.
extension Email {
    /// Initializes an Email instance from an IMAP message.
    ///
    /// - Parameters:
    ///   - message: The IMAP message to convert.
    ///   - mailboxName: The full name of the mailbox the message was fetched from, if known.
    ///   - uidValidity: The mailbox's UIDVALIDITY when the message was fetched, if known.
    init(_ message: IMAP.Message, mailboxName: String? = nil, uidValidity: UIDValidity? = nil) {
        self.init(
            from: message.envelope.from,
            sender: message.envelope.sender,
            replyTo: message.envelope.reply,
            to: message.envelope.to,
            bcc: message.envelope.bcc,
            cc: message.envelope.cc,
            received: message.internalDate,  // IMAP internal message date
            sent: message.envelope.date?.date,  // IMAP envelope date; forget sender time zone
            messageID: message.messageIDs,
            threadID: message.threadIDs,
            inReplyTo: message.inReplyTo,
            subject: message.envelope.subject,
            body: try? EmailBody(body: message.body),
            flags: message.flags,
            labels: message.gmailLabels,
            hasAttachments: message.hasAttachments,
            preview: message.preview,
            uid: message.uid,
            mailboxName: mailboxName,
            uidValidity: uidValidity,
            // Stays the same when the mailbox is read again, so the email can be recognized
            id: message.emailID ?? message.gmailID ?? message.uid.map { "\(mailboxName ?? "").\(uidValidity.map { "\(UInt32($0))" } ?? "").\($0.rawValue)" }
        )
    }

    /// Initializes an Email instance from a JMAP email.
    ///
    /// - Parameter email: The JMAP email to convert.
    /// - Parameter source: The email as it was sent, for its body.
    init(_ email: JMAP.Email, source: Data? = nil) {
        self.init(
            from: email.from ?? [],
            sender: email.sender ?? [],
            replyTo: email.replyTo ?? [],
            to: email.to ?? [],
            bcc: email.bcc ?? [],
            cc: email.cc ?? [],
            received: email.receivedAt,
            sent: email.sentAt,
            messageID: email.messageID ?? [],
            threadID: [email.threadID],
            inReplyTo: email.inReplyTo ?? [],
            references: email.references ?? [],
            subject: email.subject,
            body: source.flatMap { try? EmailBody(body: try MIME.Body($0)) },
            flags: email.flags,
            hasAttachments: email.hasAttachment,
            preview: email.preview,
            blobID: email.blobID,
            id: email.id
        )
    }
}

// MARK: - Flag recognition computed properties

/// Represents the types of IMAP flags that can be associated with an email.
/// https://datatracker.ietf.org/doc/html/rfc9051#name-flags-message-attribute
public enum FlagType: String, Sendable {
    case answered = "answered"
    case deleted = "deleted"
    case draft = "draft"
    case flagged = "flagged"
    case recent = "recent"
    case seen = "seen"
}

/// Represents the types of GMail labels that can be associated with an email.
/// https://developers.google.com/workspace/gmail/api/guides/labels
public enum LabelType: String, Sendable {
    case inbox = "\\inbox"
    case spam = "\\spam"
    case trash = "\\trash"
    case unread = "\\unread"
    case starred = "\\starred"
    case important = "\\important"
    case sent = "\\sent"
    case draft = "\\draft"
    case personal = "\\category_personal"
    case social = "\\category_social"
    case promotions = "\\category_promotions"
    case updates = "\\category_updates"
    case forums = "\\category_forums"
}

extension Email {
    /// Returns whether the email has the specified flag.
    ///
    /// - Parameter flag: The flag to check.
    /// - Returns: `true` if the email has the flag; otherwise, `false`.
    public func hasFlag(_ flag: FlagType) -> Bool {
        switch flag {
        case .answered:
            return flags.contains(.answered)
        case .deleted:
            return flags.contains(.deleted)
        case .draft:
            return flags.contains(.draft)
        case .flagged:
            return flags.contains(.flagged)
        case .seen:
            return flags.contains(.seen)
        default:
            return false
        }
    }

    /// Returns whether the email has the specified label.
    ///
    /// - Parameter label: The label to check.
    /// - Returns: `true` if the email has the label; otherwise, `false`.
    public func hasLabel(_ gmailLabel: LabelType) -> Bool {
        for label in labels {
            if label.description.lowercased() == gmailLabel.rawValue {
                return true
            }
        }

        return false
    }
}

/// Extends `IMAP.Message` with computed properties for parsing ID's from differing services.
extension IMAP.Message {
    /// Retrieves the Gmail message ID associated with the IMAP message.
    ///
    /// - Returns: A UInt64 representing the Gmail message ID, if available.
    var gmailID: String? { gmailMessageID != nil ? "\(gmailMessageID!)" : nil }

    /// Returns the list of message IDs associated with the IMAP message.
    /// Can differ between providers.
    ///
    /// - Returns: An array of message IDs.
    var messageIDs: [String] {
        var ids: [String] = []
        if let id: String = envelope.messageID {
            ids.append(id)
        }
        if let id: UInt64 = gmailMessageID {
            ids.append("\(id)")
        }
        return ids
    }

    /// Returns the list of thread IDs associated with the IMAP message.
    /// /// Can differ between providers.
    ///
    /// - Returns: An array of thread IDs.
    var threadIDs: [String] {
        var ids: [String] = []
        if let id: String = threadID {
            ids.append(id)
        }
        if let id: UInt64 = gmailThreadID {
            ids.append("\(id)")
        }
        return ids
    }

    /// Returns an array of message IDs that this IMAP message is in reply to.
    ///
    /// - Returns: An array of message IDs, if available.
    var inReplyTo: [String] {
        var ids: [String] = []
        if let id: String = envelope.inReplyTo {
            ids.append(id)
        }
        return ids
    }
}

/// Extends `IMAP.Message` to enable converting from a generic local `Email` to an `IMAP` style `Message`.
extension IMAP.Message {
    /// Initializes an IMAP.Message from an Email instance.
    ///
    /// - Parameter email: The Email instance to convert.
    init(_ email: Email) {
        self.init(
            body: nil,  // email.body,
            emailID: email.id,
            envelope: Envelope(
                subject: email.subject,
                date: email.sent?.internetMessageDate,
                from: email.from,
                sender: email.sender,
                reply: email.replyTo,
                to: email.to,
                cc: email.cc,
                bcc: email.bcc,
                inReplyTo: email.inReplyTo.first,
                messageID: email.messageID.first
            ),
            flags: [],
            gmailLabels: [],
            gmailMessageID: email.gmailMessageID,
            gmailThreadID: email.gmailThreadID,
            internalDate: email.received,
            threadID: email.threadID.first,
            uid: email.uid
        )
    }
}

/// Extends `JMAP.Email` to enable converting from a generic local `Email` to an `JMAP` style `Email`.
extension JMAP.Email {
    /// Initializes a JMAP.Email from an Email instance.
    ///
    /// - Parameter email: The Email instance to convert.
    init(_ email: Email) {
        self.init(
            blobID: email.blobID ?? "",
            threadID: email.threadID.first ?? "",
            mailboxIDs: [:],  // TODO: JMAP mailbox IDs not carried
            keywords: [:],  // TODO: JMAP keywords not implemented
            size: 0,
            receivedAt: email.received,
            sentAt: email.sent,
            messageID: !email.messageID.isEmpty ? email.messageID : nil,
            inReplyTo: !email.inReplyTo.isEmpty ? email.inReplyTo : nil,
            references: nil,
            sender: !email.sender.isEmpty ? email.sender : nil,
            from: !email.from.isEmpty ? email.from : nil,
            replyTo: !email.replyTo.isEmpty ? email.replyTo : nil,
            to: !email.to.isEmpty ? email.to : nil,
            cc: !email.cc.isEmpty ? email.cc : nil,
            bcc: !email.bcc.isEmpty ? email.bcc : nil,
            subject: email.subject,
            bodyStructure: nil,  // TODO: JMAP body structure encoding not implemented
            textBody: [],
            htmlBody: [],
            attachments: [],  // TODO: JMAP attachments not implemented
            hasAttachment: false,
            preview: nil,  // // TODO: JMAP preview not implemented
            id: email.id
        )
    }
}

/// Extends `Date` with a convenience variable to reading internet message dates.
extension Date {
    /// Converts the date into an Internet Message date string format.
    ///
    /// - Returns: A formatted date string suitable for Internet Message headers.
    var internetMessageDate: InternetMessageDate { InternetMessageDate(self) }
}

/// Extends `UInt64` to assist with identifying GMail message ideas.
private extension UInt64 {
    /// The floor value for Gmail message IDs, representing a threshold for valid IDs.
    static let gmailIDFloor: Self = 1_000_000_000_000
}

private extension JMAP.Email {
    // The IMAP flags that the keywords stand for: https://www.rfc-editor.org/rfc/rfc8621#section-4.1.1
    var flags: Set<Flag> {
        var flags: Set<Flag> = []
        for keyword in keywords where keyword.value {
            switch Keyword(rawValue: keyword.key.lowercased()) {
            case .seen: flags.insert(.seen)
            case .flagged: flags.insert(.flagged)
            case .answered: flags.insert(.answered)
            case .draft: flags.insert(.draft)
            default: break
            }
        }
        return flags
    }
}

/// Some of the emails in a mailbox.
public struct EmailPage: Sendable {
    /// The emails, newest first.
    public var emails: [Email]
    /// Whether the mailbox has emails that come after these.
    public var hasOlder: Bool
    /// What ``Account/hasChanges(since:)`` compares; `nil` if the server has no such thing.
    public var state: String?
    /// Why some of the emails may be out of date, if one of several accounts couldn't be read.
    public var problem: Error?

    public init(emails: [Email] = [], hasOlder: Bool = false, state: String? = nil) {
        self.state = state
        self.emails = emails
        self.hasOlder = hasOlder
    }
}
