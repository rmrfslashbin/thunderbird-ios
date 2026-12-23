// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import BoltUI
import Core
import SwiftUI

/// The app's main screen: the list of emails, with a compose button and the account drawer.
///
/// The list shows the emails in the mailbox chosen in `DrawerView`, or the first account's INBOX until one is chosen.
/// They're loaded when the view appears, again on pull-to-refresh, and whenever another mailbox is chosen. Selecting an
/// email pushes `ReadEmailView`, and the compose button pushes `ComposeView`. The menu button in the toolbar opens
/// `DrawerView`. `ContentView` presents this view once an account exists.
///
/// `MailboxLoader` decides whether there are emails, none, a load in progress or an error to show.
struct EmailListView: View {
    @Environment(AccountManager.self) private var accountManager: AccountManager
    @State private var loader: MailboxLoader = MailboxLoader()
    @State private var path: NavigationPath = NavigationPath()
    @State private var selection: MailboxSelection?
    @State private var showDrawer: Bool = false

    // Shown until a mailbox is chosen; made once so its `id` doesn't change and restart the load
    private static let inbox: Mailbox = Mailbox("INBOX", role: .inbox)

    // The chosen mailbox, or the first account's INBOX if none is chosen or the chosen one's account was removed; `nil`
    // when there are no accounts
    private var shownMailbox: MailboxSelection? {
        if let selection, accountManager.account(for: selection.accountID) != nil {
            return selection
        }
        return accountManager.allAccounts.first.map { MailboxSelection(accountID: $0.id, mailbox: Self.inbox) }
    }

    // The account that the shown mailbox belongs to
    private var shownAccount: Account? {
        shownMailbox.flatMap { accountManager.account(for: $0.accountID) }
    }

    /// Load the shown mailbox. Does nothing if there are no accounts.
    private func refresh() async {
        guard let shown: MailboxSelection = shownMailbox,
            let account: Account = shownAccount
        else { return }
        await loader.load(shown) {
            try await account.emails(inMailbox: shown.mailbox)
        }
    }

    @ViewBuilder private var content: some View {
        switch loader.content {
        case .loading:
            ProgressView("mailbox_loading")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .empty:
            unavailable {
                ContentUnavailableView("empty_mailbox", systemImage: "tray", description: Text("new_messages_will_appear"))
            }
        case .failed(let error):
            unavailable {
                ContentUnavailableView {
                    Label("mailbox_failed", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: error.message)
                } actions: {
                    Button("retry_button") {
                        Task { await refresh() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        case .emails(let emails):
            List(emails) { email in
                NavigationLink(destination: {
                    ReadEmailView(email, account: shownAccount)
                }) {
                    EmailCellView(email: email)
                }
                .navigationLinkIndicatorVisibility(.hidden)
                .listRowSeparator(.hidden, edges: .top)
            }
            .listStyle(.plain)
        }
    }

    // Scrolls, so pull to refresh works when there is no list
    private func unavailable(@ViewBuilder _ content: () -> some View) -> some View {
        ScrollView {
            content()
                .containerRelativeFrame(.vertical)
        }
    }

    // MARK: View
    var body: some View {
        NavigationStack(path: $path) {
            ZStack(alignment: .bottomTrailing) {
                content
                    .refreshable {
                        await refresh()
                    }
                    .accessibilityHidden(showDrawer)
                Button {
                    path.append("compose")
                } label: {
                    Image("compose")
                        .font(.title.weight(.regular))
                        .padding(.all, 12)
                        .padding(.leading, 5)
                        .background(Color(white: 0.9))
                        .foregroundColor(.muted)
                        .clipShape(Circle())
                }.background(.clear)
                    .accessibilityHidden(showDrawer)
                    .padding()
                    .navigationDestination(for: String.self) { destination in
                        if destination == "compose" {
                            ComposeView()
                        }
                    }
                DrawerView(showDrawer: $showDrawer, selection: $selection)
                    .accessibilityHidden(!showDrawer)
            }
            .navigationTitle(shownMailbox?.mailbox.displayName ?? "")
            .toolbar {
                ToolbarItem(placement: .leading) {
                    Button {
                        showDrawer = true
                    } label: {
                        Label("Account", systemImage: "line.3.horizontal").labelStyle(.iconOnly)
                    }.accessibilityHidden(showDrawer)
                }
            }
            .task(id: shownMailbox) {
                await refresh()
            }
        }
        .error($loader.refreshError)
    }
}

/// A mailbox chosen in `DrawerView` for `EmailListView` to show, with the account it belongs to.
struct MailboxSelection: Hashable {
    /// The `id` of the account in the `AccountManager` that the mailbox belongs to.
    let accountID: UUID
    let mailbox: Mailbox
}

/// Extends `Mailbox` with its name for display.
extension Mailbox {
    /// The folder's own name without its parents, such as "Alpha" for "Projects/Alpha". The inbox, which IMAP always
    /// calls "INBOX", is localized.
    var displayName: String {
        guard role != .inbox else { return String(localized: "inbox_header") }
        guard let pathSeparator, let last: Substring = name.split(separator: pathSeparator).last else { return name }
        return String(last)
    }
}

#Preview("Email List View") {
    @Previewable @State var flags: FeatureFlags = FeatureFlags(distribution: .current)
    @Previewable @State var accountManager: AccountManager = AccountManager()
    @Previewable @State var mailboxManager: UnifiedMailboxManager = UnifiedMailboxManager()

    EmailListView()
        .environment(accountManager)
        .environment(mailboxManager)
        .environment(flags)
}

/// Extends `ToolbarItemPlacement` with platform-appropriate toolbar placements for the email list.
private extension ToolbarItemPlacement {
    static var leading: Self {
        #if os(iOS)
        .topBarLeading
        #else
        .automatic
        #endif
    }

    static var trailing: Self {
        #if os(iOS)
        .topBarTrailing
        #else
        .automatic
        #endif
    }
}
