// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/
@testable import Account
import Foundation
import struct JMAP.EmailTraits
import Testing

struct MailRuleTests {
    private func traits(from: String = "a@b.example", to: String = "me@example.com", list: String? = nil) throws -> EmailTraits {
        var object: [String: Any] = ["id": "1", "from": [["email": from]], "to": [["email": to]], "cc": NSNull()]
        object["header:List-Id:asText"] = list ?? NSNull()
        return try JSONDecoder().decode(EmailTraits.self, from: JSONSerialization.data(withJSONObject: object))
    }

    //Expect: What was saved comes back, whatever is in it.
    @Test func script_roundTrip() throws {
        let rules: [MailRule] = [
            MailRule(value: "News@Shop.example", folder: "Shops/\"Odd\" \\ Läden\nx", stars: true, notifies: true),
            MailRule(field: .domain, value: "@shop.example", marksRead: true), MailRule(field: .list, value: "news.shop.example", folder: "Lists", marksRead: true),
            MailRule(field: .recipient, value: "alias@example.com", folder: "Alias", notifies: false, isOn: false)
        ]
        let text: String = try MailRuleScript.text(rules)
        #expect(try MailRuleScript.rules(text) == rules)
        #expect(text.contains("if address :is \"from\" \"news@shop.example\" {\n    fileinto :create :flags [\"\\\\Flagged\", \"$notify\"] \"Shops/\\\"Odd\\\" \\\\ Lädenx\";\n    stop;\n}"))
        #expect(text.contains("if address :domain :matches \"from\" [\"shop.example\", \"*.shop.example\"] {\n    keep :flags [\"\\\\Seen\"];"))
        #expect(text.contains("if header :contains \"list-id\" \"<news.shop.example>\" {\n    fileinto :create :flags [\"\\\\Seen\"] \"Lists\";"))
        #expect(!text.contains("if address :is [\"to\", \"cc\"]"))  // It's off
        #expect(try MailRuleScript.rules(try MailRuleScript.text([])).isEmpty)
    }

    //Expect: Mail can stay in the inbox without a notification, and an exception before that keeps its own.
    @Test func script_quiet() throws {
        let quiet: MailRule = MailRule(field: .automated, notifies: false)
        let rules: [MailRule] = [MailRule(value: "codes@bank.example"), quiet]
        let text: String = try MailRuleScript.text(rules)
        #expect(quiet.isComplete && quiet.isQuiet && rules[0].isException)
        #expect(try MailRuleScript.rules(text) == rules)
        #expect(text.contains("if address :is \"from\" \"codes@bank.example\" {\n    keep;\n    stop;\n}"))
        #expect(text.contains("if anyof(exists \"list-id\", exists \"list-unsubscribe\", "))
        #expect(text.contains("{\n    keep :flags [\"underveil-quiet\"];\n    stop;\n}"))
        // Not where it says nothing new
        #expect(try !MailRuleScript.text([MailRule(value: "a@b.example", folder: "A", notifies: false), MailRule(value: "a@b.example", marksRead: true, notifies: false)]).contains("quiet\""))
    }

    //Expect: Read what the app wrote before it knew how to be quiet.
    @Test func script_before() throws {
        let rules: [MailRule] = [MailRule(value: "a@b.example", stars: true, notifies: false)]
        let text: String = try MailRuleScript.text(rules, marksQuiet: false)
        #expect(!text.contains("underveil-quiet"))
        #expect(try MailRuleScript.rules(text) == rules)
    }

