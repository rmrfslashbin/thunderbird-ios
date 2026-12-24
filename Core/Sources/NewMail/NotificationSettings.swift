// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation

/// What the app's notification extension needs to know, which can't read the app's files.
///
/// Kept in the keychain that both share. It holds no passwords; those have their own entries there.
public struct NotificationSettings: Codable, Equatable, Sendable {
    /// An account of the app.
    public struct Account: Codable, Equatable, Sendable {
        /// The address that the account's credential is filed under.
        public let user: String
        /// Where to ask for its mail over JMAP; `nil` if it doesn't use that.
        public let host: String?
        public let port: Int
        /// The unread emails in the inbox when the app last counted them.
        public let unread: Int?

        public init(user: String, host: String?, port: Int = 443, unread: Int? = nil) {
            self.user = user
            self.host = host
            self.port = port
            self.unread = unread
        }
    }

    public let accounts: [Account]
    /// Whether a notification says who wrote and about what.
    public let showsContent: Bool
    /// Whether the app's icon shows the number of unread emails.
    public let showsBadge: Bool

    public init(accounts: [Account], showsContent: Bool, showsBadge: Bool) {
        self.accounts = accounts
        self.showsContent = showsContent
        self.showsBadge = showsBadge
    }

    private static let keychain: Keychain = Keychain(service: "mail-notifications")
    private static let key: String = "settings"

    /// What the app saved last; `nil` while notifications are off.
    public static var saved: Self? {
        keychain.read(key).text.flatMap { try? JSONDecoder().decode(Self.self, from: Data($0.utf8)) }
    }

    public func save() {
        guard self != Self.saved, let data: Data = try? JSONEncoder().encode(self) else { return }
        Self.keychain.write(String(decoding: data, as: UTF8.self), for: Self.key)
    }

    public static func delete() {
        keychain.delete(key)
    }
}
