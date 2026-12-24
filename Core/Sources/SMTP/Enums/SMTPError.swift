// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation
import NIOCore
import NIOPosix
import NIOSSL

/// ``SMTPClient`` throws `SMTPError`.
public enum SMTPError: Error, CustomStringConvertible, Equatable {
    /// No connection to the server could be made: the name wasn't found, or nothing answered at that address.
    case cannotConnect(host: String)
    /// The connection ended after the whole email was sent, before the server said whether it accepted it.
    case deliveryUnknown
    case emailRecipientNotFound
    case invalidAddress(String)
    case messageRefused(String)
    case messageTooLarge(limit: Int)
    /// The server turned down these addresses, so the email wasn't sent to anyone.
    case recipientsRefused([String], String)
    case remoteConnectionClosed
    case responseNotDecoded
    case response(String)
    case senderRefused(String)
    case serverProtocolMismatch
    /// The server offers no way to sign in that this client knows, or only offers one over a secure connection.
    case signInNotSupported
    case signInRefused(String)
    case startTLSNotSupported
    case timedOut
    /// TLS couldn't be set up, for example because the server's certificate isn't trusted or doesn't match its name.
    case untrustedConnection

    init(_ error: Error, host: String) {
        switch error {
        case let error as Self: self = error
        case is NIOConnectionError: self = .cannotConnect(host: host)
        case is NIOSSLError, is BoringSSLError, is NIOSSLExtraError: self = .untrustedConnection
        case is ChannelError, is IOError: self = .remoteConnectionClosed
        default: self = .response(error.localizedDescription)
        }
    }

    /// The case without details, which can hold addresses that don't belong in a log.
    var kind: String { Mirror(reflecting: self).children.first?.label ?? "\(self)" }

    // MARK: CustomStringConvertible
    public var description: String {
        switch self {
        case .cannotConnect(let host): "Cannot connect to \(host)"
        case .deliveryUnknown: "Delivery unknown"
        case .emailRecipientNotFound: "Email recipient not found"
        case .invalidAddress(let address): "Invalid address: \(address)"
        case .messageRefused(let reason): "Message refused: \(reason)"
        case .messageTooLarge(let limit): "Message larger than \(limit) bytes"
        case .recipientsRefused(let recipients, let reason): "Recipients refused: \(recipients.joined(separator: ", ")): \(reason)"
        case .remoteConnectionClosed: "Remote connection closed"
        case .responseNotDecoded: "Response not decoded"
        case .response(let string): "Response: \(string)"
        case .senderRefused(let reason): "Sender refused: \(reason)"
        case .serverProtocolMismatch: "Server protocol mismatch"
        case .signInNotSupported: "Sign-in not supported"
        case .signInRefused(let reason): "Sign-in refused: \(reason)"
        case .startTLSNotSupported: "STARTTLS not supported"
        case .timedOut: "Timed out"
        case .untrustedConnection: "Untrusted connection"
        }
    }
}
