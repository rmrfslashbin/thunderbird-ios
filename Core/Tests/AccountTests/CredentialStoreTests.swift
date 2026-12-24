// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import Account
import Foundation
import NewMail
import Testing

@Suite(.serialized) struct CredentialStoreTests {
    private let space: URLProtectionSpace = URLProtectionSpace(host: "credential-store.test", port: 0, protocol: nil, realm: nil, authenticationMethod: nil)
    private let user: String = "store-test@example.com"
    private var store: CredentialStore { CredentialStore(keychain: Keychain(service: "mail-account-test"), space: space) }

    //Expect: Keep one credential for each user, until it's deleted.
    @Test func set() {
        store.delete(user)
        #expect(store.authorization(for: user) == nil)
        store.set(.basic(user: user, password: "one"))
        store.set(.basic(user: user, password: "twö"))
        #expect(store.authorization(for: user) == .basic(user: user, password: "twö"))
        #expect(store.authorization(for: "other@example.com") == nil)
        #expect(URLCredentialStorage.shared.authorization(for: user, space: space) == nil)
        store.delete(user)
        #expect(store.authorization(for: user) == nil)
    }

    //Expect: Find the credential of an earlier version, and move it.
    @Test func authorization_moves() {
        store.delete(user)
        URLCredentialStorage.shared.set(authorization: .basic(user: user, password: "old"), space: space)
        #expect(store.authorization(for: user) == .basic(user: user, password: "old"))
        #expect(URLCredentialStorage.shared.authorization(for: user, space: space) == nil)
        #expect(store.authorization(for: user) == .basic(user: user, password: "old"))
        store.delete(user)
    }
}
