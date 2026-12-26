// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation
import JMAP
import UserNotifications

/// Clears notifications about mail that was dealt with, on this device or another.
public enum DeliveredMail {
    // What an account's server says about the mail that was notified about
    struct Answer: Sendable {
        let accountID: String
        /// The unread emails in the inbox.
        let unread: Int?
        /// The emails that are still waiting to be read.
        let waiting: Set<String>
    }

    /// Asks the mail servers about the notifications that are still shown, and removes those that are done with. If a server
    /// doesn't answer in time, its notifications stay.
    public static func clear(within limit: Duration = .seconds(5)) async {
        let shown: [String: MailLink] = await shown()
        guard !shown.isEmpty, let settings: NotificationSettings = .saved else { return }
        let done: [String] = await done(shown, settings.accounts, within: limit) { await answer($0, Array(shown.values)) }
        guard !done.isEmpty else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: done)
    }

    // Only those that were sent to the device. The app's own say that something went wrong.
    private static func shown() async -> [String: MailLink] {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getDeliveredNotifications { notifications in
                let requests: [UNNotificationRequest] = notifications.map(\.request).filter { $0.trigger is UNPushNotificationTrigger }
                let links: [(String, MailLink)] = requests.compactMap { request in MailLink(notification: request.content.userInfo).map { (request.identifier, $0) } }
                continuation.resume(returning: Dictionary(links) { first, _ in first })
            }
        }
    }

    /// The notifications to remove.
    ///
    /// - Parameter shown: What each notification leads to.
    static func done(
        _ shown: [String: MailLink], _ accounts: [NotificationSettings.Account], within limit: Duration,
        answer: @escaping @Sendable (NotificationSettings.Account) async -> Answer?
    ) async -> [String] {
        await withTaskGroup(of: (isLate: Bool, answer: Answer?).self) { group in
            for account in accounts {
                group.addTask { (false, await answer(account)) }
            }
            group.addTask {
                try? await Task.sleep(for: limit)
                return (true, nil)
            }
            var done: [String] = []
            var left: Int = accounts.count
            while left > 0, let next: (isLate: Bool, answer: Answer?) = await group.next(), !next.isLate {
                left -= 1
                guard let answer: Answer = next.answer else { continue }
                done += shown.filter { isDone($0.value, answer) }.map(\.key)
            }
            group.cancelAll()
            return done.sorted()
        }
    }

    private static func isDone(_ link: MailLink, _ answer: Answer) -> Bool {
        guard link.accountID == answer.accountID else { return false }
        return switch link {
        case .message(let id, _): !answer.waiting.contains(id)
        case .inbox: answer.unread == 0
        }
    }

    private static func answer(_ account: NotificationSettings.Account, _ links: [MailLink]) async -> Answer? {
        guard let client: JMAPClient = await account.client(), let accountID: String = client.mailAccountID else { return nil }
        let ids: [String] = links.filter { $0.accountID == accountID }.compactMap(\.messageID)
        guard links.contains(where: { $0.accountID == accountID }), let mailboxes: [Mailbox] = try? await client.mailboxes() else { return nil }
        var emails: [Email] = []
        if !ids.isEmpty {
            guard let answered: [Email] = try? await client.emails(ids) else { return nil }
            emails = answered
        }
        return Answer(
            accountID: accountID, unread: mailboxes.first { $0.role == .inbox }?.unreadEmails,
            waiting: Set(emails.filter { isWaiting($0, in: mailboxes) }.map(\.id)))
    }

    /// Whether an email is where it was notified about, unread: in the inbox, or in the folder that a rule chose.
    static func isWaiting(_ email: Email, in mailboxes: [Mailbox]) -> Bool {
        guard email.keywords["$seen"] != true else { return false }
        let holding: [Mailbox] = mailboxes.filter { email.mailboxIDs[$0.id] == true }
        if holding.contains(where: { $0.role == .inbox }) { return true }
        return email.keywords["$notify"] == true && holding.contains { ![.trash, .junk].contains($0.role) }
    }
}
