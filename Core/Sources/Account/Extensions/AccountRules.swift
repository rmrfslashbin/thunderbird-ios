// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/
import Foundation
import JMAP

/// The app's rules on a server, as they were read.
public struct MailRules: Sendable {
    public let rules: [MailRule]
    let script: SieveScript?
    let state: String?
    // The server ran no scripts, so the app's has to be the one that it runs
    let isActive: Bool
}

/// Rules for new mail, which the server follows whether or not the app runs.
extension Account {
    /// Whether the account's server can have rules.
    public var mayHaveRules: Bool { emailProtocol == .jmap }

    /// The rules that were made in the app.
    public func rules() async throws -> MailRules {
        guard mayHaveRules else { throw MailRuleError.unsupported }
        return try await withJMAP { client in
            guard try await client.hasScripts else { throw MailRuleError.unsupported }
            let (scripts, state): ([SieveScript], String?) = try await client.scripts()
            let own: SieveScript? = scripts.first { $0.name == MailRuleScript.name }
            let active: SieveScript? = scripts.first(where: \.isActive)
            if let active, active != own {
                guard MailRuleScript.isIncluded(in: try await client.text(of: active)) else { throw MailRuleError.notIncluded(active.name ?? "") }
            } else if active == nil, scripts.contains(where: { $0 != own }) {
                throw MailRuleError.switchedOff
            }
            let rules: [MailRule] = try await own.asyncMap { try MailRuleScript.rules(try await client.text(of: $0)) } ?? []
            return MailRules(rules: rules, script: own, state: state, isActive: active == nil || active == own)
        }
    }

    /// Saves the rules in place of those that were read.
    ///
    /// - Returns: The rules as the server has them now.
    public func save(_ rules: [MailRule], replacing old: MailRules) async throws -> MailRules {
        let text: String = try MailRuleScript.text(rules)
        do {
            try await withJMAP {
                try await $0.save(script: text, as: MailRuleScript.name, replacing: old.script, isActive: old.isActive, since: old.state)
            }
        } catch {
            guard case .jmap(.method(.stateMismatch)) = AccountError(error) else { throw error }
            throw MailRuleError.conflict
        }
        return try await self.rules()
    }

    /// What a rule can look at in an email.
    public func traits(of email: Email) async throws -> EmailTraits? {
        guard mayHaveRules else { return nil }
        return try await withJMAP { try await $0.traits(ofEmail: email.serverID) }
    }

    /// How many of the inbox's newest emails ``emails(matching:)`` looks at.
    public static let ruleLimit: Int = 1_000

    /// The ids of the emails in the inbox that a rule matches, as far back as ``ruleLimit``.
    public func emails(matching rule: MailRule) async throws -> [String] {
        guard mayHaveRules, let condition: String = rule.condition else { return [] }
        return try await withJMAP { client in
            guard let inbox: JMAP.Mailbox = try await client.mailboxes().first(where: { $0.role == .inbox }) else { return [] }
            // Servers can't be relied on to search for a header
            let traits: [EmailTraits] = try await client.traits(in: inbox, addressed: [.list, .automated].contains(rule.field) ? nil : condition, limit: Self.ruleLimit)
            return traits.filter { rule.matches($0) }.map(\.id)
        }
    }

    /// Does to emails in the inbox what a rule does to new ones.
    public func apply(_ rule: MailRule, to ids: [String]) async throws {
        guard mayHaveRules, !ids.isEmpty else { return }
        let mailboxes: [Mailbox] = try await mailboxes()
        var target: Mailbox?
        if let folder: String = rule.folder {
            target = mailboxes.first { mailboxes.rulePath(of: $0) == folder }
            guard target != nil else { throw AccountError.jmap(.set(.notFound)) }
        }
        try await withJMAP { client in
            let all: [JMAP.Mailbox] = try await client.mailboxes()
            guard let inbox: JMAP.Mailbox = all.first(where: { $0.role == .inbox }) else { return }
            for start in stride(from: 0, to: ids.count, by: 250) {
                let ids: [String] = Array(ids[start..<min(start + 250, ids.count)])
                if rule.marksRead { try await client.set(.seen, true, for: ids) }
                if rule.stars { try await client.set(.flagged, true, for: ids) }
                if let target: JMAP.Mailbox = target.flatMap({ target in all.first { $0.id == target.id } }) { try await client.move(emails: ids, from: inbox, to: target) }
            }
        }
    }
}

extension [Mailbox] {
    /// The mailbox to show an email in that can be in several: the inbox, if that's one of them.
    func mailbox(holding ids: [String: Bool]) -> Mailbox? {
        let holding: [Mailbox] = filter { ids[$0.id] == true }
        return holding.first { $0.role == .inbox } ?? holding.first
    }

    /// The mailboxes that a search of everything leaves out: the trash and junk, unless it was started there.
    func leftOut(of mailbox: Mailbox) -> [Mailbox] {
        filter { ($0.role == .trash || $0.role == .junk) && $0.role != mailbox.role }
    }

    /// Where to say that an email was found that can be in several.
    func location(of ids: [String: Bool], besides left: [Mailbox]) -> Email.Location? {
        let isLeft: Set<String> = Set(left.map(\.id))
        return mailbox(holding: ids.filter { !isLeft.contains($0.key) }).map { Email.Location($0, path: rulePath(of: $0)) }
    }

    /// The name that a rule knows a folder by: its own after those of the folders that hold it.
    public func rulePath(of mailbox: Mailbox) -> String {
        guard let parent: Mailbox = parent(of: mailbox) else { return mailbox.name }
        return "\(rulePath(of: parent))/\(mailbox.name)"
    }
}

private extension Optional {
    func asyncMap<T>(_ transform: (Wrapped) async throws -> T) async rethrows -> T? {
        guard let self else { return nil }
        return try await transform(self)
    }
}
