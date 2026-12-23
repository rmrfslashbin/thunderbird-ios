// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import Foundation
import Testing
@testable import Thunderbird

@MainActor @Suite("Mailbox loader tests") struct MailboxLoaderTests {
    private struct Failure: Error {}

    private let inbox = MailboxSelection(accountID: UUID(), mailbox: Mailbox("INBOX", role: .inbox))
    private let sent = MailboxSelection(accountID: UUID(), mailbox: Mailbox("Sent", role: .sent))

    private func subjects(_ loader: MailboxLoader) -> [String?]? {
        guard case .emails(let emails) = loader.content else { return nil }
        return emails.map(\.subject)
    }

    @Test func content_isLoading_beforeAnythingLoads() {
        guard case .loading = MailboxLoader().content else {
            Issue.record("Expected loading")
            return
        }
    }

    @Test func content_isEmpty_whenMailboxHasNoEmails() async {
        let loader = MailboxLoader()
        await loader.load(inbox) { [] }
        guard case .empty = loader.content else {
            Issue.record("Expected empty, got \(loader.content)")
            return
        }
    }

    @Test func content_isFailed_whenFirstLoadFails() async {
        let loader = MailboxLoader()
        await loader.load(inbox) { throw Failure() }
        guard case .failed(let error) = loader.content else {
            Issue.record("Expected failure, got \(loader.content)")
            return
        }
        #expect(error is Failure)
        #expect(loader.refreshError == nil)  // Shown in place, not in an alert as well
    }

    @Test func content_isEmails_whenRetrySucceeds() async {
        let loader = MailboxLoader()
        await loader.load(inbox) { throw Failure() }
        await loader.load(inbox) { [Email(subject: "One")] }
        #expect(subjects(loader) == ["One"])
    }

    @Test func content_keepsEmails_whenRefreshFails() async {
        let loader = MailboxLoader()
        await loader.load(inbox) { [Email(subject: "One")] }
        await loader.load(inbox) { throw Failure() }
        #expect(subjects(loader) == ["One"])
        #expect(loader.refreshError is Failure)
    }

    @Test func content_dropsPreviousEmails_whenAnotherMailboxFails() async {
        let loader = MailboxLoader()
        await loader.load(inbox) { [Email(subject: "One")] }
        await loader.load(sent) { throw Failure() }
        #expect(subjects(loader) == nil)
    }

    @Test func content_ignoresSlowLoad_whenAnotherMailboxWasChosen() async {
        let loader = MailboxLoader()
        await loader.load(inbox) {
            await loader.load(sent) { [Email(subject: "Sent")] }  // Finishes while the inbox is still loading
            return [Email(subject: "Inbox")]
        }
        #expect(subjects(loader) == ["Sent"])
    }

    @Test func content_isUnchanged_whenLoadIsCancelled() async {
        let loader = MailboxLoader()
        await loader.load(inbox) { [Email(subject: "One")] }
        await loader.load(inbox) { throw CancellationError() }
        #expect(subjects(loader) == ["One"])
        #expect(loader.refreshError == nil)
    }

    @Test(arguments: [
        (Email(from: [EmailAddress("ann@example.com", label: "Ann")]), "Ann"),
        (Email(from: [EmailAddress("ann@example.com")]), "ann@example.com"),
        (Email(sender: [EmailAddress("list@example.com")]), "list@example.com"),
        (Email(), "")
    ]) func senderName(_ email: Email, _ expected: String) {
        #expect(email.senderName == expected)
    }

    @Test(arguments: [
        (Mailbox("INBOX", role: .inbox), "Inbox"),
        (Mailbox("Projects/Alpha", pathSeparator: "/"), "Alpha"),
        (Mailbox("AC/DC"), "AC/DC")
    ]) func displayName(_ mailbox: Mailbox, _ expected: String) {
        #expect(mailbox.displayName == expected)
    }

    @Test(arguments: [("  One\r\n\ttwo  ", "One two"), (" \n ", nil), (nil, nil)] as [(String?, String?)])
    func previewText(_ preview: String?, _ expected: String?) {
        #expect(Email(preview: preview).previewText == expected)
    }
}
