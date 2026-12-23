// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import Foundation
import Testing
@testable import Thunderbird

@MainActor @Suite("Account setup tests") struct AccountSetupTests {
    @Test func port_followsSecurity_unlessChosen() {
        var server: Server = .standard(.imap)
        #expect(server.port == 993 && server.connectionSecurity == .tls)
        server.setConnectionSecurity(.startTLS)
        #expect(server.port == 143)
        server.port = 1143
        server.setConnectionSecurity(.tls)
        #expect(server.port == 1143)
        var outgoing: Server = .standard(.smtp)
        #expect(outgoing.port == 587 && outgoing.connectionSecurity == .startTLS)
        outgoing.setConnectionSecurity(.tls)
        #expect(outgoing.port == 465)
    }

    @Test func account_isComplete_onlyWithEverythingNeeded() {
        var account: Account = Account("pat@example.com")
        #expect(!account.isComplete(password: "x"))
        account.servers = [.standard(.imap), .standard(.smtp)]
        #expect(!account.isComplete(password: "x"))
        account.servers[0].hostname = "imap.example.com"
        #expect(account.isComplete(password: "x"))  // Outgoing server left empty
        #expect(!account.isComplete(password: ""))
        account.servers[1].hostname = "smtp.example.com"
        account.servers[1].port = 70000
        #expect(!account.isComplete(password: "x"))
        account.servers[1].port = 587
        #expect(account.isComplete(password: "x"))
        account.identities = ["pat"]
        #expect(!account.isComplete(password: "x"))
    }

    // Every error must have its text; a missing one would show its key
    @Test(
        arguments: [
            IMAPError.authenticationFailed(""), IMAPError.authenticationFailed("Application-specific password required"), IMAPError.cannotConnect(host: "x.test"),
            IMAPError.capabilityNotSupported("STARTTLS"), IMAPError.serverDisconnected, IMAPError.serverUnavailable(""), IMAPError.timedOut(seconds: 1),
            IMAPError.untrustedConnection(""), IMAPError.commandFailed("x"), IMAPError.authenticationCredentialNotFound, AccountError.emailAddressNotFound,
            AccountError.emailAddressNotSupported, AccountError.autoconfig(URLError(.notConnectedToInternet)), AccountError.mime(.characterSetNotFound),
            TokenError.httpStatus(400), JMAPError.underlying(URLError(.cannotFindHost)), URLError(.badURL)
        ] as [any Error])
    func message_isPlainText(_ error: any Error) {
        #expect(!error.message.contains("error_"))
        #expect(error.message.contains(" "))
    }

    @Test func message_includesServersReason() {
        let error: AccountError = .imap(.authenticationFailed("Application-specific password required"))
        #expect(error.message.contains("“Application-specific password required”"))
    }
}
