// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import Foundation

extension Error {
    /// What went wrong and what to do about it, in words for the person using the app.
    var message: String {
        switch self {
        case let error as AccountError: error.text
        case let error as IMAPError: error.text
        case let error as JMAPError: error.text
        case let error as URLError: error.text
        case let error as TokenError: error.isTemporary ? String(localized: "error_offline") : String(localized: "error_sign_in_again")
        default: String(localized: "error_other \(localizedDescription)")
        }
    }
}

private extension AccountError {
    var text: String {
        switch self {
        case .autoconfig(let error), .fileManager(let error): error.message
        case .authorization(let error): (error as? AccountError)?.text ?? error.message
        case .emailAddressNotFound: String(localized: "error_no_address")
        case .emailAddressNotSupported: String(localized: "error_provider_not_supported")
        case .imap(let error): error.text
        case .jmap(let error): error.text
        case .mime: String(localized: "error_unreadable_message")
        case .smtp(let error): String(localized: "error_other \("\(error)")")
        }
    }
}

private extension IMAPError {
    var text: String {
        switch self {
        case .authenticationCredentialNotFound: String(localized: "error_no_credential")
        case .authenticationFailed(let description, _):
            // The server's own words can hold the answer, such as that an app password is needed
            description.isEmpty ? String(localized: "error_sign_in") : String(localized: "error_sign_in \(description)")
        case .cannotConnect(let host): String(localized: "error_cannot_connect \(host)")
        case .capabilityNotSupported("STARTTLS"): String(localized: "error_starttls")
        case .notConnected, .serverDisconnected: String(localized: "error_disconnected")
        case .serverUnavailable: String(localized: "error_unavailable")
        case .timedOut: String(localized: "error_timed_out")
        case .untrustedConnection: String(localized: "error_untrusted")
        case .alreadyConnected, .authenticationEncodingFailed, .capabilityNotSupported, .commandFailed, .commandNotSupported, .underlying,
            .unexpectedResponse:
            String(localized: "error_other \(description)")
        }
    }
}

private extension JMAPError {
    var text: String {
        switch self {
        case .sessionNotFound: String(localized: "error_no_jmap")
        case .underlying(URLError.resourceUnavailable): String(localized: "error_no_message")
        case .underlying(let error): error.message
        case .method, .request, .set: String(localized: "error_other \(description)")
        }
    }
}

private extension URLError {
    var text: String {
        switch code {
        case .userAuthenticationRequired: String(localized: "error_sign_in")
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: String(localized: "error_offline")
        case .timedOut: String(localized: "error_timed_out")
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: String(localized: "error_cannot_connect \(failingURL?.host() ?? "")")
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
            .serverCertificateNotYetValid:
            String(localized: "error_untrusted")
        default: String(localized: "error_other \(localizedDescription)")
        }
    }
}
