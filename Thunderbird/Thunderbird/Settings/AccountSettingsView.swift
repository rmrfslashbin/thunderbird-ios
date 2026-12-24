// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI

/// One account's settings: the addresses to send from, where to archive, and the way to its server settings.
///
/// Changes are saved at once, except those to the servers, which are checked by signing in first.
struct AccountSettingsView: View {
    /// - Parameter id: The account's `id`.
    init(_ id: UUID) {
        self.id = id
    }

    @Environment(AccountManager.self) private var accountManager: AccountManager
    @Environment(\.dismiss) private var dismiss: DismissAction
    @State private var editsServers: Bool = false
    @State private var isAdding: Bool = false
    @State private var isRemoving: Bool = false
    @State private var offered: [EmailAddress] = []
    private let id: UUID

    private var account: Account? { accountManager.account(for: id) }

    private func change(_ change: (inout Account) -> Void) {
        guard var account else { return }
        change(&account)
        accountManager.set(account)
    }

    private var archiveFolders: Binding<ArchiveFolders?> {
        Binding(get: { account?.archiveFolders }, set: { folders in change { $0.archiveFolders = folders } })
    }

    private func isUsed(_ address: EmailAddress) -> Bool { account?.identity(address.value) != nil }

    // MARK: View
    var body: some View {
        Form {
            if let account {
                addresses(account)
                Section {
                    Picker("archive_folders_label", selection: archiveFolders) {
                        Text("archive_folders_automatic").tag(ArchiveFolders?.none)
                        Text("archive_folders_single").tag(ArchiveFolders?.some(.single))
                        Text("archive_folders_yearly").tag(ArchiveFolders?.some(.yearly))
                        Text("archive_folders_monthly").tag(ArchiveFolders?.some(.monthly))
                    }
                } header: {
                    Text("archive_button")
                } footer: {
                    Text("archive_folders_footer")
                }
                if account.mayHaveRules {
                    Section {
                        NavigationLink {
                            RulesView(account)
                        } label: {
                            Label("rules_title", systemImage: "line.3.horizontal.decrease.circle")
                        }
                    }
                }
                Section {
                    Button("account_server_edit_configuration", systemImage: "server.rack") { editsServers = true }
                    Button("account_remove", systemImage: "trash", role: .destructive) { isRemoving = true }
                }
            }
        }
        .navigationTitle(account?.name ?? "")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .sheet(isPresented: $editsServers) { AccountView(account) }
        .sheet(isPresented: $isAdding) {
            IdentityView(EmailAddress("", label: account?.sender?.label)) { identity, isDefault, signature in
                change {
                    $0.set(identity, replacing: nil, isDefault: isDefault)
                    $0.setSignature(signature, for: identity.value)
                }
            }
        }
        .alert("account_remove_title", isPresented: $isRemoving, presenting: account) { account in
            Button("account_remove_button", role: .destructive) {
                accountManager.delete(account)
                dismiss()
            }
            Button("cancel_button", role: .cancel) {}
        } message: { account in
            Text("account_remove_message \(account.name)")
        }
        .error(
            Binding<Error?>(get: { accountManager.error }, set: { if $0 == nil { accountManager.error = nil } })
        )
        .task {
            offered = (try? await account?.offeredIdentities()) ?? []  // Only a shortcut, so no reason to complain
        }
    }

    private func addresses(_ account: Account) -> some View {
        Section {
            ForEach(account.identities) { identity in
                IdentityRow(
                    identity: identity, isDefault: account.identities.count > 1 && identity.value == account.sender?.value,
                    signature: account.signature(for: identity.value)
                ) { changed, isDefault, signature in
                    change {
                        $0.set(changed, replacing: identity.value, isDefault: isDefault)
                        $0.setSignature("", for: identity.value)  // The address may be another one now
                        $0.setSignature(signature, for: changed.value)
                    }
                }
                .deleteDisabled(identity.value == account.emailAddress?.value)  // The one that signs in
            }
            .onDelete { indices in
                change { $0.identities.remove(atOffsets: indices) }
            }
            ForEach(offered.filter { !isUsed($0) }) { identity in
                Button {
                    change { $0.set(identity, replacing: nil, isDefault: false) }
                } label: {
                    Label {
                        VStack(alignment: .leading) {
                            Text(verbatim: identity.value)
                            Text("identity_offered")
                                .font(.footnote)
                                .foregroundStyle(Color.secondary)
                        }
                    } icon: {
                        Image(systemName: "plus.circle.fill")
                    }
                }
            }
            Button("identity_add", systemImage: "plus") { isAdding = true }
        } header: {
            Text("identities_header")
        } footer: {
            Text("identities_footer")
        }
    }
}

/// An address in the list, which opens to be changed.
private struct IdentityRow: View {
    let identity: EmailAddress
    let isDefault: Bool
    let signature: String
    /// Called with the changed address, whether it's the default, and its signature.
    let save: (EmailAddress, Bool, String) -> Void

    @State private var isEditing: Bool = false

    // MARK: View
    var body: some View {
        Button {
            isEditing = true
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(verbatim: identity.value)
                        .foregroundStyle(Color.primary)
                    if let label: String = identity.label, !label.isEmpty {
                        Text(verbatim: label)
                            .font(.footnote)
                            .foregroundStyle(Color.secondary)
                    }
                }
                Spacer()
                if isDefault {
                    Text("identity_default")
                        .font(.footnote)
                        .foregroundStyle(Color.secondary)
                }
            }
        }
        .sheet(isPresented: $isEditing) {
            IdentityView(identity, isDefault: isDefault, signature: signature, save: save)
        }
    }
}

/// Edits one address to send from.
private struct IdentityView: View {
    init(_ identity: EmailAddress, isDefault: Bool = false, signature: String = "", save: @escaping (EmailAddress, Bool, String) -> Void) {
        original = identity
        wasDefault = isDefault
        self.save = save
        _address = State(initialValue: identity.value)
        _name = State(initialValue: identity.label ?? "")
        _isDefault = State(initialValue: isDefault)
        _signature = State(initialValue: signature)
    }

    @Environment(\.dismiss) private var dismiss: DismissAction
    @State private var address: String
    @State private var name: String
    @State private var isDefault: Bool
    @State private var signature: String
    private let original: EmailAddress
    private let wasDefault: Bool
    private let save: (EmailAddress, Bool, String) -> Void

    private var identity: EmailAddress { EmailAddress(address.trimmingCharacters(in: .whitespaces), label: name) }

    // MARK: View
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("account_server_settings_email_label_label", text: $name)
                        .textContentType(.name)
                    TextField("account_server_settings_email_value_label", text: $address)
                        .emailAddressInput()
                }
                Section {
                    TextEditor(text: $signature)
                        .frame(minHeight: 88.0)
                        .accessibilityLabel("identity_signature")
                } header: {
                    Text("identity_signature")
                } footer: {
                    Text("identity_signature_footer")
                }
                Section {
                    Toggle("identity_use_default", isOn: $isDefault)
                        .disabled(wasDefault)  // Another one has to take over
                } footer: {
                    Text("identity_use_default_footer")
                }
            }
            .navigationTitle(original.value.isEmpty ? "identity_add" : "identity_title")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("cancel_button", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("done_button") {
                        save(identity, isDefault, signature)
                        dismiss()
                    }
                    .disabled(!identity.value.isEmailAddress)
                }
            }
        }
    }
}
