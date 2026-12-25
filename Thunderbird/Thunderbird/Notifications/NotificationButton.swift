// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

#if os(iOS)
import Core
import NewMail
import UserNotifications

/// What can be done with an email from its notification, without opening the app.
enum NotificationButton: String, CaseIterable {
    case read, archive, trash

    /// The buttons of every notification about one message.
    static var category: UNNotificationCategory {
        UNNotificationCategory(identifier: MailLink.messageCategory, actions: allCases.map(\.action), intentIdentifiers: [])
    }

    private var action: UNNotificationAction {
        switch self {
        case .read:
            UNNotificationAction(identifier: rawValue, title: String(localized: "mark_read_button"), icon: UNNotificationActionIcon(systemImageName: "envelope.open"))
        // These take the email away, so not for whoever picks up a locked phone
        case .archive:
            UNNotificationAction(
                identifier: rawValue, title: String(localized: "archive_button"), options: .authenticationRequired,
                icon: UNNotificationActionIcon(systemImageName: "archivebox"))
        case .trash:
            UNNotificationAction(
                identifier: rawValue, title: String(localized: "trash_button"), options: [.authenticationRequired, .destructive],
                icon: UNNotificationActionIcon(systemImageName: "trash"))
        }
    }

    /// Does it on the mail server that the link is about.
    func perform(on link: MailLink, in accounts: [Account]) async throws {
        var problem: Error?
        for account in accounts {
            do {
                guard try await account.matches(link) else { continue }
                guard let (email, mailbox): (Email, Mailbox) = try await account.email(for: link) else { continue }
                return try await perform(on: email, in: mailbox, of: account)
            } catch {
                problem = problem ?? error
            }
        }
        throw problem ?? JMAPError.underlying(URLError(.resourceUnavailable))
    }

    private func perform(on email: Email, in mailbox: Mailbox, of account: Account) async throws {
        let reference: EmailReference = EmailReference(email, in: account)
        switch self {
        case .read: try await account.set(.seen, true, for: [reference])
        case .archive: try await account.archive([email], from: mailbox)
        case .trash: try await account.move([reference], from: mailbox, to: .trash)
        }
    }
}
#endif
