// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI

/// The emails in one mailbox, newest first.
struct EmailListView: View {
    /// - Parameters:
    ///   - shown: The mailbox to show; `nil` when there are no accounts.
    ///   - place: Where its emails are.
    ///   - actions: Changes emails, and holds the list.
    ///   - version: Changes when a message was sent or saved, which can add one here.
    init(shown: MailboxSelection?, place: MailPlace?, actions: MailActions, version: Int = 0) {
        self.actions = actions
        self.version = version
        self.shown = shown
        self.place = place
    }

    @Environment(\.compose) private var compose: @MainActor (OutgoingMessage) -> Void
    @Environment(\.scenePhase) private var scenePhase: ScenePhase
    @State private var connection: Connection = .shared
    @State private var search: String = ""
    @State private var searchesEverywhere: Bool = true
    @State private var openingDraft: Email.ID?
    @State private var draftError: Error?
    @State private var moving: Chosen?
    @State private var deleting: Chosen?
    @State private var filter: EmailFilter = .all
    @State private var isSelecting: Bool = false
    @State private var selected: Set<Email.ID> = []
    @State private var isMarkingAll: Bool = false
    @State private var expanded: Set<Email.ID> = []  // Emails whose conversation is open
    #if os(iOS)
    @State private var related: RelatedQuery?
    #endif
    @AppStorage(QuickActions.leadingKey) private var leadingActions: QuickActions = .leading
    @AppStorage(QuickActions.trailingKey) private var trailingActions: QuickActions = .trailing
    @AppStorage("groupsConversations") private var groupsConversations: Bool = true
    private let actions: MailActions
    private let version: Int
    private let shown: MailboxSelection?
    private let place: MailPlace?

    private var isAllInboxes: Bool { shown?.accountID == .allInboxes }

    private var loader: MailboxLoader { actions.loader }

    // Emails to ask something about first
    private struct Chosen: Identifiable {
        let id: UUID = UUID()
        let emails: [Email]
    }

    private var chosen: [Email] {
        actions.conversations.flatMap { conversation in
            // A closed conversation is selected by its only row
            isExpanded(conversation) ? conversation.emails.filter { selected.contains($0.id) } : selected.contains(conversation.id) ? conversation.emails : []
        }
    }

    private func isExpanded(_ conversation: Conversation) -> Bool { !expanded.isDisjoint(with: conversation.emails.map(\.id)) }

    private func toggle(_ conversation: Conversation) {
        let isExpanded: Bool = isExpanded(conversation)
        withAnimation {
            expanded.subtract(conversation.emails.map(\.id))
            if !isExpanded { expanded.insert(conversation.id) }
        }
    }

    // Results of a search are single emails, and drafts don't answer each other
    private var isGrouped: Bool { groupsConversations && criteria.isEmpty && shown?.mailbox.role != .drafts }

    private var criteria: MailboxLoader.Search { MailboxLoader.Search(text: trimmedSearch, filter: filter, isEverywhere: canSearchEverywhere && searchesEverywhere && !trimmedSearch.isEmpty) }

    // IMAP can only search one mailbox at a time
    private var canSearchEverywhere: Bool { place?.accounts.contains { $0.emailProtocol == .jmap } ?? false }

    private var trimmedSearch: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func refresh() async {
        guard let shown, let place, let account: Account = place.accounts.first else { return }
        let search: MailboxLoader.Search = criteria
        await loader.load(shown, search: search) { limit, page in
            if isAllInboxes {
                return try await place.accounts.inboxPage(limit: limit, containing: search.words, filter: search.filter, known: page?.emails ?? [], isEverywhere: search.isEverywhere)
            }
            if let page, try await !account.hasChanges(since: page) { return nil }
            return try await account.page(of: shown.mailbox, limit: limit, containing: search.words, filter: search.filter, isEverywhere: search.isEverywhere)
        }
    }

    // Keeps the newest emails' text, to open them without a connection. Files can be large, so emails with files wait.
    private func saveBodies() async {
        guard loader.refreshed != nil, criteria.isEmpty, connection.isUnmetered, let place, case .emails(let emails) = loader.content else { return }
        for email in emails.prefix(Account.visibleLimit) where !email.hasAttachments {
            guard !Task.isCancelled else { return }
            guard let account: Account = place.account(of: email) else { continue }
            if await !MailCache.shared.hasBody(of: email, in: account.id) {
                _ = try? await account.body(of: email)
            }
        }
    }

