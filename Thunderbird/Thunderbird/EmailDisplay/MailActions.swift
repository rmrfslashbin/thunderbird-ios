// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI

/// Changes emails: read or unread, flagged, moved or deleted.
///
/// A move can be undone. The email disappears at once, but the server is only told after a while, when the next email is
/// moved, or when the app is left. Until then, undoing is just forgetting about it, so it can't fail.
@MainActor
@Observable
final class MailActions {
    /// Where to move emails.
    enum Destination: Equatable {
        case archive, trash, junk
        /// Back to the inbox, from the junk mailbox.
        case notJunk
        case mailbox(Mailbox)
        /// Nowhere: delete them for good.
        case nowhere
    }

    /// A move that can still be undone.
    struct Pending: Identifiable {
        let id: UUID = UUID()
        let destination: Destination
        let emails: Set<Email.ID>
        fileprivate let commit: () async throws -> Void
    }

    /// - Parameters:
    ///   - loader: The list that shows the emails.
    ///   - delay: How long a move can be undone.
    init(_ loader: MailboxLoader, delay: Duration = .seconds(6)) {
        self.loader = loader
        self.delay = delay
    }

    let loader: MailboxLoader
    private(set) var pending: Pending?
    var error: Error?
    /// Goes up when the server was told about a change, so that numbers of unread emails can be read again.
    private(set) var changes: Int = 0

    private let delay: Duration
    private var timer: Task<Void, Never>?
    private var committing: Set<Email.ID> = []
    private var gone: Set<Email.ID> = []

    /// The emails to leave out of the list.
    var hidden: Set<Email.ID> { committing.union(pending?.emails ?? []) }

    /// Whether emails that answer each other follow each other in the list.
    var isGrouped: Bool = false

    /// The emails in the list, without those that are being moved.
    var emails: [Email] { isGrouped ? conversations.flatMap(\.emails) : visible }

    /// The same emails as conversations. Without grouping, each is one of its own.
    var conversations: [Conversation] { isGrouped ? Conversation.grouped(visible) : visible.map { Conversation($0) } }

    private var visible: [Email] {
        guard case .emails(let emails) = loader.content else { return [] }
        let hidden: Set<Email.ID> = hidden
        return emails.filter { !hidden.contains($0.id) }
    }

    /// The email that many places after another in the list, or before it if negative; `nil` past either end.
    func email(_ offset: Int, after email: Email) -> Email? {
        let emails: [Email] = emails
        guard let index: Int = emails.firstIndex(where: { $0.id == email.id }), emails.indices.contains(index + offset) else { return nil }
        return emails[index + offset]
    }

    /// Whether the email isn't where it was opened from anymore.
    func isGone(_ email: Email) -> Bool { hidden.contains(email.id) || gone.contains(email.id) }

    /// The flags of an email in the list.
    func flags(of email: Email) -> Set<Flag>? {
        guard case .emails(let emails) = loader.content else { return nil }
        return emails.first { $0.id == email.id }?.flags
    }

    /// Notes that emails were moved by something else than ``move(_:from:to:)``.
    func left(_ ids: Set<Email.ID>) {
        loader.remove(ids)
        gone.formUnion(ids)
        changes += 1
    }

    /// Notes that the email was opened, from wherever it is now.
    func opened(_ email: Email) {
        if !hidden.contains(email.id) { gone.remove(email.id) }
    }

    func move(_ emails: [Email], from place: MailPlace, to destination: Destination) {
        let hidden: Set<Email.ID> = hidden
        let emails: [Email] = emails.filter { !hidden.contains($0.id) }
        let groups: [(account: Account, emails: [Email])] = place.grouped(emails)
        move(Set(emails.map(\.id)), to: destination) {
            for (account, emails) in groups {
                for emails in Dictionary(grouping: emails, by: { place.mailbox(of: $0).id }).values {
                    try await Self.move(emails, from: place.mailbox(of: emails[0]), to: destination, in: account)
                }
            }
        }
    }

    private static func move(_ emails: [Email], from mailbox: Mailbox, to destination: Destination, in account: Account) async throws {
        let references: [EmailReference] = emails.map { EmailReference($0, in: account) }
        switch destination {
        case .archive: try await account.archive(emails, from: mailbox)
        case .trash: try await account.move(references, from: mailbox, to: .trash)
        case .junk: try await account.setJunk(true, for: references, from: mailbox)
        case .notJunk: try await account.setJunk(false, for: references, from: mailbox)
        case .mailbox(let target): try await account.move(references, from: mailbox, to: target)
        case .nowhere:
            for reference in references {
                try await account.delete(reference)
            }
        }
    }

