// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation
import NewMail
import Security

/// Keeps the accounts' credentials in the keychain.
///
/// They can be read while the device is locked, and by an extension of the app; see ``Keychain``.
struct CredentialStore: Sendable {
    static let shared: CredentialStore = CredentialStore()

    /// - Parameters:
    ///   - keychain: Where they are.
    ///   - space: Where earlier versions kept credentials.
    init(keychain: Keychain = .credentials, space: URLProtectionSpace = .account) {
        self.keychain = keychain
        self.space = space
    }

    private let keychain: Keychain
    private let space: URLProtectionSpace

    /// The credential of a user, wherever it is. One from an earlier version is moved here.
    func authorization(for user: String) -> Authorization? {
        let (password, status): (String?, OSStatus) = keychain.read(user)
        if let password { return Authorization(user: user, password: password) }
        guard let old: Authorization = URLCredentialStorage.shared.authorization(for: user, space: space) else { return nil }
        if status == errSecItemNotFound, keychain.write(old.password, for: user) {
            URLCredentialStorage.shared.deleteAuthorization(for: user, space: space)
        }
        return old
    }

    func set(_ authorization: Authorization) {
        if keychain.write(authorization.password, for: authorization.user) {
            URLCredentialStorage.shared.deleteAuthorization(for: authorization.user, space: space)
        } else {
            // Better there than nowhere. Without an entry here, that one is found.
            keychain.delete(authorization.user)
            URLCredentialStorage.shared.deleteAuthorization(for: authorization.user, space: space)
            URLCredentialStorage.shared.set(authorization: authorization, space: space)
        }
    }

    func delete(_ user: String) {
        keychain.delete(user)
        URLCredentialStorage.shared.deleteAuthorization(for: user, space: space)
    }
}
