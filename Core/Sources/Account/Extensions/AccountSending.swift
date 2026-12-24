// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import EmailAddress
import Foundation
import IMAP
import JMAP
import SMTP

/// Extends ``Account`` to send and save messages.
extension Account {
    /// Sends a message, keeps a copy in the Sent mailbox, and removes the draft it was made from.
    ///
    /// - Returns: What went wrong with the copy, if it couldn't be kept. The message was sent all the same.
    /// - Throws: Why the message wasn't sent. Only `SMTPError.deliveryUnknown` leaves open whether it was.
    public func send(_ message: OutgoingMessage) async throws -> Error? {
        guard let sender: EmailAddress = sender(of: message) else {
            throw AccountError.emailAddressNotFound
        }
        let email: SMTP.Email = try message.email(from: sender)
        let source: Data = try email.message(includesBlindCopied: true)
        let recipients: [String] = try email.envelopeRecipients
        guard !recipients.isEmpty else {
            throw SMTPError.emailRecipientNotFound
        }
        var problem: Error?
        switch emailProtocol {
        case .imap:
            guard let server: Server = server(.smtp) else {
                throw SMTPError.serverProtocolMismatch
            }
            let authorization: Authorization = try await AuthorizationProvider.shared.authorization(for: self)
            try await SMTPClient(try SMTP.Server(server, authorization: authorization)).send(email)
            if !server.keepsCopies {
                do {
                    try await append(source, to: .sent, flags: [.seen])
                } catch {
                    problem = error
                }
            }
        case .jmap:
            do {
                let isCopied: Bool = try await withJMAP { client in
                    try await client.send(source, from: EmailAddress(try sender.envelopeAddress, label: sender.label), to: recipients)
                }
                if !isCopied { problem = JMAPError.set(.notFound) }
            } catch JMAPError.deliveryUnknown {
                throw SMTPError.deliveryUnknown
            } catch JMAPError.set(.invalidRecipients) {
                throw SMTPError.recipientsRefused(recipients, "")
            }
        }
        // Neither is worth an error: the message is on its way
        if let draft: EmailReference = message.draft, draft.accountID == id {
            try? await delete(draft)
        }
        if let answered: EmailReference = message.answered, answered.accountID == id {
            try? await set(.answered, true, for: [answered])
        }
        return problem
    }

    /// Finds what would keep a message from being sent, without asking the server.
    public func check(_ message: OutgoingMessage) throws {
        guard let sender: EmailAddress = sender(of: message) else {
            throw AccountError.emailAddressNotFound
        }
        let email: SMTP.Email = try message.email(from: sender)
        guard !(try email.envelopeRecipients).isEmpty else {
            throw SMTPError.emailRecipientNotFound
        }
    }

    /// Saves a message in the Drafts mailbox, in place of the draft it was made from.
    public func save(_ message: OutgoingMessage) async throws {
        guard let sender: EmailAddress = sender(of: message) else {
            throw AccountError.emailAddressNotFound
        }
        let source: Data = try message.email(from: sender).message(includesBlindCopied: true, isDraft: true)
        switch emailProtocol {
        case .imap: try await append(source, to: .drafts, flags: [.draft, .seen])
        case .jmap: try await withJMAP { try await $0.saveDraft(source) }
        }
        if let draft: EmailReference = message.draft, draft.accountID == id {
            try? await delete(draft)  // Only now that the new one is safe. Having both is better than having neither.
        }
    }

    // As the account has it now: the address may have been removed or renamed since the message was started
    private func sender(of message: OutgoingMessage) -> EmailAddress? { message.sender.flatMap { identity($0.value) } ?? sender }

    /// The addresses that the mail server knows this person by, besides those the account has. Only JMAP can tell.
    public func offeredIdentities() async throws -> [EmailAddress] {
        guard emailProtocol == .jmap else { return [] }
        return try await withJMAP { try await $0.identities() }.filter { $0.value.isEmailAddress && !$0.value.hasPrefix("*") && identity($0.value) == nil }
    }

