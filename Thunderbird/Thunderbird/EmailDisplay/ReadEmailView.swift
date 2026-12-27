// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI

/// Reads one email: who it's from, its files, and its text.
///
/// The list only fetches headers, so the body is fetched when the view appears. Pictures on the internet stay blocked
/// until the reader asks for them, because loading them tells the sender that the email was opened.
struct ReadEmailView: View {
    /// - Parameters:
    ///   - email: The email to show, from the list.
    ///   - place: Where the email is, to fetch its body and to move it from there; `nil` to show only what `email` holds.
    ///   - actions: Changes the email; `nil` if it can only be read.
    ///   - asked: Set by another view to an action that needs an answer first.
    init(_ email: Email, place: MailPlace?, actions: MailActions? = nil, asked: Binding<QuickAction?> = .constant(nil)) {
        _asked = asked
        self.place = place
        self.actions = actions
        self.email = email
        account = place?.account(of: email)
    }

    @Environment(\.compose) private var compose: @MainActor (OutgoingMessage) -> Void
    @Environment(\.openURL) private var openURL: OpenURLAction
    @AppStorage(QuickActions.messageKey) private var quickActions: QuickActions = .message
    @Binding private var asked: QuickAction?
    @State private var email: Email
    @State private var phase: Phase = .loading
    @State private var showsRemoteContent: Bool = false
    @State private var isMoving: Bool = false
    @State private var isDeleting: Bool = false
    @State private var isMakingRule: Bool = false
    #if os(iOS)
    @State private var related: RelatedQuery?
    #endif
    @Environment(\.dismiss) private var dismiss: DismissAction
    private let account: Account?
    private let place: MailPlace?
    private let actions: MailActions?

    private enum Phase {
        case loading, loaded, failed(Error)
    }

    private func load() async {
        phase = .loading
        do {
            if let account {
                email.body = try await account.body(of: email)
                if let actions, let place { email = actions.read(email, in: place) }
            }
            phase = .loaded
        } catch is CancellationError {
            // The reader was closed
        } catch {
            phase = .failed(AccountError(error) ?? error)
        }
    }

    private func ask(_ action: QuickAction) {
        switch action {
        case .move: isMoving = true
        case .trash: isDeleting = true
        #if os(iOS)
        case .related: related = RelatedQuery(email)
        #endif
        default: break
        }
    }

    private var isLoaded: Bool {
        guard case .loaded = phase else { return false }
        return true
    }

    @ViewBuilder private func answers(_ account: Account) -> some View {
        Button("reply_button", systemImage: "arrowshape.turn.up.left") {
            compose(OutgoingMessage(replyingTo: email, all: false, introduction: email.replyIntroduction, in: account))
        }
        if email.to.flatMap(\.addresses).count + email.cc.flatMap(\.addresses).count > 1 {
            Button("reply_all_button", systemImage: "arrowshape.turn.up.left.2") {
                compose(OutgoingMessage(replyingTo: email, all: true, introduction: email.replyIntroduction, in: account))
            }
        }
        Button("forward_button", systemImage: "arrowshape.turn.up.right") {
            compose(OutgoingMessage(forwarding: email, introduction: email.forwardIntroduction, in: account))
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0.0) {
            EmailHeaderView(email: email)
            if case .loaded = phase, let body: EmailBody = email.body {
                if let account, place?.mailbox.role != .junk, account.emailProtocol == .jmap, body.attachments.contains(where: \.isCalendar) {
                    InvitationView(email: email, account: account)
                }
                AttachmentsView(attachments: body.files)
                if let unsubscribe: Unsubscribe = body.unsubscribe, let account, let place, ![.junk, .drafts, .sent].contains(place.mailbox.role) {
                    UnsubscribeView(unsubscribe, email: email, account: account)
                }
                if !showsRemoteContent, MessageDocument.hasRemoteContent(body) {
                    HStack {
                        Label("remote_images_blocked", systemImage: "photo.badge.exclamationmark")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("remote_images_load") {
                            showsRemoteContent = true
                        }
                        .buttonStyle(.bordered)
                    }
                    .font(.footnote)
                    .padding(.horizontal)
                    .padding(.vertical, 8.0)
                }
            }
            Divider()
        }
    }

