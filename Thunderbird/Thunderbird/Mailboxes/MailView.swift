// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI

/// The app's main screen: mailboxes, the emails in one of them, and the email being read.
///
/// The three are side by side where there's room, such as on iPad. On iPhone they follow each other, starting at the first
/// account's inbox.
struct MailView: View {
    @Environment(AccountManager.self) private var accountManager: AccountManager
    @Environment(UnifiedMailboxManager.self) private var mailboxManager: UnifiedMailboxManager
    @State private var column: NavigationSplitViewColumn = .content
    @State private var selection: MailboxSelection?
    @State private var unfinished: UnfinishedMessage.Saved?
    @State private var finishedMessages: Int = 0
    @State private var actions: MailActions = MailActions(MailboxLoader(cache: .shared))
    @State private var opened: Opened?
    @Environment(\.scenePhase) private var scenePhase: ScenePhase

    // Goes up when something other than the list changed what is in it
    private var version: Int {
        #if os(iOS)
        finishedMessages + NewMailNotifications.shared.changes
        #else
        finishedMessages
        #endif
    }

    // A message that was opened from outside the list
    private struct Opened: Hashable {
        let email: Email
        let account: Account

        // MARK: Hashable
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.email.id == rhs.email.id && lhs.account.id == rhs.account.id }
        func hash(into hasher: inout Hasher) { hasher.combine(email.id) }
    }

    #if os(iOS)
    // The link names the account as its server does, so the servers have to be asked
    private func open(_ link: MailLink) async {
        var problem: Error?
        for account in accountManager.allAccounts {
            do {
                guard try await account.matches(link) else { continue }
                selection = MailboxSelection(accountID: account.id, mailbox: Self.inbox)
                column = .content
                guard link.messageID != nil else { return }
                guard let email: Email = try await account.email(for: link) else {
                    problem = problem ?? JMAPError.underlying(URLError(.resourceUnavailable))
                    continue
                }
                guard !Task.isCancelled else { return }
                opened = Opened(email: email, account: account)
                return
            } catch is CancellationError {
                return
            } catch {
                problem = error
            }
        }
        actions.error = problem.map { AccountError($0) ?? $0 }
    }
    #endif

    // When any of these changes, there may be other mailboxes or numbers of unread emails
    private struct Counted: Equatable {
        let accounts: [Account]
        let changes: Int
        let refreshed: Date?
        let isActive: Bool
    }

    private var counted: Counted {
        Counted(accounts: accountManager.allAccounts, changes: actions.changes, refreshed: actions.loader.refreshed, isActive: scenePhase != .background)
    }

    // Made once so its `id` doesn't change and restart the load
    private static let inbox: Mailbox = Mailbox("INBOX", role: .inbox)

    private static let allInboxes: MailboxSelection = MailboxSelection(accountID: .allInboxes, mailbox: inbox)

    // The chosen mailbox. If none is chosen, or the chosen one's account was removed, the inbox, or all of them.
    private var shown: MailboxSelection? {
        if let selection, accountManager.account(for: selection.accountID) != nil {
            return selection
        }
        if accountManager.allAccounts.count > 1 { return Self.allInboxes }
        return accountManager.allAccounts.first.map { MailboxSelection(accountID: $0.id, mailbox: Self.inbox) }
    }

    private var place: MailPlace? {
        guard let shown else { return nil }
        let accounts: [Account] = shown.accountID == .allInboxes ? accountManager.allAccounts : accountManager.account(for: shown.accountID).map { [$0] } ?? []
        return MailPlace(shown.mailbox, in: accounts)
    }

    // MARK: View
    var body: some View {
        NavigationSplitView(preferredCompactColumn: $column) {
            MailboxListView(shown: shown, allInboxes: Self.allInboxes) { mailbox in
                selection = mailbox
                column = .content
            }
        } content: {
            EmailListView(shown: shown, place: place, actions: actions, version: version)
                .navigationDestination(item: $opened) { opened in
                    MessagePager(opened.email, place: MailPlace(Self.inbox, in: [opened.account]), actions: actions) {}
                }
        } detail: {
            ContentUnavailableView("email_none_selected", systemImage: "envelope")
        }
        .environment(\.compose) { message in
            unfinished = UnfinishedMessage.Saved(message: message, isSending: false)
        }
        #if os(iOS)
        .task(id: NewMailNotifications.shared.link) {
            guard let link: MailLink = NewMailNotifications.shared.link else { return }
            await open(link)
            if !Task.isCancelled { NewMailNotifications.shared.link = nil }
        }
        #endif
        .onChange(of: scenePhase) {
            if scenePhase == .background { actions.commitNow() }  // The app may not come back
        }
        .task(id: counted) {
            mailboxManager.update(accounts: accountManager.allAccounts)
            guard scenePhase != .background else { return }
            if mailboxManager.mailboxManagers.contains(where: { !$0.mailboxes.isEmpty }) {
                try? await Task.sleep(for: .milliseconds(500))  // Several changes at once need one answer
                guard !Task.isCancelled else { return }
            }
            await mailboxManager.refreshMailboxes()
        }
        .error($actions.error)
        .sheet(item: $unfinished) { saved in
            ComposeView(saved.message, wasSending: saved.isSending) {
                finishedMessages += 1
            }
        }
        .task {
            // A message that was being written when the app was closed
            guard let saved: UnfinishedMessage.Saved = await UnfinishedMessage.shared.load(), accountManager.account(for: saved.message.accountID) != nil else { return }
            unfinished = saved
        }
    }
}

struct MailboxSelection: Hashable {
    let accountID: UUID
    let mailbox: Mailbox

    /// Whether two selections name the same mailbox, even if its counts changed or its `id` was made at another time.
    func isSame(as other: Self?) -> Bool {
        guard let other, accountID == other.accountID else { return false }
        return mailbox.role == .inbox && other.mailbox.role == .inbox || mailbox.name == other.mailbox.name && mailbox.parentID == other.mailbox.parentID
    }
}

#Preview("Mail View") {
    MailView()
        .environment(AccountManager())
        .environment(UnifiedMailboxManager())
}
