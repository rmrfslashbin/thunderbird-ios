// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI

/// Asks for a name and email address, and looks up the provider's server settings.
struct AccountAddView: View {
    init(_ account: Binding<Account>, path: Binding<[AccountView.Step]>) {
        _account = account
        _path = path
    }

    private enum Field {
        case name, address
    }

    @Binding private var account: Account
    @Binding private var path: [AccountView.Step]
    @State private var name: String = ""
    @State private var address: String = ""
    @State private var isSearching: Bool = false
    @State private var isImporting: Bool = false
    @Environment(\.dismiss) private var dismiss: DismissAction
    @FocusState private var focus: Field?

    private var isReady: Bool { address.isEmailAddress && !isSearching }

    private func find() async {
        guard isReady else { return }
        isSearching = true
        defer { isSearching = false }
        let new: Account = Account(EmailAddress(address, label: name.isEmpty ? nil : name))
        if let found: Account = try? await new.configured(), found.incomingServer != nil {
            account = found
            path = [.signIn]
        } else if !Task.isCancelled {
            account = new
            account.servers = [.standard(.imap), .standard(.smtp)]
            path = [.servers(isNotFound: true)]
        }
    }

    // MARK: View
    var body: some View {
        Form {
            Section {
                TextField("account_server_settings_email_label_label", text: $name)
                    .textContentType(.name)
                    .submitLabel(.next)
                    .focused($focus, equals: .name)
                    .onSubmit { focus = .address }
                TextField("account_server_settings_email_value_label", text: $address)
                    .emailAddressInput()
                    .submitLabel(.continue)
                    .focused($focus, equals: .address)
                    .onSubmit {
                        Task { await find() }
                    }
            } footer: {
                Text("account_add_footer")
            }
            #if os(iOS)
            Section {
                Button("import_title", systemImage: "qrcode.viewfinder") { isImporting = true }
            } footer: {
                Text("import_footer")
            }
            #endif
        }
        .disabled(isSearching)
        #if os(iOS)
        .sheet(isPresented: $isImporting) {
            ImportView { dismiss() }
        }
        #endif
        .navigationTitle("add_account_header")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if isSearching {
                    ProgressView()
                        .accessibilityLabel("account_searching")
                } else {
                    Button("next_button") {
                        Task { await find() }
                    }
                    .disabled(!isReady)
                }
            }
        }
        .onAppear {
            focus = name.isEmpty ? .name : .address
        }
    }
}

extension View {
    func emailAddressInput() -> some View {
        textContentType(.emailAddress)
            .serverNameInput()
            #if os(iOS)
        .keyboardType(.emailAddress)
            #endif
    }

    /// Leaves names that computers read as they were typed.
    func serverNameInput() -> some View {
        autocorrectionDisabled()
            #if os(iOS)
        .textInputAutocapitalization(.never)
        .keyboardType(.URL)
            #endif
    }
}

extension Server {
    /// A server to fill in, with the usual security and port.
    static func standard(_ serverProtocol: ServerProtocol) -> Self {
        let connectionSecurity: ConnectionSecurity = serverProtocol.defaultConnectionSecurity
        return Self(
            serverProtocol, connectionSecurity: connectionSecurity, authenticationType: .password, port: serverProtocol.standardPort(connectionSecurity))
    }
}