    func move(_ ids: Set<Email.ID>, to destination: Destination, commit: @escaping () async throws -> Void) {
        guard !ids.isEmpty, hidden.isDisjoint(with: ids) else { return }
        commitNow()
        pending = Pending(destination: destination, emails: ids, commit: commit)
        guard destination != .nowhere else {
            commitNow()  // Asked for before, so there's nothing to undo
            return
        }
        let delay: Duration = delay
        timer = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            commitNow()
        }
    }

    func undo() {
        timer?.cancel()
        pending = nil
    }

    /// Tells the server about a move that could still be undone.
    @discardableResult func commitNow() -> Task<Void, Never>? {
        timer?.cancel()
        guard let pending else { return nil }
        committing.formUnion(pending.emails)
        self.pending = nil
        return Task {
            await withBackgroundTime {
                do {
                    try await pending.commit()
                    loader.remove(pending.emails)
                    gone.formUnion(pending.emails)
                    changes += 1
                } catch {
                    self.error = AccountError(error) ?? error  // The emails show up again
                }
                committing.subtract(pending.emails)
            }
        }
    }

    /// Adds a flag, or removes it. Shows at once, and is taken back if the server refuses.
    func set(_ flag: Flag, _ isSet: Bool, for emails: [Email], in place: MailPlace) {
        let emails: [Email] = emails.filter { $0.flags.contains(flag) != isSet }
        guard !emails.isEmpty else { return }
        let groups: [(account: Account, emails: [Email])] = place.grouped(emails)
        set(flag, isSet, for: Set(emails.map(\.id))) {
            for (account, emails) in groups {
                try await account.set(flag, isSet, for: emails.map { EmailReference($0, in: account) })
            }
        }
    }

    /// Marks an email that was opened as read, in the list and on the server.
    /// - Returns: The email as read, for whoever holds a copy of its own.
    func read(_ email: Email, in place: MailPlace) -> Email {
        set(.seen, true, for: [email], in: place)
        var email: Email = email
        email.set(.seen, true)
        return email
    }

    /// Marks everything in the mailbox as read, also what isn't in the list yet.
    func markAllRead(in place: MailPlace) {
        set(.seen, true, for: Set(emails.filter(\.isUnread).map(\.id))) {
            for account in place.accounts {
                try await account.markAllRead(in: place.mailbox)
            }
        }
    }

    @discardableResult func set(_ flag: Flag, _ isSet: Bool, for ids: Set<Email.ID>, commit: @escaping () async throws -> Void) -> Task<Void, Never> {
        loader.update(ids) { $0.set(flag, isSet) }
        return Task {
            await withBackgroundTime {
                do {
                    try await commit()
                    changes += 1
                } catch {
                    loader.update(ids) { $0.set(flag, !isSet) }
                    self.error = AccountError(error) ?? error
                }
            }
        }
    }
}

extension Email {
    mutating func set(_ flag: Flag, _ isSet: Bool) {
        if isSet {
            flags.insert(flag)
        } else {
            flags.remove(flag)
        }
    }
}

/// Lets an operation finish when the app is left while it runs.
@MainActor func withBackgroundTime(_ operation: () async -> Void) async {
    #if os(iOS)
    var id: UIBackgroundTaskIdentifier = .invalid
    id = UIApplication.shared.beginBackgroundTask {
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
    await operation()
    if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
    #else
    await operation()
    #endif
}

/// Says what was just done, and offers to undo it.
struct UndoBar: View {
    let actions: MailActions

    private func title(_ pending: MailActions.Pending) -> String {
        let title: String = title(pending.destination)
        return pending.emails.count > 1 ? String(localized: "undo_count \(title) \(pending.emails.count)") : title
    }

    private func title(_ destination: MailActions.Destination) -> String {
        switch destination {
        case .junk: String(localized: "undo_junk")
        case .notJunk: String(localized: "undo_moved \(Mailbox("INBOX", role: .inbox).displayName)")
        case .archive: String(localized: "undo_archived")
        case .trash: String(localized: "undo_trashed")
        case .mailbox(let mailbox): String(localized: "undo_moved \(mailbox.displayName)")
        case .nowhere: ""
        }
    }

    // MARK: View
    var body: some View {
        if let pending: MailActions.Pending = actions.pending {
            HStack(spacing: 16.0) {
                Text(verbatim: title(pending))
                    .lineLimit(1)
                Button("undo_button") {
                    withAnimation { actions.undo() }
                }
                .fontWeight(.semibold)
                .frame(minHeight: 44.0)
            }
            .font(.subheadline)
            .padding(.horizontal, 20.0)
            .background(.regularMaterial, in: .capsule)
            .shadow(color: .black.opacity(0.15), radius: 8.0, y: 2.0)
            .padding(.bottom, 8.0)
            .transition(.opacity)
            .onAppear {
                AccessibilityNotification.Announcement(title(pending)).post()
            }
            .id(pending.id)
        }
    }
}

/// Chooses the mailbox to move an email to.
struct MovePicker: View {
    /// - Parameters:
    ///   - account: The account whose mailboxes to show.
    ///   - current: The mailbox the email is in, which can't be chosen.
    ///   - select: Called with the chosen mailbox.
    init(account: Account, current: Mailbox, select: @escaping (Mailbox) -> Void) {
        self.account = account
        self.current = current
        self.title = "move_title"
        self.select = { mailbox, _ in select(mailbox) }
    }

    /// Chooses a folder of the person's own, for a rule to file into.
    ///
    /// - Parameter select: Called with the chosen mailbox and all of the account's.
    init(account: Account, title: LocalizedStringKey, select: @escaping (Mailbox, [Mailbox]) -> Void) {
        self.account = account
        self.current = nil
        self.title = title
        self.select = select
    }

    @Environment(\.dismiss) private var dismiss: DismissAction
    @State private var manager: FolderManager?
    @State private var mailboxes: [Mailbox] = []
    @State private var error: Error?
    private let account: Account
    private let current: Mailbox?
    private let title: LocalizedStringKey
    private let select: (Mailbox, [Mailbox]) -> Void

    private func load() async {
        error = nil
        do {
            let manager: FolderManager = FolderManager(account: account)
            mailboxes = try await account.mailboxes()
            await manager.refreshFolders(mailboxes: mailboxes)
            self.manager = manager
        } catch {
            self.error = AccountError(error) ?? error
        }
    }

    private func isExcluded(_ mailbox: Mailbox) -> Bool {
        // A rule may not lose mail, and what isn't filed is in the inbox anyway
        guard let current else { return [.inbox, .trash, .junk, .drafts, .sent].contains(mailbox.role) }
        return MailboxSelection(accountID: account.id, mailbox: mailbox).isSame(as: MailboxSelection(accountID: account.id, mailbox: current))
    }

    // MARK: View
    var body: some View {
        NavigationStack {
            List {
                if let manager {
                    ForEach(MailboxRow.rows(manager.folders, in: account.id)) { row in
                        let mailbox: Mailbox? = row.folder.mailbox.flatMap { isExcluded($0) || !$0.rights.mayAddItems ? nil : $0 }
                        MailboxRowView(
                            row: row, showsCount: false,
                            select: mailbox.map { mailbox in
                                {
                                    dismiss()
                                    select(mailbox, mailboxes)
                                }
                            })
                    }
                }
            }
            .overlay {
                if let error {
                    ContentUnavailableView {
                        Label("mailboxes_failed", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(verbatim: error.message)
                    } actions: {
                        Button("retry_button") {
                            Task { await load() }
                        }
                        .prominentButton()
                    }
                } else if manager == nil {
                    ProgressView("mailboxes_loading")
                }
            }
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("cancel_button") { dismiss() }
                }
            }
        }
        .task { await load() }
    }
}

