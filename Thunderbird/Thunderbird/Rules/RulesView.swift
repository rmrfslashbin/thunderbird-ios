// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/
import Core
import SwiftUI

/// The rules that the mail server follows for an account's new mail.
struct RulesView: View {
    init(_ account: Account) {
        _model = State(initialValue: RulesModel(account))
    }

    @State private var model: RulesModel
    @State private var edited: MailRule?

    private func change(_ change: @escaping (inout [MailRule]) -> Void) {
        Task { await model.change(change) }
    }

    private func isOn(_ rule: MailRule) -> Binding<Bool> {
        Binding(get: { rule.isOn }) { isOn in
            change { rules in
                guard let index: Int = rules.firstIndex(where: { $0.id == rule.id }) else { return }
                rules[index].isOn = isOn
            }
        }
    }

    // MARK: View
    var body: some View {
        List {
            if let rules: [MailRule] = model.rules {
                Section {
                    ForEach(rules) { rule in
                        row(rule)
                    }
                    .onMove { source, target in change { $0.move(fromOffsets: source, toOffset: target) } }
                    .onDelete { indices in change { $0.remove(atOffsets: indices) } }
                    Button("rule_add", systemImage: "plus") { edited = MailRule() }
                } footer: {
                    Text("rules_footer")
                }
            }
        }
        .disabled(model.isSaving)
        .overlay {
            if let problem: Error = model.problem {
                ContentUnavailableView {
                    Label("rules_failed", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: problem.message)
                } actions: {
                    Button("retry_button") {
                        Task { await model.load() }
                    }
                    .prominentButton()
                }
            } else if model.rules == nil {
                ProgressView("rules_loading")
            }
        }
        .navigationTitle("rules_title")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.rules?.isEmpty == false { EditButton() }
        }
        #endif
        .sheet(item: $edited) { RuleEditor($0, model: model) }
        .error($model.error)
        .task { await model.load() }
    }

    private func row(_ rule: MailRule) -> some View {
        HStack {
            Button {
                edited = rule
            } label: {
                VStack(alignment: .leading, spacing: 2.0) {
                    if rule.value.isEmpty {
                        Text(rule.field.title)
                            .foregroundStyle(Color.primary)
                    } else {
                        Text(rule.field.title)
                            .font(.footnote)
                            .foregroundStyle(Color.secondary)
                        Text(verbatim: rule.value)
                            .foregroundStyle(Color.primary)
                    }
                    Text(verbatim: rule.summary)
                        .font(.footnote)
                        .foregroundStyle(Color.secondary)
                    if model.isFolderMissing(rule) {
                        Label("rule_folder_missing", systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(Color.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Toggle(isOn: isOn(rule)) { rule.value.isEmpty ? Text(rule.field.title) : Text(verbatim: rule.value) }
                .labelsHidden()
        }
    }
}
