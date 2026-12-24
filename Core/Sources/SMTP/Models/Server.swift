// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

/// An SMTP server to send through, with the credentials to sign in. ``SMTPClient`` connects to `Server`.
///
/// `description` is `hostname:port`, so logging a server doesn't reveal its credentials.
public struct Server: CustomStringConvertible, Equatable, Sendable {
    /// How the connection is secured.
    public let connectionSecurity: ConnectionSecurity
    public let hostname: String
    /// The user name for `AUTH LOGIN`, usually the email address.
    public let username: String
    /// The password for `AUTH LOGIN`. It's sent base64-encoded, which anyone can read unless the connection is
    /// encrypted.
    public let credential: Credential
    public let port: Int

    /// What to sign in with.
    public enum Credential: Equatable, Sendable {
        case password(String)
        /// An OAuth access token.
        case token(String)
    }

    public init(
        _ connectionSecurity: ConnectionSecurity = .startTLS,
        hostname: String,
        username: String,
        credential: Credential,
        port: Int = 587
    ) {
        self.connectionSecurity = connectionSecurity
        self.hostname = hostname
        self.username = username
        self.credential = credential
        self.port = port
    }

    public init(
        _ connectionSecurity: ConnectionSecurity = .startTLS,
        hostname: String,
        username: String,
        password: String,
        port: Int = 587
    ) {
        self.init(connectionSecurity, hostname: hostname, username: username, credential: .password(password), port: port)
    }

    // MARK: CustomStringConvertible
    public var description: String { "\(hostname):\(port)" }
}
