// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import EmailAddress
import Foundation
import JMAP

/// What a notification about new mail can say, read from the mail servers.
public struct NewMail: Equatable, Sendable {
    /// Who wrote the message; `nil` if it couldn't be read, or shouldn't be shown.
    public let sender: String?
    public let subject: String?
    /// The unread emails in all inboxes; `nil` if the number isn't known, or shouldn't be shown.
    public let unread: Int?

    init(sender: String? = nil, subject: String? = nil, unread: Int? = nil) {
        self.sender = sender
        self.subject = subject
        self.unread = unread
    }

    // What one account's server said
    struct Answer: Sendable {
        let index: Int
        var email: (sender: String?, subject: String?)?
        var unread: Int?
    }

    /// Reads what there is to say, from all servers at once. What hasn't arrived in time is left out.
    ///
    /// - Parameter link: The message, or the inbox, that the notification is about.
    public static func read(_ link: MailLink?, _ settings: NotificationSettings, within limit: Duration = .seconds(20)) async -> Self {
        await read(link, settings, within: limit) { index, account, link in
            await answer(index, account, link, settings: settings)
        }
    }

    static func read(
        _ link: MailLink?, _ settings: NotificationSettings, within limit: Duration,
        answer: @escaping @Sendable (Int, NotificationSettings.Account, MailLink?) async -> Answer
    ) async -> Self {
        let answers: [Answer] = await withTaskGroup(of: Answer?.self) { group in
            for (index, account) in settings.accounts.enumerated() {
                group.addTask { await answer(index, account, link) }
            }
            group.addTask {
                try? await Task.sleep(for: limit)
                return nil
            }
            var answers: [Answer] = []
            while answers.count < settings.accounts.count, let answer: Answer = await group.next() ?? nil {
                answers.append(answer)
            }
            group.cancelAll()
            return answers
        }
        let email: (sender: String?, subject: String?)? = settings.showsContent ? answers.lazy.compactMap(\.email).first : nil
        return Self(sender: email?.sender, subject: email?.subject, unread: settings.showsBadge ? unread(answers, settings) : nil)
    }

    // The app's last count stands in for a server that didn't answer
    private static func unread(_ answers: [Answer], _ settings: NotificationSettings) -> Int? {
        var sum: Int = 0
        for (index, account) in settings.accounts.enumerated() {
            guard let count: Int = answers.first(where: { $0.index == index })?.unread ?? account.unread else { return nil }
            sum += count
        }
        return sum
    }

    private static func answer(_ index: Int, _ account: NotificationSettings.Account, _ link: MailLink?, settings: NotificationSettings) async -> Answer {
        var answer: Answer = Answer(index: index)
        guard let client: JMAPClient = await account.client() else { return answer }
        if settings.showsContent, let id: String = link?.messageID, link?.accountID == client.mailAccountID,
            let email: Email = try? await client.emails([id]).first
        {
            answer.email = (email.from?.first?.addresses.first?.displayName, email.subject?.nonempty)
        }
        if settings.showsBadge {
            answer.unread = try? await client.mailboxes().first { $0.role == .inbox }?.unreadEmails
        }
        return answer
    }

    // An expired token isn't renewed here: the app does that, and a refresh token may work only once
    fileprivate static func authorization(for user: String) -> Authorization? {
        guard let stored: String = Keychain.credentials.read(user).text else { return nil }
        return authorization(stored, user: user)
    }

    /// Reads a credential as the app stores it: base64 of "user:password", or of "token:expiration:refresh token".
    static func authorization(_ stored: String, user: String) -> Authorization? {
        guard let text: String = Data(base64Encoded: stored).flatMap({ String(data: $0, encoding: .utf8) }) else { return nil }
        if text.hasPrefix("\(user):") { return .basic(user, String(text.dropFirst(user.count + 1))) }
        let parts: [Substring] = text.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let expiration: TimeInterval = TimeInterval(parts[1]), Date(timeIntervalSince1970: expiration) > .now else { return nil }
        return .bearer(String(parts[0]))
    }
}

extension NotificationSettings.Account {
    /// Signs in to the account's server; `nil` if that isn't possible.
    func client() async -> JMAPClient? {
        guard let host, let authorization: Authorization = NewMail.authorization(for: user) else { return nil }
        return try? await .session(Server(authorization: authorization, host: host, port: port))
    }
}

private extension EmailAddress {
    // The name if there is one, else the address
    var displayName: String? { label?.nonempty ?? value.nonempty }
}

private extension String {
    var nonempty: String? { isEmpty ? nil : self }
}
