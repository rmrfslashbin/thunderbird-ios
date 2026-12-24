// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation
import Security

/// Keeps the accounts' credentials in the keychain.
///
/// They can be read once the device was unlocked after a restart, so also while it's locked, to look for new mail. An
/// extension of the app can read them too if its entitlements name the app's own keychain group, where they are.
struct CredentialStore: Sendable {
    static let shared: CredentialStore = CredentialStore()

    /// - Parameters:
    ///   - service: What the entries are filed under.
    ///   - space: Where earlier versions kept credentials.
    init(service: String = "mail-account", space: URLProtectionSpace = .account) {
        self.service = service
        self.space = space
    }

    private let service: String
    private let space: URLProtectionSpace

    /// The credential of a user, wherever it is. One from an earlier version is moved here.
    func authorization(for user: String) -> Authorization? {
        let (password, status): (String?, OSStatus) = read(user)
        if let password { return Authorization(user: user, password: password) }
        guard let old: Authorization = URLCredentialStorage.shared.authorization(for: user, space: space) else { return nil }
        if status == errSecItemNotFound, write(old.password, for: user) {
            URLCredentialStorage.shared.deleteAuthorization(for: user, space: space)
        }
        return old
    }

    func set(_ authorization: Authorization) {
        if write(authorization.password, for: authorization.user) {
            URLCredentialStorage.shared.deleteAuthorization(for: authorization.user, space: space)
        } else {
            // Better there than nowhere. Without an entry here, that one is found.
            SecItemDelete(query(authorization.user) as CFDictionary)
            URLCredentialStorage.shared.deleteAuthorization(for: authorization.user, space: space)
            URLCredentialStorage.shared.set(authorization: authorization, space: space)
        }
    }

    func delete(_ user: String) {
        SecItemDelete(query(user) as CFDictionary)
        URLCredentialStorage.shared.deleteAuthorization(for: user, space: space)
    }

    private func query(_ user: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: user]
    }

    private func read(_ user: String) -> (password: String?, status: OSStatus) {
        var result: CFTypeRef?
        let status: OSStatus = SecItemCopyMatching(query(user).merging([kSecReturnData: true]) { $1 } as CFDictionary, &result)
        return ((result as? Data).flatMap { String(data: $0, encoding: .utf8) }, status)
    }

    // Whether it's there afterwards
    private func write(_ password: String, for user: String) -> Bool {
        let values: [CFString: Any] = [kSecValueData: Data(password.utf8), kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock]
        if SecItemUpdate(query(user) as CFDictionary, values as CFDictionary) == errSecItemNotFound {
            SecItemAdd(query(user).merging(values) { $1 } as CFDictionary, nil)
        }
        return read(user).password == password
    }
}
