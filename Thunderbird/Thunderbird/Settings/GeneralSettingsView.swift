// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI

/// The app's settings: the accounts, and what the app is made from.
struct GeneralSettingsView: View {
    @Environment(AccountManager.self) private var accountManager: AccountManager
    @Environment(\.dismiss) private var dismiss: DismissAction
    @State private var editing: Account?
    @State private var removing: Account?
    @State private var isAdding: Bool = false

    private static let source: URL = URL(string: "https://github.com/rmrfslashbin/thunderbird-ios")!

    private var isRemoving: Binding<Bool> {
        Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
    }

    private var version: String {
        let info: [String: Any] = Bundle.main.infoDictionary ?? [:]
        return "\(info["CFBundleShortVersionString"] ?? "") (\(info["CFBundleVersion"] ?? ""))"
    }

    // MARK: View
    var body: some View {
        NavigationStack {
            List {
                Section("accounts_heading") {
                    ForEach(accountManager.allAccounts) { account in
                        row(account)
                    }
                    Button("add_account_header", systemImage: "plus") {
                        isAdding = true
                    }
                }
                Section {
                    LabeledContent("about_version", value: version)
                    Link("about_source", destination: Self.source)
                } header: {
                    Text("about_heading")
                } footer: {
                    Text("about_license")
                }
            }
            .navigationTitle("settings_header")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("done_button") { dismiss() }
                }
            }
            .sheet(item: $editing) { AccountView($0) }
            .sheet(isPresented: $isAdding) { AccountView() }
            .alert("account_remove_title", isPresented: isRemoving, presenting: removing) { account in
                Button("account_remove_button", role: .destructive) { accountManager.delete(account) }
                Button("cancel_button", role: .cancel) {}
            } message: { account in
                Text("account_remove_message \(account.name)")
            }
        }
    }

    private func row(_ account: Account) -> some View {
        Button {
            editing = account
        } label: {
            HStack {
                Text(verbatim: account.name)
                    .foregroundStyle(Color.primary)
                Spacer()
                Image(systemName: "chevron.forward")
                    .font(.footnote.bold())
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .swipeActions {
            Button("account_remove_button") { removing = account }
                .tint(.red)
        }
        .contextMenu {
            Button("account_remove_button", systemImage: "trash", role: .destructive) { removing = account }
        }
    }
}

#Preview("General Settings View") {
    GeneralSettingsView()
        .environment(AccountManager())
}
