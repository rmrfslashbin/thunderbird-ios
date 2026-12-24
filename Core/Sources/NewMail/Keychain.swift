// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation
import Security

/// Text in the keychain, one entry for each user of a service.
///
/// It can be read once the device was unlocked after a restart, so also while it's locked, to look for new mail. An
/// extension of the app can read it too if its entitlements name the app's own keychain group, where it is.
public struct Keychain: Sendable {
    /// - Parameter service: What the entries are filed under.
    public init(service: String) {
        self.service = service
    }

    private let service: String

    private func query(_ user: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: user]
    }

    /// The text, and whether the keychain could be asked. `errSecItemNotFound` means that there is none.
    public func read(_ user: String) -> (text: String?, status: OSStatus) {
        var result: CFTypeRef?
        let status: OSStatus = SecItemCopyMatching(query(user).merging([kSecReturnData: true]) { $1 } as CFDictionary, &result)
        return ((result as? Data).flatMap { String(data: $0, encoding: .utf8) }, status)
    }

    /// - Returns: Whether it's there afterwards.
    @discardableResult public func write(_ text: String, for user: String) -> Bool {
        let values: [CFString: Any] = [kSecValueData: Data(text.utf8), kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock]
        if SecItemUpdate(query(user) as CFDictionary, values as CFDictionary) == errSecItemNotFound {
            SecItemAdd(query(user).merging(values) { $1 } as CFDictionary, nil)
        }
        return read(user).text == text
    }

    public func delete(_ user: String) {
        SecItemDelete(query(user) as CFDictionary)
    }
}

extension Keychain {
    /// The accounts' credentials, filed under their email addresses.
    public static let credentials: Self = Self(service: "mail-account")
}
