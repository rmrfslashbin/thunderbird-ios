// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Account
import SwiftUI

struct ContentView: View {
    @Environment(AccountManager.self) private var accountManager: AccountManager
    @State private var isAdding: Bool = false
    @State private var isImporting: Bool = false

    // MARK: View
    var body: some View {
        ZStack {
            if accountManager.allAccounts.isEmpty {
                WelcomeScreen(isAdding: $isAdding, isImporting: $isImporting)
            } else {
                MailView()
            }
        }
        // Here and not on the welcome screen, which goes away with the first account while others may still be waiting
        .sheet(isPresented: $isAdding) {
            AccountView()
                .presentationDragIndicator(.visible)
        }
        #if os(iOS)
        .sheet(isPresented: $isImporting) { ImportView() }
        #endif
        .task {
            await accountManager.checkAndRenewExpirations()
        }
    }
}

#Preview("Content View") {
    @Previewable @State var accountManager: AccountManager = AccountManager()

    ContentView()
        .environment(accountManager)
}
