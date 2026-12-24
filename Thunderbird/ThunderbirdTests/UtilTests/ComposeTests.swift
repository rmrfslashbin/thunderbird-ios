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
