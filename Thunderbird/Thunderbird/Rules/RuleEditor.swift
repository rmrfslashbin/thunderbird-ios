// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/
import Core
import SwiftUI

/// Creates or changes a rule. After saving, it offers to do the same to the mail that is already in the inbox.
struct RuleEditor: View {
    /// - Parameters:
    ///   - rule: The rule to change, or a new one.
    ///   - model: The rules of the account.
    init(_ rule: MailRule, model: RulesModel) {
        _rule = State(initialValue: rule)
        _model = State(initialValue: model)
        isNew = model.rules?.contains { $0.id == rule.id } != true
        email = nil
        applied = { _, _ in }
    }

    /// Creates a rule for emails like another.
    ///
    /// - Parameter applied: Called with the rule and the emails in the inbox that it was applied to.
    init(for email: Email, in account: Account, applied: @escaping @MainActor (MailRule, Set<String>) -> Void) {
        _rule = State(initialValue: MailRule())
        _model = State(initialValue: RulesModel(account))
        isNew = true
        self.email = email
        self.applied = applied
    }

    @Environment(\.dismiss) private var dismiss: DismissAction
    @State private var rule: MailRule
    @State private var model: RulesModel
    @State private var suggestions: [MailRule.Field: String] = [:]
    @State private var isChoosingFolder: Bool = false
    @State private var isWorking: Bool = false
    @State private var matches: [String] = []
    @State private var isOffering: Bool = false
    @State private var error: Error?
    private let isNew: Bool
    private let email: Email?
    private let applied: @MainActor (MailRule, Set<String>) -> Void

    private var field: Binding<MailRule.Field> {
        Binding(get: { rule.field }) { field in
            // What was typed stays, unless it only came from the email
            if rule.value.isEmpty || rule.value == suggestions[rule.field] { rule.value = suggestions[field] ?? "" }
            rule.field = field
        }
    }

    // Another rule would have kept quiet about what this one matches
    private var isUsefulException: Bool {
        rule.isException && model.rules?.contains { $0.id != rule.id && $0.isOn && !$0.notifies } == true
    }

    private func load() async {
        if model.rules == nil { await model.load() }
        guard let email, suggestions.isEmpty, let traits: EmailTraits = try? await model.account.traits(of: email) else { return }
        let own: Set<String> = Set(model.account.identities.map { $0.value.lowercased() })
        for field in MailRule.Field.allCases { suggestions[field] = field.suggestion(traits, own: own) }
        guard rule.value.isEmpty else { return }
        rule.field = suggestions[.list] == nil ? .sender : .list
        rule.value = suggestions[rule.field] ?? ""
    }

    private func save() async {
        isWorking = true
        defer { isWorking = false }
        var rule: MailRule = rule
        rule.value = rule.condition ?? rule.value
        let isSaved: Bool
        if isNew {
            isSaved = await model.add(rule)
        } else {
            isSaved = await model.change { rules in
                guard let index: Int = rules.firstIndex(where: { $0.id == rule.id }) else { return }
                rules[index] = rule
            }
        }
        guard isSaved else { return }
        self.rule = rule
        // The rule is saved, so a problem from here on only means that there is no offer
        matches = rule.isOn && (rule.folder != nil || rule.marksRead || rule.stars) ? (try? await model.account.emails(matching: rule)) ?? [] : []
        if matches.isEmpty { dismiss() } else { isOffering = true }
    }

    private func apply() async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await model.account.apply(rule, to: matches)
            applied(rule, Set(matches))
            dismiss()
        } catch {
            self.error = AccountError(error) ?? error
        }
    }

    // MARK: View
    var body: some View {
        NavigationStack {
            Group {
                if let problem: Error = model.problem {
                    ContentUnavailableView {
                        Label("rules_failed", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(verbatim: problem.message)
                    }
                } else if model.rules == nil {
                    ProgressView("rules_loading")
                } else {
                    form
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(isNew ? "rule_new" : "rule_edit")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("cancel_button") { dismiss() }
                        .disabled(isWorking)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isWorking {
                        ProgressView()
                    } else {
                        Button("save_button") {
                            Task { await save() }
                        }
                        .disabled(!(rule.isComplete || isUsefulException) || model.rules == nil)
                    }
                }
            }
        }
        .interactiveDismissDisabled(isWorking)
        .sheet(isPresented: $isChoosingFolder) {
            MovePicker(account: model.account, title: "rule_folder") { mailbox, mailboxes in rule.folder = mailboxes.rulePath(of: mailbox) }
        }
        .alert("rule_apply_title", isPresented: $isOffering) {
            Button("rule_apply_button \(matches.count)") {
                Task { await apply() }
            }
            Button("rule_apply_no", role: .cancel) { dismiss() }
        } message: {
            Text("rule_apply_text \(matches.count)")
        }
        .error($error)
        .error($model.error)
        .task { await load() }
    }

    private var form: some View {
        Form {
            Section {
                Picker("rule_field", selection: field) {
                    ForEach(MailRule.Field.allCases) { Text($0.title).tag($0) }
                }
                if rule.field != .automated {
                    TextField("rule_value", text: $rule.value)
                        .serverNameInput()
                }
            } header: {
                Text("rule_if")
            } footer: {
                if rule.field == .automated {
                    Text("rule_automated_footer")
                } else if !rule.value.isEmpty, rule.condition == nil {
                    Text(rule.field == .sender || rule.field == .recipient ? "rule_value_address" : "rule_value_name")
                } else if rule.field == .domain {
                    Text("rule_domain_footer")
                }
            }
            Section {
                Button {
                    isChoosingFolder = true
                } label: {
                    LabeledContent("rule_folder") {
                        if let folder: String = rule.folder { Text(verbatim: folder) } else { Text("rule_folder_none") }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if rule.folder != nil {
                    Button("rule_folder_clear") { rule.folder = nil }
                }
                Toggle("rule_marks_read", isOn: $rule.marksRead)
                Toggle("rule_stars", isOn: $rule.stars)
                Toggle("rule_notifies", isOn: Binding(get: { rule.notifies && !rule.marksRead }, set: { rule.notifies = $0 }))
                    .disabled(rule.marksRead)
            } header: {
                Text("rule_then")
            } footer: {
                if rule.marksRead {
                    Text("rule_quiet_footer")
                } else if rule.folder != nil {
                    Text("rule_notifies_footer")
                } else if isUsefulException {
                    Text("rule_exception_footer")
                } else if rule.isException {
                    Text("rule_nothing_footer")
                }
            }
        }
        .formStyle(.grouped)
        .disabled(isWorking)
    }
}