    /// Deletes an email for good.
    public func delete(_ email: EmailReference) async throws {
        switch emailProtocol {
        case .imap:
            try await withSelected([email]) { client, uids in
                try await client.delete(uids)
            }
        case .jmap:
            try await withJMAP { try await $0.destroy(emails: [email.id]) }
        }
    }

    /// Moves emails to the mailbox for a purpose, such as the archive. It's created if there is none.
    public func move(_ emails: [EmailReference], from source: Mailbox, to role: Mailbox.Role) async throws {
        try await move(emails, from: source, to: try await mailbox(role))
    }

    /// Moves emails to the archive, each into the folder for its date if the account archives by year or month. See
    /// ``ArchiveFolders``. The folders are created as needed.
    public func archive(_ emails: [Email], from source: Mailbox) async throws {
        let archive: Mailbox = try await mailbox(.archive)
        var mailboxes: [Mailbox] = try await mailboxes()
        var folders: ArchiveFolders = archiveFolders ?? ArchiveFolders(matching: archive, in: mailboxes)
        if server(.smtp)?.keepsCopies == true { folders = .single }  // Gmail's archive is all of its mail, not a folder
        for (path, emails) in Dictionary(grouping: emails, by: { folders.path(for: $0.sent ?? $0.received ?? .now) }) {
            var target: Mailbox = archive
            for name in path {
                if let folder: Mailbox = mailboxes.children(of: target).first(where: { $0.lastName == name }) {
                    target = folder
                    continue
                }
                var problem: Error?
                do {
                    try await createMailbox(name, inside: target, separator: mailboxes.lazy.compactMap(\.pathSeparator).first ?? "/")
                } catch {
                    problem = error  // Fine if another app was quicker
                }
                mailboxes = try await self.mailboxes()
                guard let folder: Mailbox = mailboxes.children(of: target).first(where: { $0.lastName == name }) else {
                    throw problem ?? AccountError.jmap(.set(.notFound))
                }
                target = folder
            }
            try await move(emails.map { EmailReference($0, in: self) }, from: source, to: target)
        }
    }

    /// Moves emails to the junk mailbox, or from there back to the inbox, and marks them so the server's filter can learn.
    public func setJunk(_ isJunk: Bool, for emails: [EmailReference], from source: Mailbox) async throws {
        // Not every server keeps such marks, and moving alone teaches many of them
        try? await set(.keyword(.junk), isJunk, for: emails)
        try? await set(.keyword(.notJunk), !isJunk, for: emails)
        try await move(emails, from: source, to: isJunk ? .junk : .inbox)
    }

    /// Marks every email in a mailbox as read, also those that the app hasn't listed.
    public func markAllRead(in mailbox: Mailbox) async throws {
        switch emailProtocol {
        case .imap:
            try await withIMAP(isRepeatable: true) { client in
                try await client.select(mailbox: IMAP.Mailbox.Name(mailbox.name))
                guard let uids: UIDSet = UIDSet(try await client.search(isUnseen: true)) else { return }
                try await client.store(.seen, true, for: uids)
            }
        case .jmap:
            try await withJMAP { try await $0.setAll(.seen, in: try await Self.resolved(mailbox, $0)) }
        }
    }

    private func createMailbox(_ name: String, inside parent: Mailbox, separator: Character) async throws {
        switch emailProtocol {
        case .imap:
            let mailbox: Mailbox = Mailbox("\(parent.name)\(parent.pathSeparator ?? separator)\(name)")
            try await createMailbox(mailbox.name)
            try? await setSubscribed(mailbox, true)  // Other apps may only show the mailboxes that are
        case .jmap:
            try await createMailbox(name, in: parent.id)
        }
    }

