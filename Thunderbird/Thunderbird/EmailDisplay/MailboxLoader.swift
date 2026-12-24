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

    private(set) var content: Content = .loading
    /// A failed refresh of a mailbox whose emails are still shown. Presented as an alert; the emails stay.
    var refreshError: Error?

    private var shown: MailboxSelection?

    /// Change an email that is shown.
    func update(_ id: Email.ID, _ change: (inout Email) -> Void) {
        guard case .emails(var emails) = content, let index: Int = emails.firstIndex(where: { $0.id == id }) else { return }
        change(&emails[index])
        content = .emails(emails)
    }

    /// Take emails out of the list, because they aren't in the mailbox anymore.
    func remove(_ ids: Set<Email.ID>) {
        guard case .emails(let emails) = content else { return }
        let rest: [Email] = emails.filter { !ids.contains($0.id) }
        content = rest.isEmpty ? .empty : .emails(rest)
    }

    /// Load a mailbox, replacing whatever another mailbox had shown.
    ///
    /// Loads can overlap. One that finishes after another mailbox was chosen is dropped, its error included.
    ///
    /// - Parameters:
    ///   - selection: The mailbox to show.
    ///   - fetch: Returns the mailbox's emails, newest first.
    func load(_ selection: MailboxSelection, fetch: () async throws -> [Email]) async {
        if shown != selection {
            shown = selection
            content = .loading  // Never show, or open, the previous mailbox's emails under the new one's name
            refreshError = nil
        } else if case .failed = content {
            content = .loading
        }
        do {
            let emails: [Email] = try await fetch()
            guard shown == selection else { return }
            content = emails.isEmpty ? .empty : .emails(emails)
        } catch is CancellationError {
            // The view went away or the refresh was abandoned: nothing to report
        } catch {
            guard shown == selection else { return }
            let error: Error = AccountError(error) ?? error
            if case .emails = content {
                refreshError = error
            } else {
                content = .failed(error)
            }
        }
    }
}
