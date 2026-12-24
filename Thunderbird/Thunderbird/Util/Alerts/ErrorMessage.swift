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
        case let error as SMTPError: error.text
        case let error as URLError: error.text
        #if os(iOS)
        case let error as NotificationSignIn.Failure where error == .closedBySystem: String(localized: "error_sign_in_closed")
        #endif
        case let error as FolderError: error.text
        case let error as MailRuleError: error.text
        case let error as TokenError: error.isTemporary ? String(localized: "error_offline") : String(localized: "error_sign_in_again")
        default: String(localized: "error_other \(localizedDescription)")
        }
    }
}

private extension MailRuleError {
    var text: String {
        switch self {
        case .unsupported: String(localized: "error_rules_unsupported")
        case .notIncluded(let name): String(localized: "error_rules_not_included \(name)")
        case .switchedOff: String(localized: "error_rules_off")
        case .changedElsewhere: String(localized: "error_rules_foreign")
        case .conflict: String(localized: "error_rules_conflict")
        }
    }
}

private extension FolderError {
    var text: String {
        switch self {
        case .exists(let name): String(localized: "error_folder_exists \(name)")
        case .separator(let character): String(localized: "error_folder_separator \(String(character))")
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
        case .smtp(let error): error.text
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
        case .deliveryUnknown: String(localized: "error_send_unknown")
        case .set(.forbiddenFrom), .set(.forbiddenToSend): String(localized: "error_send_forbidden")
        case .set(.overQuota): String(localized: "error_over_quota")
        case .set(.tooLarge), .set(.requestTooLarge): String(localized: "error_send_too_large")
        case .underlying(let error): error.message
        case .method, .request, .set: String(localized: "error_other \(description)")
        }
    }
}

private extension SMTPError {
    var text: String {
        switch self {
        case .cannotConnect(let host): String(localized: "error_cannot_connect \(host)")
        case .deliveryUnknown: String(localized: "error_send_unknown")
        case .emailRecipientNotFound: String(localized: "error_send_no_recipient")
        case .invalidAddress(let address): String(localized: "error_send_address \(address)")
        case .messageRefused(let reason), .senderRefused(let reason): String(localized: "error_send_refused \(reason)")
        case .messageTooLarge(let limit): String(localized: "error_send_too_large \(Int64(limit).formatted(.byteCount(style: .file)))")
        case .recipientsRefused(_, let reason) where reason.isEmpty: String(localized: "error_send_recipients")
        case .recipientsRefused(let recipients, let reason):
            String(localized: "error_send_recipients \(recipients.formatted(.list(type: .and))) \(reason)")
        case .remoteConnectionClosed: String(localized: "error_disconnected")
        case .signInNotSupported: String(localized: "error_send_sign_in_unsupported")
        case .signInRefused(let reason): String(localized: "error_send_sign_in \(reason)")
        case .startTLSNotSupported: String(localized: "error_starttls")
        case .timedOut: String(localized: "error_timed_out")
        case .untrustedConnection: String(localized: "error_untrusted")
        case .response, .responseNotDecoded, .serverProtocolMismatch: String(localized: "error_other \(description)")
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
