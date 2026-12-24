// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI

/// Edits an account's address, servers and credential.
struct ServerSettingsView: View {
    /// - Parameter isNotFound: Whether to say that the provider's settings couldn't be found.
    init(_ account: Binding<Account>, password: Binding<String>, isNotFound: Bool = false, signIn: @escaping () async throws -> Void) {
        _account = account
        _password = password
        self.isNotFound = isNotFound
        self.signIn = signIn
    }

    @Binding private var account: Account
    @Binding private var password: String
    @State private var jmapServer: Server?  // To go back to after choosing IMAP
    private let isNotFound: Bool
    private let signIn: () async throws -> Void

    private var name: Binding<String> {
        Binding(
            get: { account.emailAddress?.label ?? "" },
            set: { account.setIdentity(address: account.emailAddress?.value ?? "", name: $0) })
    }

    private var address: Binding<String> {
        Binding(
            get: { account.emailAddress?.value ?? "" },
            set: { account.setIdentity(address: $0, name: account.emailAddress?.label ?? "") })
    }

    private func server(_ serverProtocol: ServerProtocol) -> Binding<Server> {
        Binding(
            get: { account.server(serverProtocol) ?? .standard(serverProtocol) },
            set: { server in
                account.servers.removeAll { $0.serverProtocol == serverProtocol }
                account.servers.append(server)
                account.servers.sort { $0.serverProtocol.rawValue < $1.serverProtocol.rawValue }  // SMTP last
            })
    }

    // An account with a JMAP server uses that, and keeps the others for when IMAP is chosen again
    private var emailProtocol: Binding<Account.EmailProtocol> {
        Binding(
            get: { account.emailProtocol },
            set: { emailProtocol in
                guard emailProtocol != account.emailProtocol else { return }
                let authenticationType: AuthenticationType = account.authenticationType
                switch emailProtocol {
                case .jmap:
                    server(.jmap).wrappedValue = jmapServer ?? .standard(.jmap)
                case .imap:
                    jmapServer = account.server(.jmap)
                    account.servers.removeAll { $0.serverProtocol == .jmap }
                    server(.imap).wrappedValue = server(.imap).wrappedValue
                    server(.smtp).wrappedValue = server(.smtp).wrappedValue
                }
                account.authenticationType = authenticationType
            })
    }

    // MARK: View
    var body: some View {
        SignInForm(account, password: password, signIn: signIn) {
            Section {
                TextField("account_server_settings_email_label_label", text: name)
                    .textContentType(.name)
                TextField("account_server_settings_email_value_label", text: address)
                    .emailAddressInput()
            } header: {
                if isNotFound {
                    Text("account_not_found")
                        .textCase(nil)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .padding(.bottom, 8.0)
                }
            }
            CredentialSection($account, password: $password)
            if account.authenticationType != .oauth2 {
                Section {
                    Picker("account_protocol_label", selection: emailProtocol) {
                        ForEach([Account.EmailProtocol.imap, .jmap]) { emailProtocol in
                            Text(verbatim: "\(emailProtocol)").tag(emailProtocol)
                        }
                    }
                } footer: {
                    Text("account_jmap_footer")
                }
            }
            switch account.emailProtocol {
            case .jmap:
                ServerSection("account_mail_server_label", server: server(.jmap))
            case .imap:
                ServerSection("account_incoming_server_label", server: server(.imap))
                ServerSection("account_outgoing_server_label", server: server(.smtp))
            }
        }
        .navigationTitle("edit_account_header")
    }
}

/// How to sign in: with a password, or at the provider.
struct CredentialSection: View {
    init(_ account: Binding<Account>, password: Binding<String>, autofocus: Bool = false) {
        _account = account
        _password = password
        self.autofocus = autofocus
        _offersOAuth = State(initialValue: account.wrappedValue.authenticationType == .oauth2)
    }

    @Binding private var account: Account
    @Binding private var password: String
    @State private var offersOAuth: Bool
    @State private var error: Error?
    @FocusState private var isFocused: Bool
    private let autofocus: Bool

