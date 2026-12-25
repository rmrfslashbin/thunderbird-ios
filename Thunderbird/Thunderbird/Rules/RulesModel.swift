// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/
import Core
import SwiftUI

/// An account's rules, as they are on the server.
@MainActor
@Observable
final class RulesModel {
    init(_ account: Account) {
        self.account = account
    }

    let account: Account
    /// The rules in the order that the server tries them; `nil` until they are here.
    private(set) var rules: [MailRule]?
    /// Why the rules can't be shown.
    private(set) var problem: Error?
    /// Why the last change wasn't saved.
    var error: Error?
    private(set) var isSaving: Bool = false
    /// The names of all folders; `nil` while they aren't known.
    private(set) var folders: Set<String>?

    private var saved: MailRules?

    func load() async {
        problem = nil
        do {
            let saved: MailRules = try await account.rules()
            self.saved = saved
            rules = saved.rules
        } catch is CancellationError {
            // The view was closed
        } catch {
            problem = Self.known(error)
        }
        // Only for a hint, so no reason to complain
        if let mailboxes: [Mailbox] = try? await account.mailboxes() { folders = Set(mailboxes.map { mailboxes.rulePath(of: $0) }) }
    }

    /// Whether a rule files into a folder that isn't there. The server creates it when mail comes.
    func isFolderMissing(_ rule: MailRule) -> Bool {
        guard let folder: String = rule.folder, let folders else { return false }
        return !folders.contains(folder)
    }

    /// Changes the rules, here and on the server. They change back if the server refuses.
    /// - Returns: Whether they were saved.
    @discardableResult func change(_ change: (inout [MailRule]) -> Void) async -> Bool {
        guard !isSaving, let saved, let old: [MailRule] = rules else { return false }
        var new: [MailRule] = old
        change(&new)
        guard new != old else { return true }
        rules = new
        isSaving = true
        defer { isSaving = false }
        do {
            let saved: MailRules = try await account.save(new, replacing: saved)
            self.saved = saved
            rules = saved.rules
            return true
        } catch {
            rules = old
            self.error = Self.known(error)
            if self.error as? MailRuleError == .conflict { await load() }
            return false
        }
    }

    /// Adds a rule. The one for automated mail matches so much that others have to come before it.
    @discardableResult func add(_ rule: MailRule) async -> Bool {
        await change { rules in
            let index: Int? = rule.field == .automated ? nil : rules.firstIndex { $0.field == .automated }
            rules.insert(rule, at: index ?? rules.endIndex)
        }
    }

    static func known(_ error: Error) -> Error { error is MailRuleError ? error : AccountError(error) ?? error }
}

extension MailRule.Field {
    var title: LocalizedStringKey {
        switch self {
        case .sender: "rule_field_sender"
        case .domain: "rule_field_domain"
        case .list: "rule_field_list"
        case .recipient: "rule_field_recipient"
        case .automated: "rule_field_automated"
        }
    }

    /// What this field is in an email, to start a rule with.
    ///
    /// - Parameter own: The person's addresses. One of them is suggested before those of other recipients.
    func suggestion(_ email: EmailTraits, own: Set<String>) -> String? {
        switch self {
        case .sender: email.senders.first
        case .domain: email.senders.first.flatMap { $0.split(separator: "@").last }.map(String.init)
        case .list: email.listID
        case .recipient: email.recipients.first(where: own.contains) ?? email.recipients.first
        case .automated: nil
        }
    }
}

extension MailRule {
    /// What it does, in a few words.
    var summary: String {
        var parts: [String] = []
        if let folder { parts.append(String(localized: "rule_does_file \(folder)")) }
        if marksRead { parts.append(String(localized: "rule_marks_read")) }
        if stars { parts.append(String(localized: "rule_stars")) }
        if isQuiet {
            parts.append(String(localized: "rule_quiet"))
        } else if folder != nil || isException, notifies, !marksRead {
            parts.append(String(localized: "rule_notifies"))
        }
        return parts.joined(separator: " · ")
    }
}

extension MailActions {
    /// Shows what a rule did to emails in the inbox.
    func applied(_ rule: MailRule, to serverIDs: Set<String>, in accountID: UUID) {
        guard case .emails(let emails) = loader.content else { return }
        let ids: Set<Email.ID> = Set(serverIDs.flatMap { ["\(accountID)/\($0)", $0] }).intersection(emails.map(\.id))
        loader.update(ids) {
            if rule.marksRead { $0.set(.seen, true) }
            if rule.stars { $0.set(.flagged, true) }
        }
        if rule.folder != nil { left(ids) }
    }
}
