// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import CryptoKit
import EmailAddress
import Foundation
import IMAP
import MIME

/// Keeps mail on the device, to show it at once and without a connection.
///
/// It holds copies of what the server has, so losing it does no harm. The files are encrypted until the device is
/// first unlocked after it starts, and aren't part of backups.
public actor MailCache {
    public static let shared: MailCache = MailCache(
        (isTestEnvironment ? URL.temporaryDirectory : .applicationSupportDirectory).appending(path: "Mail", directoryHint: .isDirectory))

    /// - Parameters:
    ///   - url: The folder to keep the files in.
    ///   - limit: How many bytes of email text and attachments to keep for each account. The ones that were saved first are
    ///     removed first.
    public init(_ url: URL, limit: Int = 300_000_000) {
        self.url = url
        self.limit = limit
    }

    private let url: URL
    private let limit: Int
    private var removed: Set<UUID> = []  // A save that comes late must not bring back a removed account's mail

    /// The emails that were last listed in a mailbox, without their bodies.
    public func page(of mailbox: Mailbox, in accountID: UUID) -> EmailPage? {
        let page: StoredPage? = read(file(of: mailbox, in: accountID))
        return page.map { EmailPage(emails: $0.emails.map(\.email), hasOlder: $0.hasOlder, state: $0.state) }
    }

    public func save(_ page: EmailPage, of mailbox: Mailbox, in accountID: UUID) {
        let emails: ArraySlice<Email> = page.emails.prefix(Account.refreshLimit)
        write(
            StoredPage(emails: emails.map { StoredEmail($0) }, hasOlder: page.hasOlder || emails.count < page.emails.count, state: page.state),
            to: file(of: mailbox, in: accountID), accountID)
    }

    /// The account's mailboxes as they were last listed.
    public func mailboxes(in accountID: UUID) -> [Mailbox] {
        let mailboxes: [StoredMailbox]? = read(folder(accountID).appending(path: "mailboxes.json"))
        return mailboxes?.map(\.mailbox) ?? []
    }

    public func save(_ mailboxes: [Mailbox], in accountID: UUID) {
        write(mailboxes.map { StoredMailbox($0) }, to: folder(accountID).appending(path: "mailboxes.json"), accountID)
    }

    /// An email's text and attachments. They never change, so there is no need to ask the server again.
    public func body(of email: Email, in accountID: UUID) -> EmailBody? {
        let body: StoredBody? = read(file(of: email, in: accountID))
        return body?.body
    }

    public func hasBody(of email: Email, in accountID: UUID) -> Bool {
        FileManager.default.fileExists(atPath: file(of: email, in: accountID).path(percentEncoded: false))
    }

    public func save(_ body: EmailBody, of email: Email, in accountID: UUID) {
        write(StoredBody(body), to: file(of: email, in: accountID), accountID)
        prune(bodies(accountID))
    }

    /// The people who an account writes to, and who write to it, with the most important ones first.
    ///
    /// They come from the emails that were last listed, and from ``addRecipients(_:in:)``.
    public func correspondents(of account: Account) -> [EmailAddress] {
        let own: Set<String> = Set(account.identities.map { $0.value.lowercased() })
        var tally: Tally = Tally()
        let recipients: [StoredAddress] = read(recipients(account.id)) ?? []
        tally.add(recipients, 20)
        let files: [URL] = (try? FileManager.default.contentsOfDirectory(at: folder(account.id), includingPropertiesForKeys: nil)) ?? []
        for file in files where file.lastPathComponent.hasPrefix("list-") {
            guard let page: StoredPage = read(file) else { continue }
            for email in page.emails {
                if email.from.contains(where: { own.contains($0.value.lowercased()) }) {
                    tally.add(email.to + email.cc + email.bcc, 10)
                } else {
                    tally.add(email.from.filter { !$0.value.isAutomated }, 1)
                }
            }
        }
        return tally.ranked
    }

    /// Remembers who a message was sent to.
    public func addRecipients(_ addresses: [EmailAddress], in accountID: UUID) {
        let new: Set<String> = Set(addresses.map { $0.value.lowercased() })
        let known: [StoredAddress] = read(recipients(accountID)) ?? []
        let all: [StoredAddress] = addresses.map { StoredAddress($0) } + known.filter { !new.contains($0.value.lowercased()) }
        write(Array(all.prefix(500)), to: recipients(accountID), accountID)
    }

    private func recipients(_ accountID: UUID) -> URL { folder(accountID).appending(path: "recipients.json") }

    /// Removes everything that was kept for an account.
    public func remove(_ accountID: UUID) {
        removed.insert(accountID)
        try? FileManager.default.removeItem(at: folder(accountID))
        try? FileManager.default.removeItem(at: folder(.allInboxes))  // Some of it was in there too
    }

    private func folder(_ accountID: UUID) -> URL { url.appending(path: accountID.uuidString, directoryHint: .isDirectory) }

    private func bodies(_ accountID: UUID) -> URL { folder(accountID).appending(path: "messages", directoryHint: .isDirectory) }

    private func file(of mailbox: Mailbox, in accountID: UUID) -> URL {
        // The inbox is asked for before its other properties are known
        let key: String = mailbox.role == .inbox ? "inbox" : "\(mailbox.parentID ?? "")/\(mailbox.name)"
        return folder(accountID).appending(path: "list-\(key.hashed).json")
    }

    private func file(of email: Email, in accountID: UUID) -> URL { bodies(accountID).appending(path: "\(email.serverID.hashed).json") }

    private func read<T: Decodable>(_ file: URL) -> T? {
        guard let data: Data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func write(_ value: some Encodable, to file: URL, _ accountID: UUID) {
        guard !removed.contains(accountID), let data: Data = try? JSONEncoder().encode(value) else { return }
        if !FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path(percentEncoded: false)) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            var root: URL = url
            var values: URLResourceValues = URLResourceValues()
            values.isExcludedFromBackup = true
            try? root.setResourceValues(values)
        }
        #if os(iOS)
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: file, options: .atomic)
        #endif
    }

    private func prune(_ folder: URL) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files: [(url: URL, size: Int, date: Date)] = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? [])
            .compactMap { url in
                guard let values: URLResourceValues = try? url.resourceValues(forKeys: keys) else { return nil }
                return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
            }
        var size: Int = files.reduce(0) { $0 + $1.size }
        for file in files.sorted(by: { $0.date < $1.date }) where size > limit {
            try? FileManager.default.removeItem(at: file.url)
            size -= file.size
        }
    }
}

