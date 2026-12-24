// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import Foundation
import Testing
@testable import Thunderbird

struct ComposeTests {
    //Expect: Find each address, with names that have commas in them.
    @Test(arguments: [
        ("ann@example.com", ["ann@example.com"]), ("ann@example.com, bob@example.com;", ["ann@example.com", "bob@example.com"]),
        ("\"Lee, Bob\" <bob@example.com>, Ann <ann@example.com>", ["Lee, Bob <bob@example.com>", "Ann <ann@example.com>"]), ("bo", ["bo"]), (" , ", []), ("", [])
    ]) func list(_ text: String, _ expected: [String]) {
        #expect(EmailAddress.list(text).map(\.description) == expected)
    }

    //Expect: Bring back a message, but not one that was sent, even if a save comes late.
    @Test func unfinishedMessage() async {
        let url: URL = .temporaryDirectory.appending(path: "\(UUID()).json")
        let store: UnfinishedMessage = UnfinishedMessage(url)
        var message: OutgoingMessage = OutgoingMessage(from: Account("me@example.com"))
        message.plainText = "Hi"
        #expect(await store.load() == nil)
        await store.save(message, isSending: true)
        #expect(await store.load()?.message == message)
        #expect(await store.load()?.isSending == true)
        await store.remove(message.id)
        await store.save(message)
        #expect(await store.load() == nil)
    }

    private func outgoing(_ text: String = "Hi") -> OutgoingMessage {
        var message: OutgoingMessage = OutgoingMessage(from: Account("me@example.com"))
        message.plainText = text
        return message
    }

    private actor Sent {
        private(set) var count: Int = 0
        func add() { count += 1 }
    }

    private var folder: URL { .temporaryDirectory.appending(path: "Outgoing-\(UUID())") }

    //Expect: Send nothing when it's undone, and bring the message back to be written on.
    @Test @MainActor func outbox_undo() async throws {
        let sent: Sent = Sent()
        let outbox: Outbox = Outbox(folder)
        let unfinished: UnfinishedMessage = UnfinishedMessage(.temporaryDirectory.appending(path: "\(UUID()).json"))
        let message: OutgoingMessage = outgoing()
        await unfinished.remove(message.id)  // As when it was handed over to be sent
        await outbox.send(message, after: .milliseconds(100)) {
            await sent.add()
            return nil
        }
        outbox.undo()
        try await Task.sleep(for: .milliseconds(300))
        #expect(await sent.count == 0)
        #expect(!outbox.isBusy)
        #expect(await outbox.takeReturned(keepingIn: unfinished)?.message == message)
        #expect(await unfinished.load()?.message == message)
        #expect(outbox.saved().isEmpty)
    }

    //Expect: Send once after the delay, or as soon as another message follows.
    @Test @MainActor func outbox_sends() async throws {
        let sent: Sent = Sent()
        let outbox: Outbox = Outbox(folder)
        for _ in 0..<2 {
            await outbox.send(outgoing(), after: .milliseconds(100)) {
                await sent.add()
                return nil
            }
        }
        for _ in 0..<100 where outbox.isBusy { try await Task.sleep(for: .milliseconds(50)) }
        #expect(await sent.count == 2)
        #expect(outbox.changes == 2)
        #expect(outbox.returned.isEmpty && outbox.saved().isEmpty)
    }

    //Expect: Bring back a message that couldn't be sent, with the reason.
    @Test @MainActor func outbox_fails() async {
        let outbox: Outbox = Outbox(folder)
        await outbox.send(outgoing(), after: .seconds(60)) { throw SMTPError.timedOut }
        await outbox.commitNow()?.value
        #expect(outbox.returned.count == 1)
        #expect(outbox.returned.first?.problem != nil)
        #expect(outbox.saved().count == 1)  // Until someone sees it
    }

    //Expect: Keep a message that was waiting when the app was closed, and not claim that it may have been sent.
    @Test @MainActor func outbox_restores() async {
        let folder: URL = folder
        let message: OutgoingMessage = outgoing()
        let before: Outbox = Outbox(folder)
        await before.send(message, after: .seconds(60)) { nil }
        let after: Outbox = Outbox(folder)
        after.restore(after.saved())
        #expect(after.returned.map(\.message) == [message])
        #expect(after.returned.first?.problem == nil)
        before.undo()
    }

    //Expect: Find people by the start of any part of their name or address.
    @Test(arguments: [
        ("l", ["bob@example.com", "zoe@lee.example"]), ("bob le", ["bob@example.com"]), ("zoe@", ["zoe@lee.example"]), ("jose", ["jg@example.com"]),
        ("ob", []), (" ", []), ("ann", [])
    ]) @MainActor func suggestions(_ text: String, _ expected: [String]) {
        let book: AddressBook = AddressBook([
            EmailAddress("bob@example.com", label: "Lee, Bob"), "BOB@example.com", "zoe@lee.example", EmailAddress("jg@example.com", label: "José García"), "ann@example.com"
        ])
        #expect(book.suggestions(for: text, excluding: ["Ann@example.com"]).map(\.value) == expected)
    }
}
