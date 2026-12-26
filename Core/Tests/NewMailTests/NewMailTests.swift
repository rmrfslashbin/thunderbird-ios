// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation
import JMAP
@testable import NewMail
import Testing

struct NewMailTests {
    private let link: MailLink = .message(id: "m1", accountID: "b")
    private let accounts: [NotificationSettings.Account] = [
        .init(user: "a@example.com", host: "mail.example.com", unread: 3), .init(user: "b@example.com", host: nil, unread: 2)
    ]

    private func read(content: Bool = true, badge: Bool = true, accounts: [NotificationSettings.Account]? = nil, _ answers: [NewMail.Answer]) async -> NewMail {
        let settings: NotificationSettings = NotificationSettings(accounts: accounts ?? self.accounts, showsContent: content, showsBadge: badge)
        return await NewMail.read(link, settings, within: .milliseconds(200)) { index, _, _ in
            if let answer: NewMail.Answer = answers.first(where: { $0.index == index }) { return answer }
            try? await Task.sleep(for: .seconds(30))  // A server that hangs
            return NewMail.Answer(index: index)
        }
    }

    //Expect: Say who wrote and count all inboxes, using the app's last count for an account that can't be asked.
    @Test func read() async {
        let mail: NewMail = await read([.init(index: 0, email: ("Ann", "Lunch"), unread: 5), .init(index: 1)])
        #expect(mail == NewMail(sender: "Ann", subject: "Lunch", unread: 7))
    }

    //Expect: Use what has arrived when another server hangs.
    @Test func read_keepsWhatArrived() async {
        let start: ContinuousClock.Instant = .now
        #expect(await read([.init(index: 0, email: ("Ann", nil), unread: 5)]) == NewMail(sender: "Ann", unread: 7))
        #expect(await read([]) == NewMail(unread: 5))
        #expect(start.duration(to: .now) < .seconds(10))
    }

    //Expect: Leave out what the settings turn off, and a count that isn't complete.
    @Test func read_followsSettings() async {
        let answers: [NewMail.Answer] = [.init(index: 0, email: ("Ann", "Lunch"), unread: 5), .init(index: 1)]
        #expect(await read(content: false, answers) == NewMail(unread: 7))
        #expect(await read(badge: false, answers) == NewMail(sender: "Ann", subject: "Lunch"))
        #expect(await read(accounts: [accounts[0], .init(user: "b@example.com", host: nil)], answers).unread == nil)
        #expect(await read(accounts: [], []) == NewMail(unread: 0))
    }

    //Expect: Read a stored credential, but never use a token that has expired.
    @Test func authorization() {
        func stored(_ text: String) -> String { Data(text.utf8).base64EncodedString() }
        #expect(NewMail.authorization(stored("a@example.com:p:w"), user: "a@example.com") == .basic("a@example.com", "p:w"))
        #expect(NewMail.authorization(stored("token:\(Date.now.timeIntervalSince1970 + 60.0):refresh"), user: "a@example.com") == .bearer("token"))
        #expect(NewMail.authorization(stored("token:1.0:refresh"), user: "a@example.com") == nil)
        #expect(NewMail.authorization("?", user: "a@example.com") == nil)
    }
}

struct MailLinkTests {
    //Expect: Read the ids in a link, whatever they contain, and nothing from any other link.
    @Test(arguments: [
        ("underveil-mail://message/b/eaaaab", MailLink.message(id: "eaaaab", accountID: "b")),
        ("underveil-mail://message/a%2Fb/x%20%25", .message(id: "x %", accountID: "a/b")), ("underveil-mail://inbox/b", .inbox(accountID: "b")),
        ("underveil-mail://message/b", nil), ("underveil-mail://message/b/c/d", nil), ("underveil-mail://open", nil), ("https://message/b/c", nil)
    ]) func link(_ url: String, _ expected: MailLink?) throws {
        #expect(MailLink(try #require(URL(string: url))) == expected)
    }

    //Expect: Read the same link again, also from ids with characters that mean something in a URL.
    @Test(arguments: [MailLink.message(id: "m1", accountID: "b"), .message(id: "a/b?c#d %é", accountID: "x/y"), .inbox(accountID: "b")])
    func link_isReadBack(_ link: MailLink) {
        #expect(MailLink(link.url) == link)
    }
}

struct DeliveredMailTests {
    private let shown: [String: MailLink] = [
        "read": .message(id: "1", accountID: "a"), "waiting": .message(id: "2", accountID: "a"), "many": .inbox(accountID: "a"), "other": .message(id: "1", accountID: "b")
    ]
    private let accounts: [NotificationSettings.Account] = [.init(user: "a@example.com", host: "a.example.com"), .init(user: "b@example.com", host: "b.example.com")]

    private func done(unread: Int?, waiting: Set<String> = ["2"]) async -> [String] {
        await DeliveredMail.done(shown, accounts, within: .milliseconds(200)) { account in
            if account.user == "a@example.com" { return DeliveredMail.Answer(accountID: "a", unread: unread, waiting: waiting) }
            try? await Task.sleep(for: .seconds(30))  // A server that hangs
            return nil
        }
    }

    //Expect: Remove what was dealt with, and nothing of an account whose server doesn't answer.
    @Test func done() async {
        let start: ContinuousClock.Instant = .now
        #expect(await done(unread: 1) == ["read"])
        #expect(await done(unread: 0, waiting: []) == ["many", "read", "waiting"])
        #expect(await done(unread: nil) == ["read"])
        #expect(start.duration(to: .now) < .seconds(10))
    }

    //Expect: Only unread mail waits, in the inbox or where a rule filed it, but not once it was thrown away.
    @Test(arguments: [
        ("inbox", [String](), true), ("inbox", ["$seen"], false), ("shops", [], false), ("shops", ["$notify"], true), ("shops", ["$notify", "$seen"], false),
        ("trash", ["$notify"], false), ("gone", ["$notify"], false)
    ]) func isWaiting(_ mailbox: String, _ keywords: [String], _ expected: Bool) throws {
        let json: String = #"[{"id":"inbox","name":"Inbox","role":"inbox"},{"id":"shops","name":"Shops"},{"id":"trash","name":"Trash","role":"trash"}]"#
        let mailboxes: [Mailbox] = try JSONDecoder().decode([Mailbox].self, from: Data(json.utf8))
        let email: Email = Email(
            blobID: "", threadID: "", mailboxIDs: [mailbox: true], keywords: Dictionary(uniqueKeysWithValues: keywords.map { ($0, true) }), size: 0, id: "1")
        #expect(DeliveredMail.isWaiting(email, in: mailboxes) == expected)
    }
}
