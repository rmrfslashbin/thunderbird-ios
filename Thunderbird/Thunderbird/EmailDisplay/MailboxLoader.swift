// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI

/// Loads one mailbox at a time and says what the list should show for it.
///
/// `EmailListView` renders ``content``, so an empty mailbox, a load in progress and a failed load are always told apart.
@MainActor
@Observable
final class MailboxLoader {
    /// What there is to show for the current mailbox.
    enum Content {
        /// Nothing has arrived yet.
        case loading
        /// The mailbox was read and holds no emails.
        case empty
        /// The mailbox couldn't be read, and there is nothing older to show.
        case failed(Error)
        /// The mailbox's emails, newest first.
        case emails([Email])
    }

    /// Which of the mailbox's emails to show.
    struct Search: Equatable {
        /// Words that have to be in them.
        var text: String = ""
        var filter: EmailFilter = .all
        /// Whether to look in the other mailboxes too.
        var isEverywhere: Bool = false

        /// The text, if there is any.
        var words: String? { text.isEmpty ? nil : text }

        /// Whether it finds the whole mailbox.
        var isEmpty: Bool { text.isEmpty && filter == .all }
    }

    /// A failed refresh of a mailbox whose emails are still shown. Presented above the list; the emails stay.
    private(set) var refreshError: Error?
    /// Why older emails couldn't be loaded. Presented at the end of the list.
    private(set) var olderError: Error?
    /// When the list was last read from the server.
    private(set) var refreshed: Date?

    private struct Listing {
        var content: Content = .loading
        var hasOlder: Bool = false
        var state: String?

        init() {}

        init(_ page: EmailPage) {
            content = page.emails.isEmpty && !page.hasOlder ? .empty : .emails(page.emails)
            hasOlder = page.hasOlder
            state = page.state
        }

        // What is shown, if there is anything
        var page: EmailPage? {
            switch content {
            case .loading, .failed: nil
            case .empty: EmailPage(state: state)
            case .emails(let emails): EmailPage(emails: emails, hasOlder: hasOlder, state: state)
            }
        }
    }

    /// - Parameter cache: Where to keep the lists between launches, if anywhere.
    init(cache: MailCache? = nil) {
        self.cache = cache
    }

    private let cache: MailCache?
    private var saving: Task<Void, Never>?

    private var mailbox: Listing = Listing()
    private var results: Listing?  // While searching
    private var shown: MailboxSelection?
    private var search: Search = Search()
    private var isLoadingOlder: Bool = false

    private var listing: Listing {
        get { results ?? mailbox }
        set {
            if results == nil {
                mailbox = newValue
            } else {
                results = newValue
            }
        }
    }

    var content: Content { listing.content }
    /// Whether the mailbox has emails after the last one shown.
    var hasOlder: Bool { listing.hasOlder }

    /// Change emails that are shown.
    func update(_ ids: Set<Email.ID>, _ change: (inout Email) -> Void) {
        func update(_ listing: inout Listing) {
            guard case .emails(var emails) = listing.content else { return }
            for index in emails.indices where ids.contains(emails[index].id) {
                change(&emails[index])
            }
            listing.content = .emails(emails)
        }
        update(&mailbox)
        if results != nil { update(&results!) }
        save()
    }

    /// Take emails out of the list, because they aren't in the mailbox anymore.
    func remove(_ ids: Set<Email.ID>) {
        func remove(_ listing: inout Listing) {
            guard case .emails(let emails) = listing.content else { return }
            let rest: [Email] = emails.filter { !ids.contains($0.id) }
            listing.content = rest.isEmpty && !listing.hasOlder ? .empty : .emails(rest)
        }
        remove(&mailbox)
        if results != nil { remove(&results!) }
        save()
    }

    /// Load a mailbox, or search it, replacing whatever another mailbox had shown.
    ///
    /// Loads can overlap. One that finishes after something else was asked for is dropped, its error included.
    ///
    /// - Parameters:
    ///   - selection: The mailbox to show.
    ///   - search: What to search for; empty to show the whole mailbox.
    ///   - fetch: Returns the newest emails, at most the given number, or `nil` if nothing changed since the page that is
    ///     shown.
    func load(_ selection: MailboxSelection, search: Search = Search(), fetch: (Int, EmailPage?) async throws -> EmailPage?) async {
        if shown != selection {
            shown = selection
            mailbox = Listing()  // Never show, or open, the previous mailbox's emails under the new one's name
            results = nil
            refreshError = nil
            refreshed = nil
        }
        if search.isEmpty {
            results = nil
        } else if search != self.search || results == nil {
            results = Listing()
        }
        self.search = search
        olderError = nil
        if case .failed = content {
            listing.content = .loading
        }
        if search.isEmpty, case .loading = content, let page: EmailPage = await cache?.page(of: selection.mailbox, in: selection.accountID) {
            guard shown == selection, self.search == search else { return }
            if case .loading = content { listing = Listing(page) }
        }
        do {
            // Read again as many as are shown, so that changes in all of them are noticed
            let page: EmailPage? = try await fetch(min(max(emails.count, Account.visibleLimit), Account.refreshLimit), listing.page)
            guard shown == selection, self.search == search else { return }
            if let page { show(page) }
            refreshError = page?.problem.map { AccountError($0) ?? $0 }
            refreshed = .now
        } catch is CancellationError {
            // The view went away or the refresh was abandoned: nothing to report
        } catch {
            guard shown == selection, self.search == search, !Task.isCancelled else { return }
            let error: Error = AccountError(error) ?? error
            if case .failed = content {
                listing.content = .failed(error)
            } else if case .loading = content {
                listing.content = .failed(error)
            } else {
                refreshError = error
            }
        }
    }

    /// Add the emails after the last one shown.
    ///
    /// - Parameter fetch: Returns the emails after the given one.
    func loadOlder(fetch: (Email) async throws -> EmailPage) async {
        guard hasOlder, !isLoadingOlder, let last: Email = emails.last else { return }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        olderError = nil
        do {
            let page: EmailPage = try await fetch(last)
            guard emails.last?.id == last.id else { return }  // Something else is shown by now
            let known: Set<Email.ID> = Set(emails.map(\.id))
            listing.content = .emails(emails + page.emails.filter { !known.contains($0.id) })
            listing.hasOlder = page.hasOlder && !page.emails.isEmpty
            save()
        } catch {
            guard emails.last?.id == last.id, !Task.isCancelled else { return }
            olderError = AccountError(error) ?? error
        }
    }

    private var emails: [Email] {
        guard case .emails(let emails) = content else { return [] }
        return emails
    }

    private func show(_ page: EmailPage) {
        var page: EmailPage = page
        // More were shown than were read. Keep the rest if they follow on from these, so the list doesn't jump.
        if page.hasOlder, let last: Email = page.emails.last, let index: Int = emails.firstIndex(where: { $0.id == last.id }), index + 1 < emails.count {
            let known: Set<Email.ID> = Set(page.emails.map(\.id))
            page.emails += emails[(index + 1)...].filter { !known.contains($0.id) }
            page.hasOlder = hasOlder
        }
        listing = Listing(page)
        save()
    }

    private func save() {
        guard let cache, let shown, let page: EmailPage = mailbox.page else { return }
        saving = Task { [saving] in
            await saving?.value  // In order
            await cache.save(page, of: shown.mailbox, in: shown.accountID)
        }
    }
}