/// Counts how often people occur.
private struct Tally {
    private var found: [String: (address: EmailAddress, score: Int)] = [:]

    var ranked: [EmailAddress] {
        found.values.sorted { ($1.score, $0.address.value) < ($0.score, $1.address.value) }.map(\.address)
    }

    mutating func add(_ addresses: [StoredAddress], _ score: Int) {
        for address in addresses where address.value.contains("@") {
            let key: String = address.value.lowercased()
            let known: (address: EmailAddress, score: Int)? = found[key]
            // Prefer the one with a name
            found[key] = (known?.address.label?.isEmpty == false ? known?.address ?? address.address : address.address, (known?.score ?? 0) + score)
        }
    }
}

private extension String {
    var isAutomated: Bool {
        let name: String = lowercased().components(separatedBy: "@")[0].filter(\.isLetter)
        return ["noreply", "donotreply", "mailerdaemon", "bounce"].contains { name.contains($0) }
    }

    // Ids and names can hold characters that file names can't
    var hashed: String { SHA256.hash(data: Data(utf8)).map { String(format: "%02x", $0) }.joined() }
}

// What the files hold. The models themselves have parts from other packages that can't be coded.

private struct StoredPage: Codable {
    let emails: [StoredEmail]
    let hasOlder: Bool
    let state: String?
}

private struct StoredAddress: Codable {
    let value: String
    let label: String?

    init(_ address: EmailAddress) {
        value = address.value
        label = address.label
    }

    var address: EmailAddress { EmailAddress(value, label: label) }
}

private struct StoredEmail: Codable {
    let from, sender, replyTo, to, bcc, cc: [StoredAddress]
    let received, sent: Date?
    let messageID, threadID, inReplyTo, references: [String]
    let subject: String?
    let flags: [String]
    let hasAttachments: Bool
    let preview, blobID: String?
    let uid: UInt32?
    let mailboxName: String?
    let uidValidity: UInt32?
    let id: String
    let accountID: UUID?