    private func loadOlder() async {
        guard let shown, let place, let account: Account = place.accounts.first else { return }
        if case .emails(let emails) = loader.content, emails.isEmpty {
            await refresh()  // All of them were moved, so there is nothing to continue from
        }
        let search: MailboxLoader.Search = criteria
        await loader.loadOlder { last in
            if isAllInboxes, case .emails(let emails) = loader.content {
                return try await place.accounts.olderInboxPage(containing: search.words, filter: search.filter, after: emails, isEverywhere: search.isEverywhere)
            }
            return try await account.page(of: shown.mailbox, containing: search.words, filter: search.filter, after: last, isEverywhere: search.isEverywhere)
        }
    }

    private func open(draft email: Email) {
        guard let account: Account = place?.account(of: email), openingDraft == nil else { return }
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

    @ViewBuilder private func rows(_ conversation: Conversation) -> some View {
        if conversation.emails.count == 1 {
            row(conversation.emails)
        } else if isExpanded(conversation) {
            ForEach(conversation.emails) { email in
                row([email], in: email.id == conversation.id ? conversation : nil)
                    .padding(.leading, email.id == conversation.id ? 0.0 : 20.0)
            }
        } else {
            row(conversation.emails, in: conversation)
        }
    }

    // The first is also what a long swipe does
    private func swipes(_ chosen: QuickActions, _ buttons: MailActionButtons) -> some View {
        ForEach(chosen.actions) { action in
            buttons.button(action) { action in
                switch action {
                case .trash: deleting = Chosen(emails: buttons.emails)  // In the trash
                case .move: moving = Chosen(emails: buttons.emails)
                default: break
                }
            }
            .tint(action.tint)
        }
    }

    // One email, or a closed conversation, where everything is done to all of its emails
    @ViewBuilder private func row(_ emails: [Email], in conversation: Conversation? = nil) -> some View {
        if let place: MailPlace = place?.holding(emails) {
            let buttons: MailActionButtons = MailActionButtons(actions: actions, emails: emails, place: place)
            link(emails, inset: conversation == nil ? 0.0 : ConversationButton.width)
                .overlay(alignment: .bottomTrailing) {
                    if let conversation {
                        ConversationButton(count: conversation.emails.count, isExpanded: emails.count == 1) { toggle(conversation) }
                    }
                }
                // iPad fills selected rows with the app's color, but doesn't say so here
                .environment(\.backgroundProminence, isSelecting && selected.contains(emails[0].id) ? .increased : .standard)
                .swipeActions(edge: .leading) { swipes(leadingActions, buttons) }
                .swipeActions(edge: .trailing) { swipes(trailingActions, buttons) }
                .contextMenu {
                    buttons.read
                    buttons.flag
                    buttons.archive
                    Button("move_button", systemImage: "folder") { moving = Chosen(emails: emails) }
                    buttons.junk
                    buttons.trash { deleting = Chosen(emails: emails) }
                }
        }
    }

    @ViewBuilder private func link(_ emails: [Email], inset: CGFloat) -> some View {
        let email: Email = emails[0]
        if isSelecting {
            cell(emails, inset: inset)  // A link would be dimmed
        } else if place?.mailbox(of: email).role == .drafts {
            Button {
                open(draft: email)
            } label: {
                EmailCellView(email: email, folder: folder(of: email))
                    .opacity(openingDraft == email.id ? 0.3 : 1.0)
                    .overlay {
                        if openingDraft == email.id { ProgressView() }
                    }
            }
        } else {
            NavigationLink(destination: {
                MessagePager(email, place: place, actions: actions, loadOlder: loadOlder)
            }) {
                cell(emails, inset: inset)
            }
            .navigationLinkIndicatorVisibility(.hidden)
        }
    }

    // The newest one stands for all, but new or flagged emails among the rest must not go unnoticed
    private func cell(_ emails: [Email], inset: CGFloat) -> some View {
        var email: Email = emails[0]
        if emails.contains(where: \.isUnread) { email.set(.seen, false) }
        if emails.contains(where: { $0.hasFlag(.flagged) }) { email.set(.flagged, true) }
        return EmailCellView(email: email, inset: inset, folder: folder(of: email))
    }

    private func folder(of email: Email) -> String? {
        email.location.map { $0.mailbox.role == .inbox ? $0.mailbox.displayName : $0.path }
    }

    @ViewBuilder private var content: some View {
        switch loader.content {
        case .loading:
            ProgressView(trimmedSearch.isEmpty ? "mailbox_loading" : "search_loading")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .empty:
            unavailable {
                if trimmedSearch.isEmpty {
                    nothing
                } else {
                    VStack {
                        ContentUnavailableView.search(text: trimmedSearch)
                            .fixedSize(horizontal: false, vertical: true)
                        relatedButton
                            .buttonStyle(.bordered)
                    }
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
        case .emails:
            let conversations: [Conversation] = actions.conversations
            List(selection: isSelecting ? $selected : nil) {
                if let error: Error = loader.refreshError {
                    outdated(error)
                }
                if !trimmedSearch.isEmpty, !isSelecting { relatedButton }
                ForEach(conversations) { conversation in
                    rows(conversation)
                }
                if loader.hasOlder {
                    // The last one that was read, since those in the list may all have joined conversations further up
                    if case .emails(let emails) = loader.content { older(after: emails.last?.id) }
                }
            }
            .listStyle(.plain)
            #if os(iOS)
            .environment(\.editMode, .constant(isSelecting ? .active : .inactive))
            #endif
            .overlay {
                if conversations.isEmpty, !loader.hasOlder {  // The last one was just moved
                    nothing
                }
            }
        }
    }

    // Asks more than the mail server, which only finds words. First, since the list may go on and on.
    @ViewBuilder private var relatedButton: some View {
        #if os(iOS)
        if RelatedSearchSetting.shared.isOn {
            Button("related_search \(trimmedSearch)", systemImage: "text.magnifyingglass") { related = RelatedQuery(trimmedSearch) }
        }
        #endif
    }

    @ViewBuilder private var nothing: some View {
        switch filter {
        case .all: ContentUnavailableView("empty_mailbox", systemImage: "tray", description: Text("new_messages_will_appear"))
        case .unread: ContentUnavailableView("empty_unread", systemImage: "envelope.open")
        case .flagged: ContentUnavailableView("empty_flagged", systemImage: "flag")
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
        let search: MailboxLoader.Search
    }

    private var title: String {

        if isSelecting { return String(localized: "selected_title \(chosen.count)") }
        return isAllInboxes ? String(localized: "all_inboxes") : shown?.mailbox.displayName ?? ""
    }

    private func stopSelecting() {
        withAnimation {
            isSelecting = false
            selected = []
        }
    }

    @ToolbarContentBuilder private func toolbar(_ place: MailPlace) -> some ToolbarContent {
        #if os(iOS)
        ToolbarItem(placement: .primaryAction) {
            if isSelecting {
                Button("done_button", action: stopSelecting)
                    .fontWeight(.semibold)
            } else {
                Menu("more_button", systemImage: "ellipsis") {
                    Button("select_button", systemImage: "checkmark.circle") {
                        withAnimation { isSelecting = true }
                    }
                    .disabled(actions.emails.isEmpty)
                    Button("mark_all_read_button", systemImage: "envelope.open") { isMarkingAll = true }
                        .disabled(!criteria.isEmpty || actions.emails.isEmpty)
                    Divider()
                    Toggle("group_conversations", systemImage: "bubble.left.and.bubble.right", isOn: $groupsConversations)
                }
            }
        }
        #endif
        if isSelecting {
            ToolbarItem(placement: .cancellationAction) {
                let isAll: Bool = chosen.count == actions.emails.count
                Button(isAll ? "select_none_button" : "select_all_button", systemImage: isAll ? "checklist.unchecked" : "checklist.checked") {
                    selected = isAll ? [] : Set(actions.emails.map(\.id))
                }
                .labelStyle(SelectAllLabelStyle())
            }
            ToolbarItemGroup(placement: .bottom) {
                let buttons: MailActionButtons = MailActionButtons(actions: actions, emails: chosen, place: place.holding(chosen), done: stopSelecting)
                Group {
                    buttons.read
                    Spacer()
                    buttons.flag
                    Spacer()
                    buttons.archive
                    Spacer()
                    Button("move_button", systemImage: "folder") { moving = Chosen(emails: chosen) }
                        .disabled(place.commonAccount(of: chosen) == nil)  // Accounts have different mailboxes
                    Spacer()
                    buttons.junk
                    Spacer()
                    buttons.trash { deleting = Chosen(emails: chosen) }
                }
                .disabled(chosen.isEmpty)
            }
        } else {
            ToolbarItemGroup(placement: .bottom) {
                Menu("filter_button", systemImage: filter == .all ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill") {
                    Picker("filter_button", selection: $filter) {
                        Label("filter_all", systemImage: "tray").tag(EmailFilter.all)
                        Label("filter_unread", systemImage: "envelope.badge").tag(EmailFilter.unread)
                        Label("filter_flagged", systemImage: "flag").tag(EmailFilter.flagged)
                    }
                }
                .accessibilityValue(filter == .all ? "filter_all" : filter == .unread ? "filter_unread" : "filter_flagged")
                Spacer()
                Button("compose_title", systemImage: "square.and.pencil") {
                    if let account: Account = place.accounts.first { compose(OutgoingMessage(from: account)) }
                }
            }
        }
    }

    // MARK: View
    var body: some View {
        content
            .refreshable {
                await refresh()
            }
            .navigationTitle(title)
            .navigationBarBackButtonHidden(isSelecting)
            #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
            #endif
            .searchable(text: $search, prompt: "search_prompt")
            .searchScopes($searchesEverywhere, activation: .onSearchPresentation) {
                if canSearchEverywhere {
                    Text("search_everywhere").tag(true)
                    Text(verbatim: isAllInboxes ? String(localized: "all_inboxes") : shown?.mailbox.displayName ?? "").tag(false)
                }
            }
            .task(id: Request(shown: shown, search: criteria)) {
                if !trimmedSearch.isEmpty {
                    try? await Task.sleep(for: .milliseconds(500))  // Until typing pauses
                    guard !Task.isCancelled else { return }
                }
                await refresh()
            }
            .onChange(of: isGrouped, initial: true) { actions.isGrouped = isGrouped }
            .onChange(of: shown) {
                expanded = []
                search = ""
                searchesEverywhere = true
                filter = .all
                stopSelecting()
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
                if let place {
                    toolbar(place)
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0.0) {
                    SendingBar()
                    UndoBar(actions: actions)
                }
            }
            .animation(.default, value: actions.pending?.id)
            .sheet(item: $moving) { chosen in
                if let place, let account: Account = place.commonAccount(of: chosen.emails) {
                    MovePicker(account: account, current: place.holding(chosen.emails).mailbox) { target in
                        withAnimation { actions.move(chosen.emails, from: place, to: .mailbox(target)) }
                        stopSelecting()
                    }
                }
            }
            .confirmationDialog("mark_all_read_title", isPresented: $isMarkingAll, titleVisibility: .visible) {
                Button("mark_all_read_button") {
                    if let place { actions.markAllRead(in: place) }
                }
            }
            .confirmationDialog(
                (deleting?.emails.count ?? 1) > 1 ? "delete_many_title" : "delete_title",
                isPresented: Binding {
                    deleting != nil
                } set: {
                    if !$0 { deleting = nil }
                }, titleVisibility: .visible, presenting: deleting
            ) { chosen in
                Button("delete_button", role: .destructive) {
                    guard let place else { return }
                    withAnimation { actions.move(chosen.emails, from: place, to: .nowhere) }
                    stopSelecting()
                }
            }
            #if os(iOS)
        .sheet(item: $related) { RelatedView(query: $0) }
        #endif
        .error($draftError)
    }
}

/// An icon on iPad, where the title wouldn't fit next to a text.
private struct SelectAllLabelStyle: LabelStyle {
    // MARK: LabelStyle
    func makeBody(configuration: Configuration) -> some View {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .pad {
            configuration.icon
        } else {
            configuration.title
        }
        #else
        configuration.title
        #endif
    }
}

/// Shows how many emails a conversation has, and opens or closes it.
private struct ConversationButton: View {
    let count: Int
    let isExpanded: Bool
    let toggle: () -> Void

    static let width: CGFloat = 44.0

    @Environment(\.backgroundProminence) private var prominence: BackgroundProminence

    // MARK: View
    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 4.0) {
                Text(count, format: .number)
                    .monospacedDigit()
                Image(systemName: "chevron.forward")
                    .imageScale(.small)
                    .rotationEffect(.degrees(isExpanded ? 90.0 : 0.0))
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(AnyShapeStyle.mark(on: prominence))
            .frame(minWidth: Self.width, minHeight: 44.0, alignment: .trailing)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isExpanded ? "conversation_close" : "conversation_open \(count)")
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