/// Emails and what can be done with them, as buttons for a swipe, a menu or a toolbar.
struct MailActionButtons {
    let actions: MailActions
    let emails: [Email]
    let place: MailPlace
    /// Called when a button was used.
    var done: @MainActor () -> Void = {}

    @MainActor private func move(to destination: MailActions.Destination) {
        withAnimation { actions.move(emails, from: place, to: destination) }
        done()
    }

    // One unread email among them is enough, so that the first tap makes them all alike
    @MainActor var read: some View {
        let isUnread: Bool = emails.contains(where: \.isUnread)
        return Button(isUnread ? "mark_read_button" : "mark_unread_button", systemImage: isUnread ? "envelope.open" : "envelope.badge") {
            actions.set(.seen, isUnread, for: emails, in: place)
            done()
        }
    }

    @MainActor var flag: some View {
        let isFlagged: Bool = !emails.isEmpty && emails.allSatisfy { $0.hasFlag(.flagged) }
        return Button(isFlagged ? "unflag_button" : "flag_button", systemImage: isFlagged ? "flag.slash" : "flag") {
            actions.set(.flagged, !isFlagged, for: emails, in: place)
            done()
        }
    }

    @MainActor @ViewBuilder var junk: some View {
        if place.mailbox.role == .junk {
            Button("not_junk_button", systemImage: "tray.and.arrow.down") { move(to: .notJunk) }
        } else if ![.drafts, .sent].contains(place.mailbox.role) {
            Button("junk_button", systemImage: "xmark.bin") { move(to: .junk) }
        }
    }

    @MainActor @ViewBuilder var archive: some View {
        if !place.mailbox.isArchive, ![.drafts, .trash].contains(place.mailbox.role) {
            Button("archive_button", systemImage: "archivebox") {
                move(to: .archive)
            }
        }
    }

    /// The button for a quick action.
    ///
    /// - Parameter ask: Called for an action that needs an answer first, such as where to move the email.
    @MainActor @ViewBuilder func button(_ action: QuickAction, ask: @escaping (QuickAction) -> Void) -> some View {
        switch action {
        case .archive: archive
        case .trash: trash { ask(.trash) }
        case .junk: junk
        case .read: read
        case .flag: flag
        case .move, .related: Button(action.title, systemImage: action.systemImage) { ask(action) }
        }
    }

    /// - Parameter confirm: Asks before an email in the trash is deleted for good.
    @MainActor func trash(confirm: @escaping () -> Void) -> some View {
        Button(place.mailbox.role == .trash ? "delete_button" : "trash_button", systemImage: "trash", role: .destructive) {
            if place.mailbox.role == .trash {
                confirm()
            } else {
                move(to: .trash)
            }
        }
    }
}
