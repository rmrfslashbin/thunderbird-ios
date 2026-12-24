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
        case archive, trash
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

    /// The emails in the list, without those that are being moved.
    var emails: [Email] {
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

    /// Notes that the email was opened, from wherever it is now.
    func opened(_ email: Email) {
        if !hidden.contains(email.id) { gone.remove(email.id) }
    }

    func move(_ email: Email, from mailbox: Mailbox, to destination: Destination, in account: Account) {
        let reference: EmailReference = EmailReference(email, in: account)
        move(email.id, to: destination) {
            switch destination {
            case .archive: try await account.archive(email, from: mailbox)
            case .trash: try await account.move([reference], from: mailbox, to: .trash)
            case .mailbox(let target): try await account.move([reference], from: mailbox, to: target)
            case .nowhere: try await account.delete(reference)
            }
        }
    }

    func move(_ id: Email.ID, to destination: Destination, commit: @escaping () async throws -> Void) {
        guard !hidden.contains(id) else { return }
        commitNow()
        pending = Pending(destination: destination, emails: [id], commit: commit)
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
    func set(_ flag: Flag, _ isSet: Bool, for email: Email, in account: Account) {
        let reference: EmailReference = EmailReference(email, in: account)
        set(flag, isSet, for: email.id) {
            try await account.set(flag, isSet, for: [reference])
        }
    }

    @discardableResult func set(_ flag: Flag, _ isSet: Bool, for id: Email.ID, commit: @escaping () async throws -> Void) -> Task<Void, Never> {
        loader.update(id) { $0.set(flag, isSet) }
        return Task {
            await withBackgroundTime {
                do {
                    try await commit()
                    changes += 1
                } catch {
                    loader.update(id) { $0.set(flag, !isSet) }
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

    private func title(_ destination: MailActions.Destination) -> String {
        switch destination {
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
                Text(verbatim: title(pending.destination))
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
                AccessibilityNotification.Announcement(title(pending.destination)).post()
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
        self.select = select
    }

    @Environment(\.dismiss) private var dismiss: DismissAction
    @State private var manager: FolderManager?
    @State private var error: Error?
    private let account: Account
    private let current: Mailbox
    private let select: (Mailbox) -> Void

    private func load() async {
        error = nil
        do {
            let manager: FolderManager = FolderManager(account: account)
            await manager.refreshFolders(mailboxes: try await account.mailboxes())
            self.manager = manager
        } catch {
            self.error = AccountError(error) ?? error
        }
    }

    private func isCurrent(_ mailbox: Mailbox) -> Bool {
        MailboxSelection(accountID: account.id, mailbox: mailbox).isSame(as: MailboxSelection(accountID: account.id, mailbox: current))
    }

    // MARK: View
    var body: some View {
        NavigationStack {
            List {
                if let manager {
                    ForEach(MailboxRow.rows(manager.folders, in: account.id)) { row in
                        let mailbox: Mailbox? = row.folder.mailbox.flatMap { isCurrent($0) || !$0.rights.mayAddItems ? nil : $0 }
                        MailboxRowView(
                            row: row, showsCount: false,
                            select: mailbox.map { mailbox in
                                {
                                    dismiss()
                                    select(mailbox)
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
            .navigationTitle("move_title")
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

/// An email and what can be done with it, as buttons for a swipe, a menu or a toolbar.
struct MailActionButtons {
    let actions: MailActions
    let email: Email
    let mailbox: Mailbox
    let account: Account

    @MainActor var read: some View {
        Button(email.isUnread ? "mark_read_button" : "mark_unread_button", systemImage: email.isUnread ? "envelope.open" : "envelope.badge") {
            actions.set(.seen, email.isUnread, for: email, in: account)
        }
    }

    @MainActor var flag: some View {
        Button(email.hasFlag(.flagged) ? "unflag_button" : "flag_button", systemImage: email.hasFlag(.flagged) ? "flag.slash" : "flag") {
            actions.set(.flagged, !email.hasFlag(.flagged), for: email, in: account)
        }
    }

    @MainActor @ViewBuilder var archive: some View {
        if !mailbox.isArchive, ![.drafts, .trash].contains(mailbox.role) {
            Button("archive_button", systemImage: "archivebox") {
                withAnimation { actions.move(email, from: mailbox, to: .archive, in: account) }
            }
        }
    }

    /// - Parameter confirm: Asks before an email in the trash is deleted for good.
    @MainActor func trash(confirm: @escaping () -> Void) -> some View {
        Button(mailbox.role == .trash ? "delete_button" : "trash_button", systemImage: "trash", role: .destructive) {
            if mailbox.role == .trash {
                confirm()
            } else {
                withAnimation { actions.move(email, from: mailbox, to: .trash, in: account) }
            }
        }
    }
}
