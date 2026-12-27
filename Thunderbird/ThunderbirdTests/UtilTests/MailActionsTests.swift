// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import Foundation
import Testing
@testable import Thunderbird

@MainActor struct MailActionsTests {
    private struct Failure: Error {}

    private func actions(delay: Duration = .seconds(60)) async -> MailActions {
        let loader: MailboxLoader = MailboxLoader()
        await loader.load(MailboxSelection(accountID: UUID(), mailbox: Mailbox("INBOX", role: .inbox))) { [Email(id: "1"), Email(id: "2")] }
        return MailActions(loader, delay: delay)
    }

    private func ids(_ actions: MailActions) -> [String] {
        guard case .emails(let emails) = actions.loader.content else { return [] }
        return emails.map(\.id).filter { !actions.hidden.contains($0) }
    }

    //Expect: Hide the email, tell the server nothing, and show it again.
    @Test func undo() async {
        let actions: MailActions = await actions()
        actions.move(["1"], to: .archive) { Issue.record("Committed") }
        #expect(ids(actions) == ["2"])
        actions.undo()
        #expect(ids(actions) == ["1", "2"])
        #expect(actions.commitNow() == nil)
    }

    //Expect: Tell the server once, after the delay.
    @Test func move_commitsAfterDelay() async throws {
        let actions: MailActions = await actions(delay: .milliseconds(20))
        await confirmation { confirm in
            await withCheckedContinuation { continuation in
                actions.move(["1"], to: .trash) {
                    confirm()
                    continuation.resume()
                }
            }
        }
        #expect(actions.pending == nil)
        #expect(ids(actions) == ["2"])
    }

    //Expect: Finish the first move when a second one starts, and be able to undo only the second.
    @Test func move_commitsPrevious() async {
        let actions: MailActions = await actions()
        await withCheckedContinuation { continuation in
            actions.move(["1"], to: .archive) { continuation.resume() }
            actions.move(["2"], to: .archive) { Issue.record("Committed") }
        }
        #expect(ids(actions) == [])
        actions.undo()
        #expect(ids(actions) == ["2"])
    }

    //Expect: Show the email again, and say why.
    @Test func move_restoresEmail_whenServerRefuses() async {
        let actions: MailActions = await actions()
        actions.move(["1"], to: .archive) { throw Failure() }
        await actions.commitNow()?.value
        #expect(ids(actions) == ["1", "2"])
        #expect(actions.error is Failure)
    }

    //Expect: Change the flag at once, and take it back if the server refuses.
    @Test func set() async {
        let actions: MailActions = await actions()
        let failing: Task<Void, Never> = actions.set(.flagged, true, for: ["1"]) { throw Failure() }
        #expect(actions.flags(of: Email(id: "1")) == [.flagged])
        await failing.value
        #expect(actions.flags(of: Email(id: "1")) == [])
        await actions.set(.seen, true, for: ["1"]) {}.value
        #expect(actions.flags(of: Email(id: "1")) == [.seen])
    }

    //Expect: Step through the list in both directions, stop at its ends, and skip an email that is being moved.
    @Test func email_after() async {
        let loader: MailboxLoader = MailboxLoader()
        await loader.load(MailboxSelection(accountID: UUID(), mailbox: Mailbox("INBOX", role: .inbox))) { _, _ in EmailPage(emails: ["1", "2", "3"].map { Email(id: $0) }) }
        let actions: MailActions = MailActions(loader, delay: .seconds(60))
        #expect(actions.email(1, after: Email(id: "1"))?.id == "2")
        #expect(actions.email(-1, after: Email(id: "2"))?.id == "1")
        #expect(actions.email(1, after: Email(id: "3")) == nil)
        #expect(actions.email(-1, after: Email(id: "1")) == nil)
        #expect(actions.email(1, after: Email(id: "gone")) == nil)
        actions.move(["2"], to: .archive) {}
        #expect(actions.email(1, after: Email(id: "1"))?.id == "3")
    }

