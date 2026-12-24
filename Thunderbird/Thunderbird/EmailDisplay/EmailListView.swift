// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI

/// The emails in one mailbox, newest first.
struct EmailListView: View {
    /// - Parameters:
    ///   - shown: The mailbox to show; `nil` when there are no accounts.
    ///   - account: The account that the mailbox belongs to.
    init(shown: MailboxSelection?, account: Account?) {
        self.shown = shown
        self.account = account
    }

    @State private var loader: MailboxLoader = MailboxLoader()
    private let shown: MailboxSelection?
    private let account: Account?

    private func refresh() async {
        guard let shown, let account else { return }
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
                    .prominentButton()
                }
            }
        case .emails(let emails):
            List(emails) { email in
                NavigationLink(destination: {
                    ReadEmailView(email, account: account)
                }) {
                    EmailCellView(email: email)
                }
                .navigationLinkIndicatorVisibility(.hidden)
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
        content
            .refreshable {
                await refresh()
            }
            .navigationTitle(shown?.mailbox.displayName ?? "")
            #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
            #endif
            .task(id: shown) {
                await refresh()
            }
            .error($loader.refreshError)
    }
}

extension Mailbox {
    /// The folder's own name without its parents, such as "Alpha" for "Projects/Alpha". The inbox, which IMAP always
    /// calls "INBOX", is localized.
    var displayName: String {
        guard role != .inbox else { return String(localized: "inbox_header") }
        guard let pathSeparator, let last: Substring = name.split(separator: pathSeparator).last else { return name }
        return String(last)
    }
}
