// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation

/// Why a folder can't have a name.
public enum FolderError: Error, Equatable {
    /// There is one with that name in the same place.
    case exists(String)
    /// The server uses the character to separate a folder from the one that holds it.
    case separator(Character)
}

/// What deleting a folder does.
public enum FolderRemoval: Equatable, Sendable {
    /// The folder moves to the trash with all that is in it.
    case trash
    /// The folder and all that is in it are gone.
    case permanent
    /// Gmail's folders are labels, so the emails stay in its archive.
    case label
}

/// Creating, renaming, moving and deleting folders. A name here is only the folder's own, whatever the protocol.
extension Account {
    /// Creates a folder in another, or at the top.
    public func createFolder(_ name: String, in parent: Mailbox?) async throws {
        let mailboxes: [Mailbox] = try await mailboxes()
        let path: String = try mailboxes.path(name, in: parent)
        try await createMailbox(path, in: parent?.id)
        if emailProtocol == .imap { try? await setSubscribed(Mailbox(path), true) }  // Other apps may only show the mailboxes that are
    }

    /// Renames a folder, moves it into another one, or both. The folders in it come along.
    public func changeFolder(_ folder: Mailbox, to name: String, in parent: Mailbox?) async throws {
        let mailboxes: [Mailbox] = try await mailboxes()
        let path: String = try mailboxes.path(name, in: parent, for: folder)
        switch emailProtocol {
        case .imap:
            guard path != folder.name else { return }
            let old: [Mailbox] = [folder] + mailboxes.descendants(of: folder)
            try await rename(folder, to: path)
            for mailbox in old where mailbox.isSubscribed {  // Servers keep subscriptions by name
                try? await setSubscribed(Mailbox("\(path)\(mailbox.name.dropFirst(folder.name.count))"), true)
                try? await setSubscribed(mailbox, false)
            }
        case .jmap:
            try await withJMAP { try await $0.move(mailbox: folder.id, to: parent?.id, name: name) }
        }
    }

    /// What deleting a folder would do.
    ///
    /// - Parameter mailboxes: All mailboxes of the account.
    public func removal(of folder: Mailbox, in mailboxes: [Mailbox]) -> FolderRemoval {
        if server(.smtp)?.keepsCopies == true { return .label }
        guard let trash: Mailbox = mailboxes.first(where: { $0.role == .trash }), emailProtocol == .jmap || trash.pathSeparator != nil else { return .permanent }
        return mailboxes.descendants(of: trash).contains { $0.isSame(as: folder) } ? .permanent : .trash
    }

    /// Deletes a folder and the folders in it.
    ///
    /// - Parameter removal: What the person agreed to; see ``removal(of:in:)``.
    public func deleteFolder(_ folder: Mailbox, _ removal: FolderRemoval) async throws {
        let mailboxes: [Mailbox] = try await mailboxes()
        switch removal {
        case .trash:
            guard let trash: Mailbox = mailboxes.first(where: { $0.role == .trash }) else { throw AccountError.jmap(.set(.notFound)) }
            let taken: Set<String> = Set(mailboxes.children(of: trash).map(\.lastName))
            let names: [String] = [folder.lastName] + (2...(taken.count + 2)).map { "\(folder.lastName) \($0)" }
            try await changeFolder(folder, to: names.first { !taken.contains($0) } ?? folder.lastName, in: trash)
        case .permanent, .label:
            for mailbox in mailboxes.descendants(of: folder).reversed() + [folder] {  // A server refuses one that holds others
                switch emailProtocol {
                case .imap:
                    try await delete(mailbox)
                    try? await setSubscribed(mailbox, false)
                case .jmap:
                    try await withJMAP { try await $0.destroy(mailbox: mailbox.id, withEmails: true) }
                }
            }
        }
    }
}

extension [Mailbox] {
    /// The mailbox that holds another; `nil` if it's at the top.
    public func parent(of mailbox: Mailbox) -> Mailbox? { first { children(of: $0).contains { $0.isSame(as: mailbox) } } }

    /// The mailboxes inside another, at any depth. Each comes after the one that holds it.
    public func descendants(of mailbox: Mailbox) -> [Mailbox] {
        if let separator: Character = mailbox.pathSeparator {
            // Not every level between them has to be a mailbox
            return filter { $0.name.hasPrefix("\(mailbox.name)\(separator)") }.sorted { $0.name.count < $1.name.count }
        }
        return children(of: mailbox).flatMap { [$0] + descendants(of: $0) }
    }

    /// The name that the server knows a folder by, after checking that it can be used.
    func path(_ name: String, in parent: Mailbox?, for folder: Mailbox? = nil) throws -> String {
        let siblings: [Mailbox] = parent.map { children(of: $0) } ?? filter { self.parent(of: $0) == nil }
        if siblings.contains(where: { sibling in sibling.lastName == name && folder.map { !sibling.isSame(as: $0) } ?? true }) { throw FolderError.exists(name) }
        guard let separator: Character = parent?.pathSeparator ?? lazy.compactMap(\.pathSeparator).first else { return name }
        if name.contains(separator) { throw FolderError.separator(separator) }
        if let parent { return "\(parent.name)\(separator)\(name)" }
        // Some servers keep everything inside the inbox
        let others: [Mailbox] = filter { $0.name.uppercased() != "INBOX" }
        let inbox: String = "INBOX\(separator)"
        return !others.isEmpty && others.allSatisfy { $0.name.hasPrefix(inbox) } ? "\(inbox)\(name)" : name
    }
}