    //Expect: Move several at once, and bring them all back together.
    @Test func move_several() async {
        let actions: MailActions = await actions()
        actions.move(["1", "2"], to: .junk) { Issue.record("Committed") }
        #expect(ids(actions) == [])
        #expect(actions.pending?.emails.count == 2)
        actions.undo()
        #expect(ids(actions) == ["1", "2"])
        actions.move([], to: .junk) { Issue.record("Committed") }
        #expect(actions.pending == nil)
    }

    //Expect: Change the flag of all, and take it back from all if the server refuses.
    @Test func set_several() async {
        let actions: MailActions = await actions()
        let failing: Task<Void, Never> = actions.set(.seen, true, for: ["1", "2"]) { throw Failure() }
        #expect(actions.emails.allSatisfy { !$0.isUnread })
        await failing.value
        #expect(actions.emails.allSatisfy { $0.isUnread })
    }

    //Expect: Mark an opened email as read in the reader and in the list, and tell the server.
    @Test func read() async throws {
        let actions: MailActions = await actions()
        let place: MailPlace = MailPlace(Mailbox("INBOX", role: .inbox), in: [Account("reader@example.com")])
        #expect(!actions.read(Email(id: "1"), in: place).isUnread)
        #expect(actions.emails.map(\.isUnread) == [false, true])
        for _ in 0..<100 where actions.error == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(actions.error != nil)  // The account has no server, so telling it fails
        #expect(actions.emails.map(\.isUnread) == [true, true])
    }

    //Expect: Leave an email that is already read alone.
    @Test func read_again() async {
        let actions: MailActions = await actions()
        await actions.set(.seen, true, for: ["1"]) {}.value
        let place: MailPlace = MailPlace(Mailbox("INBOX", role: .inbox), in: [Account("reader@example.com")])
        #expect(!actions.read(Email(flags: [.seen], id: "1"), in: place).isUnread)
        #expect(actions.changes == 1)
    }

    //Expect: Know the mailbox that a search found an email in, and none for emails from several.
    @Test func holding() {
        let place: MailPlace = MailPlace(Mailbox("INBOX", role: .inbox, id: "i"), in: [])
        let trash: Mailbox = Mailbox("Trash", role: .trash, id: "t")
        var found: Email = Email()
        found.location = Email.Location(trash, path: "Trash")
        #expect(place.mailbox(of: found) == trash)
        #expect(place.holding([found, found]).mailbox == trash)
        #expect(place.holding([Email()]).mailbox.role == .inbox)
        #expect(place.holding([]).mailbox.role == .inbox)
        #expect(place.holding([Email(), found]).mailbox.role == nil)
    }

    //Expect: Sort emails by the account that they belong to.
    @Test func grouped() {
        let one: Account = Account("one@example.com")
        let two: Account = Account("two@example.com")
        let place: MailPlace = MailPlace(Mailbox("INBOX", role: .inbox), in: [one, two])
        var emails: [Email] = [Email(id: "1"), Email(id: "1"), Email(id: "2")]
        emails[0].accountID = two.id
        emails[1].accountID = one.id
        emails[2].accountID = two.id
        #expect(place.grouped(emails).map(\.account.id) == [one.id, two.id])
        #expect(place.grouped(emails).map(\.emails.count) == [1, 2])
        #expect(place.commonAccount(of: emails) == nil)
        #expect(place.commonAccount(of: [emails[0], emails[2]])?.id == two.id)
        #expect(MailPlace(Mailbox("Sent"), in: [one]).account(of: Email())?.id == one.id)
    }

    //Expect: Read a conversation to its end before the next one.
    @Test func conversations() async {
        let loader: MailboxLoader = MailboxLoader()
        await loader.load(MailboxSelection(accountID: UUID(), mailbox: Mailbox("INBOX", role: .inbox))) { _, _ in
            EmailPage(emails: [Email(threadID: ["a"], id: "1"), Email(threadID: ["b"], id: "2"), Email(threadID: ["a"], id: "3")])
        }
        let actions: MailActions = MailActions(loader)
        #expect(actions.emails.map(\.id) == ["1", "2", "3"])
        actions.isGrouped = true
        #expect(actions.emails.map(\.id) == ["1", "3", "2"])
        #expect(actions.email(1, after: actions.emails[0])?.id == "3")
        actions.move(["1"], to: .trash) {}
        #expect(actions.emails.map(\.id) == ["2", "3"])
    }
}
