// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import EmailAddress
import Foundation
import OSLog

/// Sends email through a provider's server: https://www.rfc-editor.org/rfc/rfc6409
public struct SMTPClient: Sendable {
    public let server: Server

    public init(
        _ server: Server,
        logger: Logger? = Logger(subsystem: "net.thunderbird", category: "SMTP")
    ) {
        self.server = server
        self.logger = logger
    }

    /// Sends an email to all its recipients in one delivery.
    ///
    /// - Throws: ``SMTPError``. Unless it is ``SMTPError/deliveryUnknown``, nobody received the email.
    public func send(_ email: Email) async throws {
        do {
            // Before connecting, so that a mistake in the email shows at once
            let recipients: [String] = try email.envelopeRecipients
            guard !recipients.isEmpty else {
                throw SMTPError.emailRecipientNotFound
            }
            let sender: String = try email.sender.envelopeAddress
            let message: Data = try email.message()
            logger?.info("Sending through \(server)…")
            let session: SMTPSession = try await .start(server)
            do {
                try await session.deliver(message, from: sender, to: recipients)
            } catch {
                session.close()
                throw error
            }
            logger?.info("Sent")
            await session.quit()
        } catch {
            let error: SMTPError = SMTPError(error, host: server.hostname)
            logger?.error("Sending failed: \(error.kind)")
            throw error
        }
    }

    /// Signs in and out again, to check the settings.
    public func verify() async throws {
        do {
            let session: SMTPSession = try await .start(server)
            await session.quit()
        } catch {
            throw SMTPError(error, host: server.hostname)
        }
    }

    private let logger: Logger?
}
