// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import SMTP
import Testing

struct SMTPClientTests {
    // An email with no To, Cc or Bcc recipients used to return as if it had been sent (#640). The server host doesn't
    // exist, so the test can't pass by connecting; it passes only if the client refuses before connecting.
    @Test func send_throwsRecipientNotFound_whenEmailHasNoRecipients() async {
        let client: SMTPClient = SMTPClient(Server(hostname: "smtp.invalid", username: "user", password: "pass"), logger: nil)
        await #expect(throws: SMTPError.emailRecipientNotFound) {
            try await client.send(Email(sender: "sender@example.com"))
        }
    }
}