    init(_ email: Email) {
        func stored(_ addresses: [EmailAddressProtocol]) -> [StoredAddress] { addresses.flatMap(\.addresses).map { StoredAddress($0) } }
        from = stored(email.from)
        sender = stored(email.sender)
        replyTo = stored(email.replyTo)
        to = stored(email.to)
        bcc = stored(email.bcc)
        cc = stored(email.cc)
        received = email.received
        sent = email.sent
        messageID = email.messageID
        threadID = email.threadID
        inReplyTo = email.inReplyTo
        references = email.references
        subject = email.subject
        flags = email.flags.map { String($0) }
        hasAttachments = email.hasAttachments
        preview = email.preview
        blobID = email.blobID
        uid = email.uid?.rawValue
        mailboxName = email.mailboxName
        uidValidity = email.uidValidity.map { UInt32($0) }
        id = email.serverID
        accountID = email.accountID
    }

    var email: Email {
        var email: Email = Email(
            from: from.map(\.address),
            sender: sender.map(\.address),
            replyTo: replyTo.map(\.address),
            to: to.map(\.address),
            bcc: bcc.map(\.address),
            cc: cc.map(\.address),
            received: received,
            sent: sent,
            messageID: messageID,
            threadID: threadID,
            inReplyTo: inReplyTo,
            references: references,
            subject: subject,
            flags: Set(flags.compactMap { Flag($0) }),
            hasAttachments: hasAttachments,
            preview: preview,
            blobID: blobID,
            uid: uid.map { UID(rawValue: $0) },
            mailboxName: mailboxName,
            uidValidity: uidValidity.flatMap { UIDValidity(exactly: $0) },
            id: id
        )
        email.accountID = accountID
        return email
    }
}

private struct StoredBody: Codable {
    struct Attachment: Codable {
        let data: Data
        let contentType: String
        let contentDisposition: String
        let contentID: String?
    }

    let html, text, preview: String?
    let attachments: [Attachment]
    let unsubscribe: Unsubscribe?
    /// What was read from the email when it was kept; `nil` before ``unsubscribe`` was.
    let version: Int?

    init(_ body: EmailBody) {
        html = body.html(.none)
        text = body.text
        preview = body.preview
        unsubscribe = body.unsubscribe
        version = 1
        attachments = body.attachments.map {
            Attachment(data: $0.data, contentType: $0.contentType.rawValue, contentDisposition: $0.contentDisposition.rawValue, contentID: $0.contentID?.description)
        }
    }

    // `nil` if any part can't be restored, so that the email is fetched again
    var body: EmailBody? {
        var restored: [EmailAttachment] = []
        for attachment in attachments {
            guard let contentType: ContentType = ContentType(rawValue: attachment.contentType),
                let contentDisposition: ContentDisposition = ContentDisposition(rawValue: attachment.contentDisposition)
            else { return nil }
            restored.append(
                EmailAttachment(
                    data: attachment.data, contentType: contentType, contentDisposition: contentDisposition,
                    contentID: attachment.contentID.map { ContentID($0) }))
        }
        var body: EmailBody = EmailBody(html: html, text: text, attachments: restored, preview: preview, unsubscribe: unsubscribe)
        body.isIncomplete = version == nil
        return body
    }
}

private struct StoredMailbox: Codable {
    let name: String
    let pathSeparator, parentID: String?
    let role: Mailbox.Role?
    let rights: Mailbox.Rights
    let isSubscribed: Bool
    let unreadEmails, totalEmails: Int?
    let id: String

    init(_ mailbox: Mailbox) {
        name = mailbox.name
        pathSeparator = mailbox.pathSeparator.map { String($0) }
        parentID = mailbox.parentID
        role = mailbox.role
        rights = mailbox.rights
        isSubscribed = mailbox.isSubscribed
        unreadEmails = mailbox.unreadEmails
        totalEmails = mailbox.totalEmails
        id = mailbox.id
    }

    var mailbox: Mailbox {
        Mailbox(
            name, pathSeparator: pathSeparator?.first, parentID: parentID, role: role, rights: rights, isSubscribed: isSubscribed,
            unreadEmails: unreadEmails, totalEmails: totalEmails, id: id)
    }
}
