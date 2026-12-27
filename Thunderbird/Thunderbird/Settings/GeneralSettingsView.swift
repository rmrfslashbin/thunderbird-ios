// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI

/// The app's settings: the accounts, and what the app is made from.
struct GeneralSettingsView: View {
    @Environment(AccountManager.self) private var accountManager: AccountManager
    @Environment(\.dismiss) private var dismiss: DismissAction
    @State private var isAdding: Bool = false
    @State private var isImporting: Bool = false

    private static let source: URL = URL(string: "https://github.com/rmrfslashbin/thunderbird-ios")!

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
                        NavigationLink(account.name) {
                            AccountSettingsView(account.id)
                        }
                    }
                    Button("add_account_header", systemImage: "plus") {
                        isAdding = true
                    }
                    #if os(iOS)
                    Button("import_title", systemImage: "qrcode.viewfinder") {
                        isImporting = true
                    }
                    #endif
                }
                #if os(iOS)
                NewMailNotificationsSection()
                RelatedSearchSection()
                #endif
                UnreadBadgeSection()
                UndoSendSection()
                Section {
                    NavigationLink("quick_actions_title") { QuickActionsView() }
                } footer: {
                    Text("quick_actions_footer")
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
            .sheet(isPresented: $isAdding) { AccountView() }
            #if os(iOS)
            .sheet(isPresented: $isImporting) { ImportView() }
            #endif
        }
    }
}

#Preview("General Settings View") {
    GeneralSettingsView()
        .environment(AccountManager())
}
