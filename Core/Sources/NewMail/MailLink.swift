// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation

/// A link to mail in this app, as a notification carries it.
///
/// It names an account the way the mail server does, because whoever sends the notification doesn't know this device's
/// accounts.
public enum MailLink: Equatable, Sendable {
    /// One message.
    case message(id: String, accountID: String)
    /// An account's inbox.
    case inbox(accountID: String)

    public static let scheme: String = "underveil-mail"
    /// The kind of notification that is about one message, which has buttons.
    public static let messageCategory: String = "message"

    /// - Returns: `nil` if the link leads nowhere in particular.
    public init?(_ url: URL) {
        guard url.scheme == Self.scheme, let components: URLComponents = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        // Split first, because an id can contain an encoded slash
        let ids: [String] = components.percentEncodedPath.split(separator: "/").compactMap { $0.removingPercentEncoding }
        switch (components.host, ids.count) {
        case ("message", 2): self = .message(id: ids[1], accountID: ids[0])
        case ("inbox", 1): self = .inbox(accountID: ids[0])
        default: return nil
        }
    }

    /// The link as a URL, which ``init(_:)`` reads.
    public var url: URL {
        func encoded(_ id: String) -> String { id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id }
        return switch self {
        case .message(let id, let accountID): URL(string: "\(Self.scheme)://message/\(encoded(accountID))/\(encoded(id))")!
        case .inbox(let accountID): URL(string: "\(Self.scheme)://inbox/\(encoded(accountID))")!
        }
    }

    /// The server's id of the account.
    public var accountID: String {
        switch self {
        case .message(_, let accountID), .inbox(let accountID): accountID
        }
    }

    /// The server's id of the message, if the link names one.
    public var messageID: String? {
        guard case .message(let id, _) = self else { return nil }
        return id
    }
}

extension MailLink {
    /// The link in a notification, if it has one.
    public init?(notification userInfo: [AnyHashable: Any]) {
        guard let url: URL = (userInfo["deep_link"] as? String).flatMap({ URL(string: $0) }) else { return nil }
        self.init(url)
    }
}