    /// Moves emails from one mailbox to another.
    public func move(_ emails: [EmailReference], from source: Mailbox, to target: Mailbox) async throws {
        guard !source.isSame(as: target) else { return }
        switch emailProtocol {
        case .imap:
            try await withSelected(emails) { client, uids in
                try await client.move(uids, to: IMAP.Mailbox.Name(target.name))
            }
        case .jmap:
            try await withJMAP { client in
                // The inbox's id may not be known yet; see `emails(in:)`
                let inbox: JMAP.Mailbox? = source.role == .inbox || target.role == .inbox ? try await client.mailboxes().first { $0.role == .inbox } : nil
                func resolved(_ mailbox: Mailbox) -> JMAP.Mailbox {
                    mailbox.role == .inbox ? inbox ?? JMAP.Mailbox(name: mailbox.name, id: mailbox.id) : JMAP.Mailbox(name: mailbox.name, id: mailbox.id)
                }
                // An email in the trash shouldn't show up anywhere else
                try await client.move(emails: emails.map(\.id), from: target.role == .trash ? nil : resolved(source), to: resolved(target))
            }
        }
    }

    /// Adds a flag to emails, or removes it.
    public func set(_ flag: Flag, _ isSet: Bool, for emails: [EmailReference]) async throws {
        switch emailProtocol {
        case .imap:
            try await withSelected(emails) { client, uids in
                try await client.store(flag, isSet, for: uids)
            }
        case .jmap:
            guard let keyword: JMAP.Email.Keyword = JMAP.Email.Keyword(flag) else { return }
            try await withJMAP { try await $0.set(keyword, isSet, for: emails.map(\.id)) }
        }
    }

    // Selects each mailbox that the emails are in, and makes sure that their numbers still mean the same emails
    private func withSelected(_ emails: [EmailReference], _ operation: (IMAPClient, UIDSet) async throws -> Void) async throws {
        try await withIMAP(isRepeatable: true) { client in
            for (mailboxName, emails) in Dictionary(grouping: emails, by: \.mailboxName) {
                guard let mailboxName, let uids: UIDSet = UIDSet(emails.compactMap { $0.uid.map { UID(rawValue: $0) } }) else { continue }
                let status: IMAP.Mailbox.Status = try await client.select(mailbox: IMAP.Mailbox.Name(mailboxName))
                let validity: UInt32? = status.uidValidity.map { UInt32($0) }
                guard emails.allSatisfy({ $0.uidValidity == validity }) else {
                    throw IMAPError.unexpectedResponse("UIDVALIDITY of \(mailboxName) changed")
                }
                try await operation(client, uids)
            }
        }
    }

    private func append(_ message: Data, to role: Mailbox.Role, flags: [Flag]) async throws {
        let name: String = try await mailbox(role).name
        try await withIMAP { try await $0.append(message, to: IMAP.Mailbox.Name(name), flags: flags) }
    }

    // The mailbox for a purpose, which is created if there is none
    private func mailbox(_ role: Mailbox.Role) async throws -> Mailbox {
        let name: String = role.rawValue.capitalized
        let names: [String] = role == .archive ? [name, "Archives"] : [name]  // As Thunderbird on a computer calls it
        func find() async throws -> Mailbox? {
            // More than one can look right by its name, such as "Sent" and "Archive/Sent". The one closest to the top is meant.
            let mailboxes: [Mailbox] = try await mailboxes().sorted { $0.name.count < $1.name.count }
            return mailboxes.first { $0.role == role } ?? mailboxes.first { names.contains($0.name) && $0.parentID == nil }
        }
        if let mailbox: Mailbox = try await find() { return mailbox }
        try await createMailbox(name)
        guard let mailbox: Mailbox = try await find() else {
            throw AccountError.jmap(.set(.notFound))
        }
        return mailbox
    }
}

private extension Server {
    /// Whether the provider puts what is sent in the Sent mailbox by itself. A second copy would show up twice.
    var keepsCopies: Bool { ["gmail.com", "googlemail.com"].contains { hostname.lowercased().hasSuffix($0) } }
}

private extension JMAP.Email.Keyword {
    init?(_ flag: Flag) {
        switch flag {
        case .answered: self = .answered
        case .draft: self = .draft
        case .flagged: self = .flagged
        case .seen: self = .seen
        case .keyword(.junk): self = .junk
        case .keyword(.notJunk): self = .notjunk
        default: return nil
        }
    }
}
