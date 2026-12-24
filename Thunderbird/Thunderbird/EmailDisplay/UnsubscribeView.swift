// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI

/// Offers to leave the mailing list that an email came from.
///
/// Nothing is sent without being asked for: the list's server is told after a question, and a message to the list is
/// opened to be sent like any other, because the sender chose who gets it and what it says.
struct UnsubscribeView: View {
    init(_ unsubscribe: Unsubscribe, email: Email, account: Account) {
        self.unsubscribe = unsubscribe
        self.email = email
        self.account = account
    }

    @Environment(\.compose) private var compose: @MainActor (OutgoingMessage) -> Void
    @Environment(\.openURL) private var openURL: OpenURLAction
    @State private var asks: Bool = false
    @State private var phase: Phase = .ready
    @State private var error: Error?
    private let unsubscribe: Unsubscribe
    private let email: Email
    private let account: Account

    private enum Phase {
        case ready, working, done
    }

    private func start() {
        switch unsubscribe {
        case .request: asks = true
        case .message(let address, let subject, let text):
            compose(OutgoingMessage(unsubscribingFrom: email, to: address, subject: subject, text: text, in: account))
        case .page(let url): openURL(url)
        }
    }

    private func request(_ url: URL) {
        phase = .working
        Task {
            do {
                try await Unsubscribe.request(url)
                phase = .done
            } catch {
                phase = .ready
                self.error = error
            }
        }
    }

    private var host: String {
        guard case .request(let url) = unsubscribe else { return "" }
        return url.host() ?? ""
    }

    // MARK: View
    var body: some View {
        HStack {
            Label(phase == .done ? "unsubscribe_done" : "unsubscribe_label", systemImage: phase == .done ? "checkmark" : "list.bullet.rectangle")
                .foregroundStyle(.secondary)
            Spacer()
            switch phase {
            case .ready:
                Button("unsubscribe_button", action: start)
                    .buttonStyle(.bordered)
            case .working: ProgressView()
            case .done: EmptyView()
            }
        }
        .font(.footnote)
        .padding(.horizontal)
        .padding(.vertical, 8.0)
        .alert("unsubscribe_title", isPresented: $asks) {
            Button("unsubscribe_button") {
                if case .request(let url) = unsubscribe { request(url) }
            }
            Button("cancel_button", role: .cancel) {}
        } message: {
            Text("unsubscribe_message \(host)")
        }
        .alert("unsubscribe_failed", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
        } message: {
            Text(verbatim: error?.message ?? "")
        }
    }
}
