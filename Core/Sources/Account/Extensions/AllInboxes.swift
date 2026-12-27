// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation

extension UUID {
    /// Stands for all accounts at once, where one is named by its `id`.
    public static let allInboxes: UUID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
}

/// Reads the inboxes of several accounts as if they were one.
extension [Account] {
    /// The newest emails of all inboxes.
    ///
    /// An account that can't be read keeps its emails from before, and the page says what the ``EmailPage/problem`` is.
    ///
    /// - Parameters:
    ///   - limit: How many emails to read from each account.
    ///   - text: Words that have to be in the emails.
    ///   - filter: Which emails to include.
    ///   - known: The emails that are shown now.
    ///   - isEverywhere: Search the other mailboxes too.
    /// - Throws: The first account's error if none could be read.
    public func inboxPage(limit: Int = Account.visibleLimit, containing text: String? = nil, filter: EmailFilter = .all, known: [Email] = [], isEverywhere: Bool = false) async throws -> EmailPage {
        let results: [Result<EmailPage, Error>] = await pages { account in
            try await account.page(of: .anyInbox, limit: limit, containing: text, filter: filter, isEverywhere: isEverywhere)
        }
        try Task.checkCancellation()
        var problem: Error?
        let pages: [EmailPage] = zip(self, results).compactMap { account, result in
            switch result {
            case .success(let page):
                return page
            case .failure(let error):
                problem = problem ?? error
                let emails: [Email] = known.filter { $0.accountID == account.id }
                return emails.isEmpty ? nil : EmailPage(emails: emails)
            }
        }
        if let problem, !results.contains(where: { (try? $0.get()) != nil }) { throw problem }
        var page: EmailPage = .merged(pages)
        page.problem = problem
        return page
    }

    /// The emails that come after those that are shown.
    public func olderInboxPage(containing text: String? = nil, filter: EmailFilter = .all, after shown: [Email], isEverywhere: Bool = false) async throws -> EmailPage {
        let pages: [EmailPage] = try await pages { account in
            // An account may have none here yet, because all of its emails are older
            try await account.page(of: .anyInbox, containing: text, filter: filter, after: shown.last(of: account), isEverywhere: isEverywhere)
        }.map { try $0.get() }
        return .merged(pages)
    }

    // Reads all at the same time, and marks each email with its account
    private func pages(_ read: @escaping @Sendable (Account) async throws -> EmailPage) async -> [Result<EmailPage, Error>] {
        await withTaskGroup(of: (Int, Result<EmailPage, Error>).self) { group in
            for (index, account) in enumerated() {
                group.addTask {
                    do {
                        var page: EmailPage = try await read(account)
                        for index in page.emails.indices {
                            page.emails[index].accountID = account.id
                        }
                        return (index, .success(page))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            var results: [Int: Result<EmailPage, Error>] = [:]
            for await (index, result) in group {
                results[index] = result
            }
            return indices.compactMap { results[$0] }
        }
    }
}

extension EmailPage {
    /// Several accounts' emails in one page, newest first.
    ///
    /// It ends where the first of the pages ends that has more to come. Going on would leave a gap that later emails
    /// would have to be put into, in the middle of the list.
    static func merged(_ pages: [Self]) -> Self {
        let end: Date = pages.filter(\.hasOlder).compactMap { $0.emails.map(\.date).min() }.max() ?? .distantPast
        // IMAP sorts by arrival in the mailbox, so older dates can come first. Whatever is left out has to be the end of
        // its page, because the next one goes on after the last email that was kept.
        let kept: [Email] = pages.flatMap { $0.emails.prefix { $0.date >= end } }
        let count: Int = pages.reduce(0) { $0 + $1.emails.count }
        return Self(emails: kept.sorted { $0.date > $1.date }, hasOlder: pages.contains(where: \.hasOlder) || kept.count < count)
    }
}

extension [Email] {
    /// The one that the server lists last of an account's emails.
    func last(of account: Account) -> Email? {
        let emails: [Email] = filter { $0.accountID == account.id }
        return emails.filter { $0.uid != nil }.min { ($0.uid?.rawValue ?? 0) < ($1.uid?.rawValue ?? 0) } ?? emails.last
    }
}

private extension Email {
    var date: Date { received ?? sent ?? .distantPast }
}

private extension Mailbox {
    static let anyInbox: Self = Self("INBOX", role: .inbox)
}
