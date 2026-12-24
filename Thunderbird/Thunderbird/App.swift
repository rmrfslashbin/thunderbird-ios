// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Account
import SwiftUI

@main
struct App: SwiftUI.App {
    init() {
        OAuth2.configurations = OAuth2.Configuration.allCases
    }

    // While the app is closed. iOS decides when, and how often.
    private func refresh() async {
        UnreadBadge.scheduleRefresh()
        mailboxManager.update(accounts: accountManager.allAccounts)
        await mailboxManager.refreshMailboxes()
        UnreadBadge.show(accountManager.allAccounts.isEmpty ? 0 : mailboxManager.unreadInInboxes)
    }

    @State private var accountManager: AccountManager = AccountManager()
    @State private var mailboxManager: UnifiedMailboxManager = UnifiedMailboxManager()

    @Environment(\.scenePhase) private var scenePhase: ScenePhase

    // MARK: App
    var body: some Scene {
        WindowGroup {
            ContentView()
                .error()
                .environment(accountManager)
                .environment(mailboxManager)
                .onChange(of: accountManager.allAccounts.isEmpty ? 0 : mailboxManager.unreadInInboxes, initial: true) { _, count in
                    UnreadBadge.show(count)
                }
        }
        #if os(iOS)
        .onChange(of: scenePhase) {
            if scenePhase == .background { UnreadBadge.scheduleRefresh() }
        }
        .backgroundTask(.appRefresh(UnreadBadge.refreshTask)) {
            await refresh()
        }
        #endif
        #if os(macOS)
        .defaultSize(width: 768.0, height: 512.0)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        #endif
    }
}
