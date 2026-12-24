// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation

/// Emails that answer each other, in the order of the list that they come from.
public struct Conversation: Identifiable, Sendable {
    /// Never empty.
    public let emails: [Email]

    /// The first in the list, which is the newest.
    public var newest: Email { emails[0] }

    // MARK: Identifiable
    public var id: Email.ID { newest.id }

    /// A conversation of one email.
    public init(_ email: Email) {
        emails = [email]
    }

    private init(emails: [Email]) {
        self.emails = emails
    }

    /// Sorts emails into conversations, which take the place of their first email.
    ///
    /// They belong together if the server says so, or if one names the other as what it answers.
    public static func grouped(_ emails: [Email]) -> [Self] {
        var parents: [Int] = Array(emails.indices)
        func root(_ index: Int) -> Int {
            var index: Int = index
            while parents[index] != index {
                index = parents[index]
            }
            return index
        }
        var first: [String: Int] = [:]
        for (index, email) in emails.enumerated() {
            for key in email.conversationKeys {
                guard let other: Int = first[key] else {
                    first[key] = index
                    continue
                }
                let (a, b): (Int, Int) = (root(index), root(other))
                parents[max(a, b)] = min(a, b)  // The first one stands for all
            }
        }
        var members: [Int: [Email]] = [:]
        for (index, email) in emails.enumerated() {
            members[root(index), default: []].append(email)
        }
        return members.keys.sorted().compactMap { members[$0].map { Self(emails: $0) } }
    }
}

private extension Email {
    /// What emails of the same conversation have in common. Every account has its own.
    var conversationKeys: Set<String> {
        let threads: [String] = threadID.filter { !$0.isEmpty }.map { "thread \($0)" }
        let messages: [String] = (messageID + inReplyTo + references).filter { !$0.isEmpty }.map { "message \($0)" }
        let account: String = accountID?.uuidString ?? ""
        return Set((threads + messages).map { "\(account) \($0)" })
    }
}
