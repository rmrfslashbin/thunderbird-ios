// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/
import EmailAddress
import Foundation
import JMAP

/// Something that the mail server does with new mail. It can file, mark and star, and nothing that sends or loses mail.
public struct MailRule: Codable, Equatable, Identifiable, Sendable {
    /// What has to match.
    public enum Field: String, CaseIterable, Codable, Identifiable, Sendable {
        /// The sender's address.
        case sender
        /// The domain of the sender's address, or one below it.
        case domain
        /// The mailing list.
        case list
        /// One of the addresses that it was sent to.
        case recipient

        // MARK: Identifiable
        public var id: String { rawValue }
    }

    public var id: UUID
    public var field: Field
    /// What the field has to be, in any case.
    public var value: String
    /// The folder to file into, with the names of those that hold it, such as `Shops/Books`; `nil` to leave it in the inbox.
    public var folder: String?
    public var marksRead: Bool
    public var stars: Bool
    /// Whether to notify about it even though it isn't in the inbox.
    public var notifies: Bool
    public var isOn: Bool

    public init(
        id: UUID = UUID(), field: Field = .sender, value: String = "", folder: String? = nil, marksRead: Bool = false, stars: Bool = false, notifies: Bool = false,
        isOn: Bool = true
    ) {
        self.id = id
        self.field = field
        self.value = value
        self.folder = folder
        self.marksRead = marksRead
        self.stars = stars
        self.notifies = notifies
        self.isOn = isOn
    }

    /// The value as mail has it, or `nil` if it can't be one.
    public var condition: String? {
        let value: String = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !value.isEmpty, !value.unicodeScalars.contains(where: { $0.properties.isWhitespace || $0.value < 32 || "<>\"\\*?,;".unicodeScalars.contains($0) }) else { return nil }
        switch field {
        case .sender, .recipient: return value.isEmailAddress ? value : nil
        case .domain:
            let domain: String = value.hasPrefix("@") ? String(value.dropFirst()) : value
            return domain.contains(".") && !domain.contains("@") && !domain.hasPrefix(".") && !domain.hasSuffix(".") ? domain : nil
        case .list: return value
        }
    }

    /// Whether it can be saved: it has to match something and do something.
    public var isComplete: Bool { condition != nil && (folder != nil || marksRead || stars) }

    /// Whether an email matches, as the server would decide.
    public func matches(_ email: EmailTraits) -> Bool {
        guard let condition else { return false }
        return switch field {
        case .sender: email.senders.contains(condition)
        case .domain: email.senders.contains { $0.hasSuffix("@\(condition)") || $0.hasSuffix(".\(condition)") }
        case .list: email.listID == condition
        case .recipient: email.recipients.contains(condition)
        }
    }

    private var test: String? {
        guard let condition else { return nil }
        return switch field {
        case .sender: "address :is \"from\" \(condition.sieve)"
        case .domain: "address :domain :matches \"from\" [\(condition.sieve), \("*.\(condition)".sieve)]"
        case .list: "header :contains \"list-id\" \("<\(condition)>".sieve)"
        case .recipient: "address :is [\"to\", \"cc\"] \(condition.sieve)"
        }
    }

    fileprivate var code: String? {
        guard isOn, isComplete, let test else { return nil }
        var flags: [String] = []
        if marksRead { flags.append("\\Seen") }
        if stars { flags.append("\\Flagged") }
        if folder != nil, notifies, !marksRead { flags.append("$notify") }
        let flagged: String = flags.isEmpty ? "" : " :flags [\(flags.map(\.sieve).joined(separator: ", "))]"
        let action: String = folder.map { "fileinto :create\(flagged) \($0.sieve)" } ?? "keep\(flagged)"
        return "if \(test) {\n    \(action);\n    stop;\n}\n"
    }
}

/// Why rules can't be read or saved.
public enum MailRuleError: Error, Equatable {
    /// The server has no rules that an app can change.
    case unsupported
    /// The server runs this other script, which leaves the app's rules out.
    case notIncluded(String)
    /// Someone turned all of the server's scripts off.
    case switchedOff
    /// Another program changed the app's script, and saving would lose that.
    case changedElsewhere
    /// The rules changed since they were read, such as on another device.
    case conflict
}

/// The script that holds the app's rules. Each rule is there twice: as a comment, to be read by the app, and as what the
/// server does.
enum MailRuleScript {
    static let name: String = "app-rules"

    private static let header: String = """
        # Rules made in Underveil Mail. Change them in the app: it can't read what others write here.
        require ["fileinto", "mailbox", "imap4flags"];

        """
    private static let mark: String = "# rule "

    static func text(_ rules: [MailRule]) throws -> String {
        let encoder: JSONEncoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try rules.reduce(into: header) { text, rule in
            text += "\n\(mark)\(String(decoding: try encoder.encode(rule), as: UTF8.self))\n\(rule.code ?? "")"
        }
    }

    static func rules(_ text: String) throws -> [MailRule] {
        let rules: [MailRule] = text.split(separator: "\n").filter { $0.hasPrefix(mark) }.compactMap { line in
            try? JSONDecoder().decode(MailRule.self, from: Data(line.dropFirst(mark.count).utf8))
        }
        guard try self.text(rules) == text else { throw MailRuleError.changedElsewhere }
        return rules
    }

    /// Whether another script runs this one.
    static func isIncluded(in text: String) -> Bool {
        let code: String = text.replacing(/\/\*.*?\*\//.dotMatchesNewlines(), with: "").split(whereSeparator: \.isNewline).filter {
            !$0.drop(while: \.isWhitespace).hasPrefix("#")
        }.joined(separator: "\n")
        return code.contains(/\binclude\b[^;"]*"app-rules"\s*;/)
    }
}

private extension String {
    /// The text in quotes, as Sieve writes it.
    var sieve: String {
        let text: String = String(String.UnicodeScalarView(unicodeScalars.filter { $0.value >= 32 && $0.value != 127 }))
        return "\"\(text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\""))\""
    }
}