    // MARK: View
    var body: some View {
        Group {
            if actions?.isGone(email) == true {
                ContentUnavailableView("email_none_selected", systemImage: "envelope")  // Next to the list, on iPad
            } else if case .loaded = phase, let document: MessageDocument = email.body.flatMap({ MessageDocument($0, allowsRemoteContent: showsRemoteContent) }) {
                MessageWebView(document: document, openURL: openURL) { header }
                    .ignoresSafeArea(edges: .bottom)
            } else {
                ScrollView {
                    header
                    status
                }
            }
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if let account {
                ToolbarItemGroup(placement: .bottom) {
                    if let actions, let place {
                        let buttons: MailActionButtons = MailActionButtons(actions: actions, emails: [email], place: place)
                        ForEach(quickActions.actions) { action in
                            buttons.button(action, ask: ask)
                                .disabled(action == .related && !isLoaded)
                        }
                    } else {
                        #if os(iOS)
                        Button("related_button", systemImage: "text.magnifyingglass") { ask(.related) }
                            .disabled(!isLoaded)
                        #endif
                    }
                    Spacer()
                    Menu("reply_button", systemImage: "arrowshape.turn.up.left") {
                        answers(account)
                        if account.mayHaveRules, let place, ![.drafts, .sent, .junk].contains(place.mailbox.role) {
                            Divider()
                            Button("rule_create", systemImage: "line.3.horizontal.decrease.circle") { isMakingRule = true }
                        }
                        #if os(iOS)
                        Divider()
                        let printed: PrintedEmail = PrintedEmail(email, allowsRemoteContent: showsRemoteContent)
                        ShareLink("share_button", item: printed, preview: SharePreview(printed.title))
                        Button("print_button", systemImage: "printer") {
                            Task {
                                do {
                                    try await printed.print()
                                } catch {
                                    actions?.error = error
                                }
                            }
                        }
                        #endif
                    }
                    .disabled(!isLoaded)  // The quoted text isn't here yet
                }
            }
        }
        .disabled(actions?.isGone(email) == true)
        .onChange(of: asked) {
            guard let asked else { return }
            ask(asked)
            self.asked = nil
        }
        .onChange(of: actions?.isGone(email)) { _, isGone in
            if isGone == true { dismiss() }
        }
        .onChange(of: actions?.flags(of: email)) { _, flags in
            if let flags { email.flags = flags }
        }
        .sheet(isPresented: $isMoving) {
            if let account, let actions, let place {
                MovePicker(account: account, current: place.mailbox) { target in
                    actions.move([email], from: place, to: .mailbox(target))
                }
            }
        }
        .sheet(isPresented: $isMakingRule) {
            if let account {
                RuleEditor(for: email, in: account) { rule, ids in
                    if place?.mailbox.role == .inbox { actions?.applied(rule, to: ids, in: account.id) }
                }
            }
        }
        #if os(iOS)
        .sheet(item: $related) { RelatedView(query: $0) }
        #endif
        .confirmationDialog("delete_title", isPresented: $isDeleting, titleVisibility: .visible) {
            Button("delete_button", role: .destructive) {
                guard let actions, let place else { return }
                actions.move([email], from: place, to: .nowhere)
            }
        }
        .task {
            actions?.opened(email)
            await load()
        }
    }

    @ViewBuilder private var status: some View {
        switch phase {
        case .loading:
            ProgressView("email_loading")
                .padding(.top, 64.0)
        case .loaded:
            Text("email_no_text")
                .foregroundStyle(.secondary)
                .padding(.top, 64.0)
        case .failed(let error):
            ContentUnavailableView {
                Label("email_failed", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: error.message)
            } actions: {
                Button("retry_button") {
                    Task { await load() }
                }
                .prominentButton()
            }
            .padding(.top, 32.0)
        }
    }
}

private extension Email {
    var formattedDate: String { (sent ?? received ?? .now).timestamp }

    /// The line above the quoted text of a reply.
    var replyIntroduction: String { String(localized: "reply_introduction \(formattedDate) \(senderName)") }

    /// The lines above a forwarded email.
    var forwardIntroduction: String {
        func list(_ addresses: [EmailAddressProtocol]) -> String { addresses.flatMap(\.addresses).map(\.description).joined(separator: ", ") }
        return String(localized: "forward_introduction \(list(from)) \(formattedDate) \(subject ?? "") \(list(to))")
    }
}

/// The subject, sender, date and recipients above an email's text.
struct EmailHeaderView: View {
    let email: Email

    private var sender: EmailAddress? { (email.from.isEmpty ? email.sender : email.from).flatMap(\.addresses).first }

    // MARK: View
    var body: some View {
        VStack(alignment: .leading, spacing: 12.0) {
            subject
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 2.0) {
                Text(verbatim: email.senderName)
                    .font(.headline)
                if let address: String = sender?.value, address != email.senderName {
                    Text(verbatim: address)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                recipients("to_header", email.to)
                recipients("cc_header", email.cc)
                if let date: Date = email.sent ?? email.received {
                    Text(verbatim: date.timestamp)
                        .accessibilityLabel(date.spoken)
                        .monospacedDigit()
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4.0)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)  // Wrap long lines instead of cutting them off
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }

    private var subject: Text {
        guard let subject: String = email.subject, !subject.isEmpty else {
            return Text("no_subject").foregroundStyle(.secondary)
        }
        return Text(verbatim: subject)
    }

    @ViewBuilder private func recipients(_ title: LocalizedStringKey, _ addresses: [EmailAddressProtocol]) -> some View {
        let names: [String] = addresses.flatMap(\.addresses).map { address in
            guard let label: String = address.label, !label.isEmpty else { return address.value }
            return label
        }
        if !names.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 4.0) {
                Text(title)
                    .foregroundStyle(.secondary)
                Text(verbatim: names.formatted(.list(type: .and, width: .narrow)))
            }
            .font(.subheadline)
        }
    }
}

#Preview("Read Email View") {
    NavigationStack {
        ReadEmailView(
            Email(
                from: [EmailAddress("ann@example.com", label: "Ann Example")],
                to: [EmailAddress("bob@example.com")],
                sent: Date(),
                subject: "Quarterly plan",
                body: EmailBody(text: "Hi Bob,\n\nThe plan is at https://example.com.\n\nAnn")
            ), place: nil)
    }
}
