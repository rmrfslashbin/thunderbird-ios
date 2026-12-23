// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI

/// Signs in to an account whose server settings were found.
struct AccountSignInView: View {
    init(_ account: Binding<Account>, password: Binding<String>, path: Binding<[AccountView.Step]>, signIn: @escaping () async throws -> Void) {
        _account = account
        _password = password
        _path = path
        self.signIn = signIn
    }

    @Binding private var account: Account
    @Binding private var password: String
    @Binding private var path: [AccountView.Step]
    private let signIn: () async throws -> Void

    // MARK: View
    var body: some View {
        SignInForm(account, password: password, signIn: signIn) {
            Section {
                LabeledContent("account_server_settings_email_value_label", value: account.emailAddress?.value ?? "")
                if let server: Server = account.incomingServer {
                    LabeledContent("account_server_settings_server_label", value: server.hostname)
                }
            }
            CredentialSection($account, password: $password, autofocus: true)
            Section {
                Button("account_server_edit_configuration") {
                    path.append(.servers(isNotFound: false))
                }
            }
        }
        .navigationTitle("auto_account_header")
    }
}

/// A form with a Sign In button that shows why signing in didn't work.
struct SignInForm<Content: View>: View {
    init(_ account: Account, password: String, signIn: @escaping () async throws -> Void, @ViewBuilder content: () -> Content) {
        self.account = account
        self.password = password
        self.signIn = signIn
        self.content = content()
    }

    @State private var error: Error?
    @State private var task: Task<Void, Never>?
    private let account: Account
    private let password: String
    private let signIn: () async throws -> Void
    private let content: Content

    private func start() {
        guard task == nil, account.isComplete(password: password) else { return }
        error = nil
        task = Task {
            do {
                try await signIn()
            } catch {
                if !Task.isCancelled {
                    self.error = error
                    AccessibilityNotification.Announcement(error.message).post()
                }
            }
            task = nil
        }
    }

    // MARK: View
    var body: some View {
        Form {
            if let error {
                Section {
                    Label {
                        Text(verbatim: error.message)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }
            content
        }
        .disabled(task != nil)
        .onSubmit(start)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if task != nil {
                    ProgressView()
                        .accessibilityLabel("account_signing_in")
                } else {
                    Button("account_oauth_sign_in_button", action: start)
                        .disabled(!account.isComplete(password: password))
                }
            }
        }
        .onDisappear {
            task?.cancel()
        }
    }
}
