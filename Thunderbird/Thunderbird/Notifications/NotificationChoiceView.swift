// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

#if os(iOS)
import Core
import SwiftUI

/// Which new mail is worth a notification. The mail server follows this, as part of an account's rules.
struct NotificationChoiceView: View {
    @Environment(AccountManager.self) private var accountManager: AccountManager

    private var accounts: [Account] { accountManager.allAccounts.filter(\.mayHaveRules) }

    // MARK: View
    var body: some View {
        List {
            ForEach(accounts) { NotificationChoiceSection($0) }
        }
        .overlay {
            if accounts.isEmpty {
                ContentUnavailableView("notifications_choice_none", systemImage: "bell.slash", description: Text("notifications_choice_none_text"))
            }
        }
        .navigationTitle("notifications_choice")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The choices for one account.
private struct NotificationChoiceSection: View {
    init(_ account: Account) {
        _model = State(initialValue: RulesModel(account))
    }

    @State private var model: RulesModel

    private func isChoice(_ rule: MailRule) -> Bool { rule.field == .automated && rule.isQuiet && !rule.stars }

    private var notifiesAutomated: Binding<Bool> {
        Binding {
            model.rules?.contains { isChoice($0) && $0.isOn } != true
        } set: { notifies in
            Task {
                if notifies {
                    await model.change { $0.removeAll(where: isChoice) }
                } else if model.rules?.contains(where: isChoice) == true {
                    await model.change { rules in
                        for index in rules.indices where isChoice(rules[index]) { rules[index].isOn = true }
                    }
                } else {
                    await model.add(MailRule(field: .automated, notifies: false))
                }
            }
        }
    }

    // MARK: View
    var body: some View {
        Section {
            if let problem: Error = model.problem {
                Text(verbatim: problem.message)
                Button("retry_button") {
                    Task { await model.load() }
                }
            } else if model.rules == nil {
                ProgressView("rules_loading")
            } else {
                Toggle("notifications_choice_automated", isOn: notifiesAutomated)
                    .disabled(model.isSaving)
            }
        } header: {
            Text(verbatim: model.account.name)
        } footer: {
            if model.rules != nil, model.problem == nil { Text("notifications_choice_footer") }
        }
        .error($model.error)
        .task { await model.load() }
        Section {
            NavigationLink("notifications_choice_rules") { RulesView(model.account) }
        } footer: {
            Text("notifications_choice_rules_footer")
        }
    }
}
#endif