    //Expect: What programs and lists send, and nothing that a person wrote.
    @Test(arguments: [
        ("header:List-Id:asText", "News <news.b.example>", true), ("header:List-Unsubscribe:asRaw", " <https://b.example/u>", true),
        ("header:Auto-Submitted:asText", "Auto-Generated", true), ("header:Auto-Submitted:asText", "no", false), ("header:Precedence:asText", "Bulk", true),
        ("header:Precedence:asText", "first-class", false)
    ]) func matches_automated(_ header: String, _ value: String, _ isAutomated: Bool) throws {
        let object: [String: Any] = ["id": "1", "from": [["email": "ann@b.example"]], header: value]
        let email: EmailTraits = try JSONDecoder().decode(EmailTraits.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(MailRule(field: .automated).matches(email) == isAutomated)
    }

    @Test func matches_robot() throws {
        #expect(MailRule(field: .automated).matches(try traits(from: "No-Reply+7@b.example")))
        #expect(!MailRule(field: .automated).matches(try traits(from: "norman@b.example")))
    }

    //Expect: Refuse to read a script that someone else changed.
    @Test func script_changed() throws {
        let text: String = try MailRuleScript.text([MailRule(value: "a@b.example", folder: "A")])
        for changed in ["\(text)redirect \"x@example.com\";\n", text.replacing("fileinto", with: "discard; #"), "keep;", ""] {
            #expect(throws: MailRuleError.changedElsewhere) { try MailRuleScript.rules(changed) }
        }
    }

    //Expect: Only a line that runs counts.
    @Test func script_isIncluded() {
        #expect(MailRuleScript.isIncluded(in: "require \"include\";\ninclude :personal :optional \"app-rules\";\n"))
        #expect(MailRuleScript.isIncluded(in: "include\n  \"app-rules\" ;"))
        #expect(!MailRuleScript.isIncluded(in: "# include :personal \"app-rules\";"))
        #expect(!MailRuleScript.isIncluded(in: "/* later:\ninclude \"app-rules\"; */ keep;"))
        #expect(!MailRuleScript.isIncluded(in: "include \"other\"; fileinto \"app-rules\";"))
    }

    //Expect: Nothing that would break out of the script, or match everything.
    @Test(arguments: [
        ("", MailRule.Field.sender), ("shop.example", .sender), ("a@b.example\"; discard; #", .sender), ("a b@c.example", .recipient), ("*", .domain), ("example", .domain),
        ("a@b.example", .domain), (".example.com", .domain), ("<x>", .list), ("a\\", .list), ("a@b.example,c@d.example", .sender)
    ]) func condition_refused(_ value: String, _ field: MailRule.Field) {
        #expect(MailRule(field: field, value: value, folder: "A").isComplete == false)
    }

    //Expect: A rule needs something to do.
    @Test func isComplete() {
        #expect(!MailRule(value: "a@b.example").isComplete)
        #expect(MailRule(value: "a@b.example", stars: true).isComplete)
    }

    //Expect: The same decision as the server's.
    @Test func matches() throws {
        #expect(MailRule(value: "A@B.example").matches(try traits(from: "a@b.Example")))
        #expect(!MailRule(value: "a@b.example").matches(try traits(from: "aa@b.example")))
        #expect(MailRule(field: .domain, value: "b.example").matches(try traits(from: "x@mail.b.example")))
        #expect(!MailRule(field: .domain, value: "b.example").matches(try traits(from: "x@notb.example")))
        #expect(MailRule(field: .recipient, value: "me@example.com").matches(try traits()))
        #expect(MailRule(field: .list, value: "news.b.example").matches(try traits(list: "The \"News\" <News.b.example>")))
        #expect(!MailRule(field: .list, value: "news.b.example").matches(try traits()))
    }

    //Expect: The inbox before other mailboxes, and none that the email isn't in.
    @Test func mailboxHolding() {
        let shops: Mailbox = Mailbox("Shops", id: "1")
        let inbox: Mailbox = Mailbox("Inbox", role: .inbox, id: "2")
        #expect([shops, inbox].mailbox(holding: ["1": true, "2": true])?.id == "2")
        #expect([shops, inbox].mailbox(holding: ["1": true])?.id == "1")
        #expect([shops, inbox].mailbox(holding: ["3": true, "2": false]) == nil)
    }

    //Expect: Names from the top down.
    @Test func rulePath() {
        let top: Mailbox = Mailbox("Shops", id: "1")
        let below: Mailbox = Mailbox("Books", parentID: "1", id: "2")
        #expect([top, below].rulePath(of: below) == "Shops/Books")
        #expect([top, below].rulePath(of: top) == "Shops")
    }
}
