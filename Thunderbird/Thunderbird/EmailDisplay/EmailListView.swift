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
    @Environment(\.scenePhase) private var scenePhase: ScenePhase
    @State private var connection: Connection = .shared
    @State private var search: String = ""
    @State private var openingDraft: Email.ID?
    @State private var draftError: Error?
    @State private var moving: Email?
    @State private var deleting: Email?
    private let actions: MailActions
    private let version: Int
    private let shown: MailboxSelection?
    private let account: Account?

    private var loader: MailboxLoader { actions.loader }

    private var trimmedSearch: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func refresh() async {
        guard let shown, let account else { return }
        let text: String = trimmedSearch
        await loader.load(shown, search: text) { limit, page in
            if let page, try await !account.hasChanges(since: page) { return nil }
            return try await account.page(of: shown.mailbox, limit: limit, containing: text.isEmpty ? nil : text)
        }
    }

    // Keeps the newest emails' text, to open them without a connection. Files can be large, so emails with files wait.
    private func saveBodies() async {
        guard loader.refreshed != nil, trimmedSearch.isEmpty, connection.isUnmetered, let account, case .emails(let emails) = loader.content else { return }
        for email in emails.prefix(Account.visibleLimit) where !email.hasAttachments {
            guard !Task.isCancelled else { return }
            if await !MailCache.shared.hasBody(of: email, in: account.id) {
                _ = try? await account.body(of: email)
            }
        }
    }

    private func loadOlder() async {
        guard let shown, let account else { return }
        if case .emails(let emails) = loader.content, emails.isEmpty {
            await refresh()  // All of them were moved, so there is nothing to continue from
        }
        let text: String = trimmedSearch
        await loader.loadOlder { last in
            try await account.page(of: shown.mailbox, containing: text.isEmpty ? nil : text, after: last)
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
            ProgressView(trimmedSearch.isEmpty ? "mailbox_loading" : "search_loading")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .empty:
            unavailable {
                if trimmedSearch.isEmpty {
                    ContentUnavailableView("empty_mailbox", systemImage: "tray", description: Text("new_messages_will_appear"))
                } else {
                    ContentUnavailableView.search(text: trimmedSearch)
                }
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
            List {
                if let error: Error = loader.refreshError {
                    outdated(error)
                }
                ForEach(emails) { email in
                    row(email)
                }
                if loader.hasOlder {
                    older(after: emails.last?.id)
                }
            }
            .listStyle(.plain)
            .overlay {
                if emails.isEmpty, !loader.hasOlder {  // The last one was just moved
                    ContentUnavailableView("empty_mailbox", systemImage: "tray", description: Text("new_messages_will_appear"))
                }
            }
        }
    }

    private func outdated(_ error: Error) -> some View {
        HStack(spacing: 12.0) {
            VStack(alignment: .leading, spacing: 2.0) {
                Label("mailbox_outdated", systemImage: "wifi.exclamationmark")
                    .font(.subheadline.weight(.semibold))
                Text(verbatim: error.message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0.0)
            Button("retry_button") {
                Task { await refresh() }
            }
            .buttonStyle(.bordered)
        }
    }

    // The end of the list, which loads more once it comes into view
    @ViewBuilder private func older(after id: Email.ID?) -> some View {
        if let error: Error = loader.olderError {
            VStack(spacing: 8.0) {
                Text(verbatim: error.message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("retry_button") {
                    Task { await loadOlder() }
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
            .listRowSeparator(.hidden)
        } else {
            ProgressView()
                .accessibilityLabel("mailbox_loading")
                .frame(maxWidth: .infinity, minHeight: 44.0)
                .listRowSeparator(.hidden)
                .id(id)
                .task(id: id) {
                    // Not part of this task, which is canceled when the list redraws the row
                    Task { await loadOlder() }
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

    private struct Request: Equatable {
        let shown: MailboxSelection?
        let search: String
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
            .searchable(text: $search, prompt: "search_prompt")
            .task(id: Request(shown: shown, search: trimmedSearch)) {
                if !trimmedSearch.isEmpty {
                    try? await Task.sleep(for: .milliseconds(500))  // Until typing pauses
                    guard !Task.isCancelled else { return }
                }
                await refresh()
            }
            .onChange(of: shown) {
                search = ""
            }
            .task(id: loader.refreshed) {
                await saveBodies()
            }
            .onChange(of: connection.isConnected) {
                guard connection.isConnected, loader.refreshError != nil else { return }
                Task { await refresh() }
            }
            .onChange(of: scenePhase) {
                guard scenePhase == .active, let refreshed: Date = loader.refreshed, -refreshed.timeIntervalSinceNow > 30.0 else { return }
                Task { await refresh() }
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
