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

    private func page(_ range: ClosedRange<Int>, hasOlder: Bool = true) -> EmailPage {
        EmailPage(emails: range.map { Email(subject: "\($0)", id: "\($0)") }, hasOlder: hasOlder)
    }

    //Expect: Add older emails once each, until there are no more.
    @Test func loadOlder() async {
        let loader = MailboxLoader()
        await loader.load(inbox) { _, _ in page(1...3) }
        #expect(loader.hasOlder)
        await loader.loadOlder { last in
            #expect(last.id == "3")
            return page(3...5, hasOlder: false)
        }
        #expect(subjects(loader) == ["1", "2", "3", "4", "5"])
        #expect(!loader.hasOlder)
        await loader.loadOlder { _ in
            Issue.record("Loaded more than there is")
            return EmailPage()
        }
    }

    //Expect: Keep the emails, and offer to try again.
    @Test func loadOlder_keepsEmails_whenItFails() async {
        let loader = MailboxLoader()
        await loader.load(inbox) { _, _ in page(1...3) }
        await loader.loadOlder { _ in throw Failure() }
        #expect(subjects(loader) == ["1", "2", "3"])
        #expect(loader.olderError is Failure)
        #expect(loader.hasOlder)
    }

    //Expect: Read all emails in the list again, but no more than the limit, and keep those after it.
    @Test func load_refreshesWholeList() async {
        let loader = MailboxLoader()
        await loader.load(inbox) { limit, _ in
            #expect(limit == Account.visibleLimit)
            return page(1...150)
        }
        await loader.load(inbox) { limit, _ in
            #expect(limit == 150)
            return page(1...150)
        }
        await loader.loadOlder { _ in page(151...300, hasOlder: false) }
        await loader.load(inbox) { limit, _ in
            #expect(limit == Account.refreshLimit)
            return page(2...201)
        }
        #expect(subjects(loader)?.count == 299)
        #expect(!loader.hasOlder)
    }

    //Expect: Show results, then the mailbox again as it was, and drop results that come too late.
    @Test func search() async {
        let loader = MailboxLoader()
        await loader.load(inbox) { _, _ in page(1...3) }
        await loader.load(inbox, search: MailboxLoader.Search(text: "a")) { _, _ in page(2...2, hasOlder: false) }
        #expect(subjects(loader) == ["2"])
        await loader.load(inbox, search: MailboxLoader.Search(text: "b")) { _, _ in
            await loader.load(inbox) { _, _ in throw CancellationError() }
            return page(3...3)
        }
        #expect(subjects(loader) == ["1", "2", "3"])
    }

    //Expect: Not call the mailbox empty when there are older emails.
    @Test func remove() async {
        let loader = MailboxLoader()
        await loader.load(inbox) { _, _ in page(1...2) }
        loader.remove(["1", "2"])
        #expect(subjects(loader) == [])
        await loader.load(inbox) { _, _ in page(1...2, hasOlder: false) }
        loader.remove(["1", "2"])
        #expect(subjects(loader) == nil)
    }

    //Expect: Show the saved list at once, also when the server can't be reached, and save changes to it.
    @Test func load_showsSavedEmails() async throws {
        let url: URL = .temporaryDirectory.appending(path: "MailboxLoaderTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: url) }
        let cache = MailCache(url)
        await cache.save(page(1...3), of: inbox.mailbox, in: inbox.accountID)
        let loader = MailboxLoader(cache: cache)
        await loader.load(inbox) { _, shown in
            #expect(shown?.emails.count == 3)
            #expect(subjects(loader) == ["1", "2", "3"])
            throw Failure()
        }
        #expect(subjects(loader) == ["1", "2", "3"])
        #expect(loader.refreshError is Failure)
        loader.remove(["2"])
        for _ in 0..<100 where await cache.page(of: inbox.mailbox, in: inbox.accountID)?.emails.count != 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await cache.page(of: inbox.mailbox, in: inbox.accountID)?.emails.map(\.id) == ["1", "3"])
        await loader.load(inbox) { _, _ in nil }  // Nothing changed
        #expect(subjects(loader) == ["1", "3"])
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

    //Expect: Keep the whole mailbox while a filter shows some of it, and never save only those.
    @Test func filter() async {
        let loader = MailboxLoader()
        await loader.load(inbox) { [Email(subject: "One"), Email(subject: "Two")] }
        await loader.load(inbox, search: MailboxLoader.Search(filter: .unread)) { _, page in
            #expect(page == nil)  // The whole mailbox says nothing about the filtered one
            return EmailPage(emails: [Email(subject: "Two")])
        }
        #expect(subjects(loader) == ["Two"])
        await loader.load(inbox) { _, _ in nil }
        #expect(subjects(loader) == ["One", "Two"])
    }
}

extension MailboxLoader {
    func load(_ selection: MailboxSelection, fetch: () async throws -> [Email]) async {
        await load(selection) { _, _ in EmailPage(emails: try await fetch()) }
    }
}