    // MARK: View
    var body: some View {
        Section {
            if offersOAuth {
                Picker("account_server_settings_authentication_label", selection: $account.authenticationType) {
                    Text("account_sign_in_provider").tag(AuthenticationType.oauth2)
                    Text("account_server_settings_authentication_password_cleartext").tag(AuthenticationType.password)
                }
            }
            if account.authenticationType == .oauth2 {
                OAuthButton($account, error: $error)
            } else {
                SecureField("account_server_settings_authentication_password_cleartext", text: $password)
                    .textContentType(.password)
                    .submitLabel(.go)
                    .focused($isFocused)
            }
        } footer: {
            if let error {
                Text(verbatim: error.message)
                    .foregroundStyle(.red)
            } else if account.authenticationType != .oauth2 {
                Text("account_password_footer")
            }
        }
        .onAppear {
            if account.authenticationType == .none {
                account.authenticationType = .password
            }
            isFocused = autofocus && account.authenticationType == .password
        }
    }
}

/// One server's address, security, port and user name.
struct ServerSection: View {
    init(_ title: LocalizedStringKey, server: Binding<Server>) {
        self.title = title
        _server = server
    }

    @Binding private var server: Server
    private let title: LocalizedStringKey

    private var hostname: Binding<String> {
        Binding(
            get: { server.hostname },
            set: { server.hostname = $0.trimmingCharacters(in: .whitespacesAndNewlines) })
    }

    // Text, because a number field only reports its value when editing ends, and shows 993 with separators as "1,993"
    private var port: Binding<String> {
        Binding(
            get: { server.port > 0 ? String(server.port) : "" },
            set: { server.port = Int($0.filter(\.isASCII).filter(\.isNumber).prefix(5)) ?? 0 })
    }

    private var connectionSecurity: Binding<Server.ConnectionSecurity> {
        Binding(
            get: { server.connectionSecurity },
            set: { server.setConnectionSecurity($0) })
    }

    // MARK: View
    var body: some View {
        Section {
            LabeledContent("account_server_settings_server_label") {
                TextField("account_server_settings_server_label", text: hostname, prompt: Text(verbatim: "mail.example.com"))
                    .serverNameInput()
            }
            if server.serverProtocol != .jmap {  // Always uses HTTPS
                Picker("account_server_settings_security_label", selection: connectionSecurity) {
                    Text(verbatim: "TLS").tag(Server.ConnectionSecurity.tls)
                    Text(verbatim: "STARTTLS").tag(Server.ConnectionSecurity.startTLS)
                    Text("account_security_none").tag(Server.ConnectionSecurity.none)
                }
            }
            LabeledContent("account_server_settings_port_label") {
                TextField("account_server_settings_port_label", text: port)
                    #if os(iOS)
                .keyboardType(.numberPad)
                    #endif
            }
            LabeledContent("account_server_settings_username_label") {
                TextField("account_server_settings_username_label", text: $server.username, prompt: Text("account_server_settings_email_value_label"))
                    .serverNameInput()
            }
        } header: {
            Text(title)
        } footer: {
            if server.connectionSecurity == .none {
                Label("account_security_none_warning", systemImage: "lock.open.fill")
                    .foregroundStyle(.red)
            }
        }
        .multilineTextAlignment(.trailing)
    }
}

extension Server {
    /// Changes the security, and the port with it unless someone chose another port than the usual one.
    mutating func setConnectionSecurity(_ connectionSecurity: ConnectionSecurity) {
        if port == 0 || port == serverProtocol.standardPort(self.connectionSecurity) {
            port = serverProtocol.standardPort(connectionSecurity)
        }
        self.connectionSecurity = connectionSecurity
    }
}

private extension Account {
    /// Changes the first identity, and the account's name if it is the address.
    mutating func setIdentity(address: String, name: String) {
        if self.name.isEmpty || self.name == emailAddress?.value {
            self.name = address
        }
        for index in servers.indices where servers[index].username == emailAddress?.value {
            servers[index].username = address
        }
        let identity: EmailAddress = EmailAddress(address, label: name.isEmpty ? nil : name)
        identities = [identity] + identities.dropFirst()
    }
}
