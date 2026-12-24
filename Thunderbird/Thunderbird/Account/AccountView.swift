// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI

/// Adds an account, or edits one, in a sheet.
///
/// A new account starts with the email address. If the provider's settings can be found, only the password or a sign-in at
/// the provider is left; otherwise ``ServerSettingsView`` asks for the servers. The account is saved once signing in works.
struct AccountView: View {
    /// - Parameter account: The account to edit; `nil` to add one.
    init(_ account: Account? = nil) {
        original = account
        _account = State(initialValue: account ?? Account())
        _password = State(initialValue: account?.storedPassword ?? "")
    }

    /// Adds an account whose servers are known, so that signing in is all that's left.
    init(adding account: Account, password: String) {
        original = nil
        _account = State(initialValue: account)
        _password = State(initialValue: password)
        _path = State(initialValue: [.signIn])
    }

    /// The screens after the email address.
    enum Step: Hashable {
        case signIn
        case servers(isNotFound: Bool)
    }

    @Environment(AccountManager.self) private var accountManager: AccountManager
    @Environment(\.dismiss) private var dismiss: DismissAction
    @State private var account: Account
    @State private var password: String
    @State private var path: [Step] = []
    private let original: Account?

    private func signIn() async throws {
        let authorization: Authorization? = account.authenticationType == .password ? .basic(user: account.emailAddress?.value ?? "", password: password) : nil
        var account: Account = account
        do {
            try await account.verify(authorization)
        } catch {
            // Some providers take the app password they issue for IMAP, but not for JMAP. Whoever chose JMAP sees the error.
            guard account.emailProtocol == .jmap, account.server(.imap) != nil, path == [.signIn], !Task.isCancelled else { throw error }
            account.servers.removeAll { $0.serverProtocol == .jmap }
            guard (try? await account.verify(authorization)) != nil else { throw error }
        }
        account.servers.removeAll { $0.hostname.isEmpty }  // Left empty because the other protocol was chosen
        try Task.checkCancellation()  // Closed while signing in; don't add the account after all
        if let authorization {
            account.authorization = authorization
        }
        if let original, original.emailAddress?.value != account.emailAddress?.value {
            original.deleteAuthorization()  // Stored by address, so nothing would use it again
        }
        accountManager.set(account)
        if let error: AccountError = accountManager.error {
            accountManager.error = nil
            throw error
        }
        dismiss()
    }

    // MARK: View
    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if original == nil {
                    AccountAddView($account, path: $path)
                } else {
                    ServerSettingsView($account, password: $password, signIn: signIn)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("cancel_button", role: .cancel) { dismiss() }
                }
            }
            .navigationDestination(for: Step.self) { step in
                Group {
                    switch step {
                    case .signIn: AccountSignInView($account, password: $password, path: $path, signIn: signIn)
                    case .servers(let isNotFound): ServerSettingsView($account, password: $password, isNotFound: isNotFound, signIn: signIn)
                    }
                }
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
    }
}

#Preview("Account View") {
    AccountView()
        .environment(AccountManager())
}

extension Account {
    /// The stored password, or an empty string if there is none.
    var storedPassword: String {
        guard case .basic(_, let password) = authorization else { return "" }
        return password
    }

    /// Whether everything that signing in needs has been filled in.
    func isComplete(password: String) -> Bool {
        guard let incomingServer, emailAddress?.value.isEmailAddress == true, incomingServer.isComplete else { return false }
        guard outgoingServer?.hostname.isEmpty != false || outgoingServer?.isComplete == true else { return false }
        switch authenticationType {
        case .password: return !password.isEmpty
        case .oauth2: return authorization.refreshToken != nil
        case .none: return false
        }
    }
}

extension Server {
    var isComplete: Bool { !hostname.isEmpty && (1...65535).contains(port) }
}
