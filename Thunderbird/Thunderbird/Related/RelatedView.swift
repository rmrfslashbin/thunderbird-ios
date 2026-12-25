// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

#if os(iOS)
import AuthenticationServices
import Core
import SwiftUI

/// What Underveil has that is related to an email, or to words.
struct RelatedView: View {
    let query: RelatedQuery

    @Environment(AccountManager.self) private var accountManager: AccountManager
    @Environment(\.compose) private var compose: @MainActor (OutgoingMessage) -> Void
    @Environment(\.dismiss) private var dismiss: DismissAction
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession: WebAuthenticationSession
    @State private var setting: RelatedSearchSetting = .shared
    @State private var phase: Phase = .loading
    @State private var attempt: Int = 0

    private enum Phase {
        case loading, failed(Error), found(RelatedSearch.Results, [RelatedEmail.ID: Opened])
    }

    // An email in one of the app's accounts
    private struct Opened {
        let email: Email
        let mailbox: Mailbox
        let account: Account
    }

    private struct Request: Equatable {
        let isOn: Bool
        let attempt: Int
    }

    private func find() async {
        guard setting.isOn else { return }
        phase = .loading
        do {
            var results: RelatedSearch.Results = try await RelatedSearch { try await NotificationSignIn.shared.token() }.find(query)
            let opened: [RelatedEmail.ID: Opened] = await open(results.emails)
            results.emails.removeAll { isSame($0, opened[$0.id]?.email) }
            phase = .found(results, opened)
        } catch is CancellationError {
            // The view went away
        } catch {
            if !Task.isCancelled { phase = .failed(error) }
        }
    }

    // The email that was asked about, or another one of its conversation
    private func isSame(_ found: RelatedEmail, _ email: Email?) -> Bool {
        guard let own: Email = query.email else { return false }
        if let id: String = found.messageID?.withoutBrackets, own.messageID.map(\.withoutBrackets).contains(id) { return true }
        guard let email else { return false }
        return !Set(own.threadID).isDisjoint(with: email.threadID)
    }

    private func open(_ found: [RelatedEmail]) async -> [RelatedEmail.ID: Opened] {
        let ids: [String] = found.compactMap(\.serverID)
        var opened: [RelatedEmail.ID: Opened] = [:]
        for account in accountManager.allAccounts {
            for (email, mailbox) in (try? await account.emails(serverIDs: ids)) ?? [] {
                // Another account could use the same id for another email
                guard let related: RelatedEmail = found.first(where: { $0.serverID == email.id }), let id: String = related.messageID?.withoutBrackets,
                    email.messageID.map(\.withoutBrackets).contains(id)
                else { continue }
                opened[related.id] = Opened(email: email, mailbox: mailbox, account: account)
            }
        }
        return opened
    }

    // Writing replaces this sheet
    private func write(_ message: OutgoingMessage) {
        dismiss()
        Task {
            try? await Task.sleep(for: .milliseconds(600))  // Another sheet can't come before this one is gone
            compose(message)
        }
    }

