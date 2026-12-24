// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI

/// The event that came with an email, and the buttons to answer the invitation or to keep the event.
struct InvitationView: View {
    let email: Email
    let account: Account

    @State private var phase: Phase = .loading
    @State private var error: Error?

    private enum Phase {
        case loading, none, failed(Error)
        case loaded(Invitation, isSaving: Bool)
    }

    private func load() async {
        phase = .loading
        do {
            phase = try await account.invitation(in: email).map { .loaded($0, isSaving: false) } ?? .none
        } catch is CancellationError {
            // The reader was closed
        } catch {
            phase = .failed(AccountError(error) ?? error)
        }
    }

    private func change(_ invitation: Invitation, _ change: @escaping @Sendable () async throws -> Invitation) {
        phase = .loaded(invitation, isSaving: true)
        Task {
            do {
                phase = .loaded(try await change(), isSaving: false)
            } catch {
                phase = .loaded(invitation, isSaving: false)
                self.error = AccountError(error) ?? error
            }
        }
    }

    // MARK: View
    var body: some View {
        Group {
            switch phase {
            case .loading:
                ProgressView()
                    .accessibilityLabel("invitation_loading")
                    .frame(maxWidth: .infinity)
                    .padding()
            case .none: EmptyView()
            case .failed(let error):
                VStack(alignment: .leading, spacing: 8.0) {
                    Label("invitation_unavailable", systemImage: "exclamationmark.triangle")
                    Text(verbatim: error.message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("retry_button") {
                        Task { await load() }
                    }
                    .buttonStyle(.bordered)
                }
                .card()
            case .loaded(let invitation, let isSaving):
                VStack(alignment: .leading, spacing: 12.0) {
                    EventDetails(event: invitation.event)
                    choices(invitation)
                        .disabled(isSaving)
                }
                .card()
            }
        }
        .task { await load() }
        .alert("invitation_failed", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
        } message: {
            Text(verbatim: error?.message ?? "")
        }
    }

    @ViewBuilder private func choices(_ invitation: Invitation) -> some View {
        switch invitation.choice {
        case .answer(let current):
            ViewThatFits(in: .horizontal) {
                HStack { answers(invitation, current) }
                VStack(alignment: .leading) { answers(invitation, current) }
            }
        case .add:
            Button("invitation_add", systemImage: "calendar.badge.plus") {
                change(invitation) { [account] in try await account.add(invitation) }
            }
            .buttonStyle(.bordered)
        case .added: note("invitation_added", "checkmark")
        case .cancelled: note("invitation_cancelled", "calendar.badge.exclamationmark")
        case .outdated: note("invitation_outdated", "clock.arrow.circlepath")
        case .none: note("invitation_occurrence", "repeat")
        }
    }

    private func note(_ text: LocalizedStringKey, _ systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    private func answers(_ invitation: Invitation, _ current: CalendarEvent.Answer?) -> some View {
        ForEach(CalendarEvent.Answer.allCases, id: \.self) { answer in
            let isCurrent: Bool = answer == current
            if isCurrent {
                Button {
                    // It was sent already
                } label: {
                    Label(answer.title(isGiven: true), systemImage: "checkmark")
                }
                .buttonStyle(.borderedProminent)
                .accessibilityAddTraits(.isSelected)
            } else {
                Button(answer.title(isGiven: false)) {
                    change(invitation) { [account] in try await account.answer(answer, to: invitation) }
                }
                .buttonStyle(.bordered)
            }
        }
        .lineLimit(1)
    }
}

/// What an event is, when, where, and who invites.
private struct EventDetails: View {
    let event: CalendarEvent

    private func row(_ systemImage: String, @ViewBuilder _ content: () -> some View) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2.0, content: content)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
        }
        .font(.subheadline)
    }

    @ViewBuilder private var time: some View {
        if let start: Date = event.startDate, let end: Date = event.endDate {
            if event.isAllDay {
                let last: Date = Calendar(identifier: .gregorian).date(byAdding: .day, value: -1, to: end) ?? start
                Text(verbatim: start.day)
                if last > start { Text("invitation_until \(last.day)") }
                Text("invitation_all_day")
                    .foregroundStyle(.secondary)
            } else {
                Text(verbatim: start.timestamp)
                    .accessibilityLabel(start.spoken)
                if end > start {
                    Text("invitation_until \(end.timestamp)")
                        .accessibilityLabel("invitation_until \(end.spoken)")
                        .foregroundStyle(.secondary)
                }
            }
        }
        if event.isRepeated {
            Text("invitation_repeats")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: View
    var body: some View {
        VStack(alignment: .leading, spacing: 8.0) {
            Group {
                if let title: String = event.title, !title.isEmpty {
                    Text(verbatim: title)
                } else {
                    Text("invitation_untitled")
                }
            }
            .font(.headline)
            .strikethrough(event.isCancelled)
            row("calendar") { time }
                .monospacedDigit()
            if let location: String = event.location {
                row("mappin.and.ellipse") { Text(verbatim: location) }
            }
            if let organizer: String = event.organizer?.name ?? event.organizer?.address, !organizer.isEmpty {
                row("person") { Text("invitation_from \(organizer)") }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }
}

private extension CalendarEvent.Answer {
    func title(isGiven: Bool) -> LocalizedStringKey {
        switch self {
        case .accepted: isGiven ? "invitation_accepted" : "invitation_accept"
        case .tentative: "invitation_tentative"
        case .declined: isGiven ? "invitation_declined" : "invitation_decline"
        }
    }
}

private extension View {
    func card() -> some View {
        padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12.0))
            .padding(.horizontal)
            .padding(.bottom)
    }
}
