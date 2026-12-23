// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Account
import SwiftUI

/// The app's settings screen: the signed-in accounts, a way to add one, and a few miscellaneous links.
///
/// Reached from the drawer's Settings link (`DrawerView`). Tapping an account edits it with ``AccountView``; swiping or
/// holding it offers to remove it.
struct GeneralSettingsView: View {
    @Environment(AccountManager.self) private var accountManager: AccountManager
    @Environment(\.openURL) private var openURL: OpenURLAction
    @State private var editing: Account?
    @State private var removing: Account?
    @State private var isAdding: Bool = false

    private var isRemoving: Binding<Bool> {
        Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
    }

    var body: some View {
        NavigationStack {
            List {
                Section("accounts_heading") {
                    ForEach(accountManager.allAccounts) { account in
                        Button {
                            editing = account
                        } label: {
                            LabeledContent {
                                Image(systemName: "chevron.forward")
                                    .font(.footnote.bold())
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            } label: {
                                Text(verbatim: account.name)
                                    .foregroundStyle(Color.primary)
                            }
                        }
                        .swipeActions {
                            Button("account_remove_button", role: .destructive) { removing = account }
                                .tint(.red)
                        }
                        .contextMenu {
                            Button("account_remove_button", systemImage: "trash", role: .destructive) { removing = account }
                        }
                    }
                    Button("add_account_header", systemImage: "plus") {
                        isAdding = true
                    }
                }
                Section("Miscellaneous") {
                    NavigationLink("Feature Flags", destination: FeatureFlagDebugView())
                    Button(
                        "donation_support",
                        action: {
                            guard let url = URL(string: "https://www.thunderbird.net/en-US/donate/") else { return }
                            openURL(url)
                        })
                }
            }
        }
        .navigationTitle("settings_header")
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
