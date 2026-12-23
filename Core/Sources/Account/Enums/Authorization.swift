// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation

/// Represents an authorization credential for a user, either basic authentication or OAuth.
public enum Authorization: CustomStringConvertible, Equatable, Sendable {
    /// Basic authorization with username and password.
    case basic(user: String, password: String)
    /// OAuth authorization with access and refresh tokens.
    case oauth(user: String, token: Token, refresh: Token)
    /// No authorization.
    case none

    /// The associated username for this authorization.
    public var user: String {
        switch self {
        case .basic(let user, _), .oauth(let user, _, _): user
        case .none: ""
        }
    }

    /// Formatted value for use in a URLRequest Authorization header.
    public var value: String {
        switch self {
        case .basic: "Basic \(password)"
        case .oauth: "Bearer \(password)"
        case .none: ""
        }
    }

    /// Encoded credential string for secure storage.
    public var password: String {
        switch self {
        case .basic(let user, let password):
            "\(user):\(password)".data(using: .utf8)!.base64EncodedString()
        case .oauth(_, let token, let refreshToken):
            "\(token.value):\(token.tokenExpiration?.timeIntervalSince1970, default: "0"):\(refreshToken.value)"
                .data(using: .utf8)!
                .base64EncodedString()
        case .none:
            ""
        }
    }

    /// Whether this authorization is considered expired.
    public var isExpired: Bool {
        switch self {
        case .basic(_, _): false
        case .oauth(_, let token, _): token.isExpired
        case .none: true
        }
    }

    /// The refresh token value, if present.
    public var refreshToken: String? {
        switch self {
        case .oauth(_, _, let refreshToken): refreshToken.value
        case .basic, .none: nil
        }
    }

    /// Initializes an OAuth authorization from a refresh-token exchange.
    ///
    /// Uses the response's refresh token when it has one, and `refreshToken` otherwise. A server that issues a new
    /// refresh token can revoke the old one, so "the client MUST discard the old refresh token and replace it with the
    /// new refresh token" ([RFC 6749, section 6](https://www.rfc-editor.org/rfc/rfc6749#section-6)).
    ///
    /// - Parameters:
    ///   - user: The username used for authorization.
    ///   - response: The token endpoint's response to the refresh request.
    ///   - refreshToken: The refresh token sent in the request.
    ///   - date: The time the response arrived, from which the access token's lifetime is counted.
    init(user: String, response: TokenResponse, refreshToken: String, date: Date = Date()) {
        self = .oauth(
            user: user,
            token: .bearer(response.accessToken, response.expiration(from: date)),
            refresh: .refresh(response.refreshToken ?? refreshToken)
        )
    }

    /// Initializes an Authorization from a username and password string, decoding as needed.
    ///
    /// - Parameters:
    ///   - user: The username used for authorization.
    ///   - password: The password used for authorization.
    init(user: String, password: String?) {
        guard !user.isEmpty,
            let data: Data = Data(base64Encoded: password ?? ""),
            let stored: String = String(data: data, encoding: .utf8)
        else {
            self = .none
            return
        }
        // Checked first, because a password can contain any character, the separator included
        if stored.hasPrefix("\(user):") {
            self = .basic(user: user, password: String(stored.dropFirst(user.count + 1)))
            return
        }
        let components: [String] = stored.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map { String($0) }
        if components.count == 3, let expiration: TimeInterval = TimeInterval(components[1]) {
            self = .oauth(user: user, token: .bearer(components[0], Date(timeIntervalSince1970: expiration)), refresh: .refresh(components[2]))
        } else if components.count > 1 {
            self = .basic(user: user, password: components.dropFirst().joined(separator: ":"))  // Stored for another user name
        } else {
            self = .none
        }
    }

    /// Required for `CustomStringConvertible` conformance.
    ///
    /// Leaves the credential out, because descriptions end up in logs.
    public var description: String {
        switch self {
        case .basic: "Basic"
        case .oauth: "Bearer"
        case .none: "None"
        }
    }
}
