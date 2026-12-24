// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import Account
import Foundation
import Testing

struct ConversationTests {
    private func groups(_ emails: [Email]) -> [[String]] { Conversation.grouped(emails).map { $0.emails.map(\.serverID) } }

    //Expect: Put emails together where the newest is, by what the server says.
    @Test func thread() {
        let emails: [Email] = [("1", "a"), ("2", "b"), ("3", "a"), ("4", "c"), ("5", "a")].map { Email(threadID: [$0.1], id: $0.0) }
        #expect(groups(emails) == [["1", "3", "5"], ["2"], ["4"]])
    }

    //Expect: Follow the answers if the server doesn't know conversations.
    //Case: When the email between two others joins them, and when one names an email that isn't there.
    @Test func answers() {
        let emails: [Email] = [
            Email(messageID: ["<4>"], inReplyTo: ["<gone>"], id: "4"), Email(messageID: ["<3>"], inReplyTo: ["<2>"], id: "3"), Email(messageID: ["<9>"], id: "9"),
            Email(messageID: ["<1>"], id: "1"), Email(messageID: ["<2>"], inReplyTo: ["<1>"], id: "2"), Email(messageID: ["<5>"], references: ["<gone>"], id: "5")
        ]
        #expect(groups(emails) == [["4", "5"], ["3", "1", "2"], ["9"]])
    }

    //Expect: Keep emails apart that say nothing, and those of different accounts.
    @Test func apart() {
        #expect(groups([Email(threadID: [""], id: "1"), Email(messageID: [""], id: "2"), Email(id: "3")]) == [["1"], ["2"], ["3"]])
        var emails: [Email] = [Email(threadID: ["a"], id: "1"), Email(threadID: ["a"], id: "2")]
        emails[0].accountID = UUID()
        #expect(groups(emails) == [["1"], ["2"]])
        #expect(groups([]) == [])
    }
}
