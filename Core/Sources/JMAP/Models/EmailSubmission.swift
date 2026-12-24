// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import EmailAddress
import Foundation

extension Email {
    /// Makes an email from an uploaded message: https://www.rfc-editor.org/rfc/rfc8621#section-4.8
    struct ImportMethod: Method {
        let blobID: String
        let mailboxID: String
        let keywords: [Keyword]

        // MARK: Method
        static let name: String = "Email/import"
        let accountID: String
        let id: UUID = UUID()

        var object: [Any] {
            let email: [String: Any] = [
                "blobId": blobID, "mailboxIds": [mailboxID: true], "keywords": Dictionary(uniqueKeysWithValues: keywords.map { ($0.rawValue, true) })
            ]
            return [Self.name, ["accountId": accountID, "emails": ["message": email]], id.uuidString]
        }
    }

    /// Changes or destroys emails: https://www.rfc-editor.org/rfc/rfc8621#section-4.6
    struct SetMethod: Method {
        var updates: [String: [String: Any]] = [:]
        var destroys: [String] = []

        // MARK: Method
        static let name: String = "Email/set"
        let accountID: String
        let id: UUID = UUID()

        var object: [Any] { [Self.name, ["accountId": accountID, "update": updates, "destroy": destroys], id.uuidString] }
    }
}

/// A person or address that emails can be sent as: https://www.rfc-editor.org/rfc/rfc8621#section-6
struct Identity: Decodable, Sendable {
    let id: String
    let name: String?
    let email: String

    struct GetMethod: Method {
        // MARK: Method
        static let name: String = "Identity/get"
        let accountID: String
        let id: UUID = UUID()

        var using: [Capability.Key] { [.core, .mail, .submission] }
        var object: [Any] { [Self.name, ["accountId": accountID, "ids": NSNull()], id.uuidString] }
    }

    /// Adds an identity: https://www.rfc-editor.org/rfc/rfc8621#section-6.3
    struct CreateMethod: Method {
        let address: EmailAddress

        // MARK: Method
        static let name: String = "Identity/set"
        let accountID: String
        let id: UUID = UUID()

        var using: [Capability.Key] { [.core, .mail, .submission] }
        var object: [Any] {
            [Self.name, ["accountId": accountID, "create": ["identity": ["email": address.value, "name": address.label ?? ""]]], id.uuidString]
        }
    }

    /// Whether `address` can be sent from. An identity can stand for a whole domain, as `*@example.com`.
    func covers(_ address: String) -> Bool {
        let (email, address): (String, String) = (email.lowercased(), address.lowercased())
        return email == address || email.hasPrefix("*@") && address.hasSuffix(email.dropFirst())
    }
}

/// Sends an email that is already on the server: https://www.rfc-editor.org/rfc/rfc8621#section-7
struct SubmissionMethod: Method {
    let emailID: String
    let identityID: String
    let sender: String
    let recipients: [String]
    /// Changes to the email once it's sent.
    let changes: [String: Any]

    // MARK: Method
    static let name: String = "EmailSubmission/set"
    let accountID: String
    let id: UUID = UUID()

    var using: [Capability.Key] { [.core, .mail, .submission] }
    var object: [Any] {
        let submission: [String: Any] = [
            "emailId": emailID, "identityId": identityID,
            "envelope": [
                "mailFrom": ["email": sender, "parameters": NSNull()], "rcptTo": recipients.map { ["email": $0, "parameters": NSNull()] }
            ]
        ]
        return [
            Self.name, ["accountId": accountID, "create": ["submission": submission], "onSuccessUpdateEmail": ["#submission": changes]], id.uuidString
        ]
    }
}