    @ViewBuilder private func row(_ email: RelatedEmail, _ opened: Opened?) -> some View {
        if let opened {
            NavigationLink {
                ReadEmailView(opened.email, place: MailPlace(opened.mailbox, in: [opened.account]))
            } label: {
                EmailCellView(email: opened.email)
            }
        } else {
            VStack(alignment: .leading, spacing: 2.0) {
                Text(verbatim: email.sender)
                    .lineLimit(1)
                Text(verbatim: email.subject)
                    .font(.subheadline)
                    .lineLimit(2)
                if let date: Date = email.date {
                    Text(verbatim: date.timestamp)
                        .accessibilityLabel(date.spoken)
                        .font(.caption)
                        .monospacedDigit()
                }
            }
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private func section(_ title: LocalizedStringKey, _ items: [RelatedItem]) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { item in
                    NavigationLink {
                        RelatedItemView(item: item)
                    } label: {
                        RelatedItemCell(item: item)
                    }
                }
            }
        }
    }

    private func list(_ results: RelatedSearch.Results, _ opened: [RelatedEmail.ID: Opened]) -> some View {
        List {
            if !results.emails.isEmpty {
                Section {
                    ForEach(results.emails) { row($0, opened[$0.id]) }
                } header: {
                    Text("related_mail")
                } footer: {
                    if results.emails.contains(where: { opened[$0.id] == nil }) { Text("related_mail_elsewhere") }
                }
            }
            section("related_tasks", results.items(.task))
            section("related_notes", results.items(.note))
            section("related_files", results.items(.file))
            section("related_people", results.items(.person))
            if !results.missing.isEmpty {
                Section {
                    Button("retry_button") { attempt += 1 }
                } header: {
                    Text("related_incomplete")
                } footer: {
                    Text("related_missing \(results.missing.map(\.name).formatted())")
                }
            }
        }
    }

    @ViewBuilder private func failed(_ error: Error) -> some View {
        ContentUnavailableView {
            Label("related_failed", systemImage: "exclamationmark.triangle")
        } description: {
            Text(verbatim: error.relatedMessage)
        } actions: {
            if error.needsSignIn {
                Button("notifications_sign_in") {
                    Task {
                        await setting.turnOn(webAuthenticationSession, again: true)
                        attempt += 1
                    }
                }
                .prominentButton()
            } else {
                Button("retry_button") { attempt += 1 }
                    .prominentButton()
            }
        }
    }

    private var offer: some View {
        ContentUnavailableView {
            Label("related_off", systemImage: "text.magnifyingglass")
        } description: {
            Text(setting.problem.map { "related_sign_in_failed \($0)" } ?? "related_off_text")
        } actions: {
            Button("related_turn_on") {
                Task { await setting.turnOn(webAuthenticationSession) }
            }
            .prominentButton()
            .disabled(setting.isWorking)
        }
    }

    // MARK: View
    var body: some View {
        NavigationStack {
            Group {
                if !setting.isOn {
                    offer
                } else {
                    switch phase {
                    case .loading:
                        ProgressView("related_loading")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    case .failed(let error):
                        failed(error)
                    case .found(let results, _) where results.isEmpty:
                        if let problem: Error = results.problem {
                            failed(problem)
                        } else {
                            ContentUnavailableView("related_none", systemImage: "text.magnifyingglass", description: Text("related_none_text"))
                        }
                    case .found(let results, let opened):
                        list(results, opened)
                    }
                }
            }
            .navigationTitle("related_title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("done_button") { dismiss() }
                }
            }
        }
        .environment(\.compose) { write($0) }
        .task(id: Request(isOn: setting.isOn, attempt: attempt)) { await find() }
    }
}

/// A row for something that isn't an email.
private struct RelatedItemCell: View {
    let item: RelatedItem

    // MARK: View
    var body: some View {
        VStack(alignment: .leading, spacing: 2.0) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: item.title)
                    .lineLimit(2)
                if item.isDone {
                    Spacer()
                    Image(systemName: "checkmark.circle")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("related_done")
                }
            }
            if !item.detail.isEmpty {
                Text(verbatim: item.detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// All there is to know about something that isn't an email.
private struct RelatedItemView: View {
    let item: RelatedItem

    @Environment(\.openURL) private var openURL: OpenURLAction

    // MARK: View
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12.0) {
                Text(verbatim: item.title)
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                if !item.detail.isEmpty {
                    Text(verbatim: item.detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if item.text != item.title, !item.text.isEmpty {
                    Text(verbatim: item.text)
                }
                if let url: URL = item.url {
                    Button("related_task_open", systemImage: "arrow.up.forward.app") { openURL(url) }
                        .buttonStyle(.bordered)
                        .padding(.top, 8.0)
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}

private extension Error {
    private var isSignedOut: Bool {
        guard case .signedOut = self as? NotificationSignIn.Failure else { return false }
        return true
    }

    var needsSignIn: Bool {
        guard case .refused = self as? RelatedSearch.Failure else { return isSignedOut }
        return true
    }

    var relatedMessage: String {
        if isSignedOut { return String(localized: "related_signed_out") }
        return switch self as? RelatedSearch.Failure {
        case .refused: String(localized: "related_refused")
        case .unexpectedAnswer: String(localized: "related_unexpected")
        case nil: message
        }
    }
}

private extension RelatedSearch.Part {
    var name: String {
        switch self {
        case .mail: String(localized: "related_mail")
        case .tasks: String(localized: "related_tasks")
        case .notes: String(localized: "related_notes")
        case .files: String(localized: "related_files")
        case .people: String(localized: "related_people")
        }
    }
}

private extension String {
    /// A message's id, which some write in angle brackets.
    var withoutBrackets: String { trimmingCharacters(in: CharacterSet(charactersIn: "<> ")) }
}
#endif
