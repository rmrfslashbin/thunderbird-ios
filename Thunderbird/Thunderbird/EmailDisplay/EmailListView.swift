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
    ///   - actions: Changes emails, and holds the list.
    ///   - version: Changes when a message was sent or saved, which can add one here.
    init(shown: MailboxSelection?, account: Account?, actions: MailActions, version: Int = 0) {
        self.actions = actions
        self.version = version
        self.shown = shown
        self.account = account
    }

    @Environment(\.compose) private var compose: @MainActor (OutgoingMessage) -> Void
    @State private var openingDraft: Email.ID?
    @State private var draftError: Error?
    @State private var moving: Email?
    @State private var deleting: Email?
    private let actions: MailActions
    private let version: Int
    private let shown: MailboxSelection?
    private let account: Account?

    private var loader: MailboxLoader { actions.loader }

    private func refresh() async {
        guard let shown, let account else { return }
        await loader.load(shown) {
            try await account.emails(in: shown.mailbox)
        }
    }

    private func open(draft email: Email) {
        guard let account, openingDraft == nil else { return }
        openingDraft = email.id
        Task {
            do {
                compose(OutgoingMessage(draft: try await account.email(email), in: account))
            } catch {
                draftError = AccountError(error) ?? error
            }
            openingDraft = nil
        }
    }

    @ViewBuilder private func row(_ email: Email) -> some View {
        if let account, let mailbox: Mailbox = shown?.mailbox {
            let buttons: MailActionButtons = MailActionButtons(actions: actions, email: email, mailbox: mailbox, account: account)
            link(email)
                .swipeActions(edge: .leading) {
                    buttons.read
                        .tint(.blue)
                    buttons.flag
                        .tint(.orange)
                }
                .swipeActions(edge: .trailing) {
                    // The first is also what a long swipe does. In the trash that asks first.
                    buttons.archive
                        .tint(.indigo)
                    buttons.trash { deleting = email }
                        .tint(.red)
                }
                .contextMenu {
                    buttons.read
                    buttons.flag
                    buttons.archive
                    Button("move_button", systemImage: "folder") { moving = email }
                    buttons.trash { deleting = email }
                }
        } else {
            link(email)
        }
    }

    @ViewBuilder private func link(_ email: Email) -> some View {
        if shown?.mailbox.role == .drafts {
            Button {
                open(draft: email)
            } label: {
                EmailCellView(email: email)
                    .opacity(openingDraft == email.id ? 0.3 : 1.0)
                    .overlay {
                        if openingDraft == email.id { ProgressView() }
                    }
            }
        } else {
            NavigationLink(destination: {
                ReadEmailView(email, account: account, mailbox: shown?.mailbox, actions: actions)
            }) {
                EmailCellView(email: email)
            }
            .navigationLinkIndicatorVisibility(.hidden)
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
        case .emails(let all):
            let hidden: Set<Email.ID> = actions.hidden
            let emails: [Email] = all.filter { !hidden.contains($0.id) }
            List(emails) { email in
                row(email)
            }
            .listStyle(.plain)
            .overlay {
                if emails.isEmpty {  // The last one was just moved
                    ContentUnavailableView("empty_mailbox", systemImage: "tray", description: Text("new_messages_will_appear"))
                }
            }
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
            .onChange(of: version) {
                Task { await refresh() }
            }
            .toolbar {
                if let account {
                    ToolbarItemGroup(placement: .bottom) {
                        Spacer()
                        Button("compose_title", systemImage: "square.and.pencil") {
                            compose(OutgoingMessage(from: account))
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                UndoBar(actions: actions)
            }
            .animation(.default, value: actions.pending?.id)
            .sheet(item: $moving) { email in
                if let account, let mailbox: Mailbox = shown?.mailbox {
                    MovePicker(account: account, current: mailbox) { target in
                        actions.move(email, from: mailbox, to: .mailbox(target), in: account)
                    }
                }
            }
            .confirmationDialog(
                "delete_title",
                isPresented: Binding {
                    deleting != nil
                } set: {
                    if !$0 { deleting = nil }
                }, titleVisibility: .visible, presenting: deleting
            ) { email in
                Button("delete_button", role: .destructive) {
                    guard let account, let mailbox: Mailbox = shown?.mailbox else { return }
                    withAnimation { actions.move(email, from: mailbox, to: .nowhere, in: account) }
                }
            }
            .error(Bindable(loader).refreshError)
            .error($draftError)
    }
}

extension ToolbarItemPlacement {
    /// Within reach of a thumb, where the platform has such a place.
    static var bottom: Self {
        #if os(iOS)
        .bottomBar
        #else
        .automatic
        #endif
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
