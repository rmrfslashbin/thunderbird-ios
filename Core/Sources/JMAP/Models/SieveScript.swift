// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/
import Foundation

/// A script that the server runs when mail arrives: https://www.rfc-editor.org/rfc/rfc9661
public struct SieveScript: Decodable, Equatable, Sendable {
    public let id: String
    public let name: String?
    let blobId: String
    /// Whether the server runs it. Only one script can be active, but it can include others.
    public let isActive: Bool
}

/// The parts of an email that a rule can look at.
public struct EmailTraits: Decodable, Equatable, Sendable {
    struct Address: Decodable, Equatable, Sendable {
        let email: String?
    }

    public let id: String
    let from: [Address]?
    let to: [Address]?
    let cc: [Address]?
    let list: String?
    let unsubscribe: String?
    let submission: String?
    let precedence: String?

    fileprivate enum CodingKeys: String, CaseIterable, CodingKey {
        case id, from, to, cc
        case list = "header:List-Id:asText"
        case unsubscribe = "header:List-Unsubscribe:asRaw"
        case submission = "header:Auto-Submitted:asText"
        case precedence = "header:Precedence:asText"
    }

    public var senders: [String] { (from ?? []).compactMap { $0.email?.lowercased() } }
    public var recipients: [String] { ((to ?? []) + (cc ?? [])).compactMap { $0.email?.lowercased() } }

    /// How the addresses begin that programs write from.
    public static let robots: [String] = ["noreply", "no-reply", "no.reply", "no_reply", "donotreply", "do-not-reply"]
    /// What mail to many says about itself.
    public static let bulkPrecedences: [String] = ["bulk", "list", "junk"]

    /// Whether it was sent by a program or to many people, by its own account.
    public var isAutomated: Bool {
        list != nil || unsubscribe != nil || submission?.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("auto-") == true
            || precedence.map { Self.bulkPrecedences.contains($0.trimmingCharacters(in: .whitespaces).lowercased()) } == true
            || senders.contains { sender in Self.robots.contains { sender.hasPrefix($0) } }
    }

    /// The mailing list that it came from, without the list's description.
    public var listID: String? {
        guard let list, let start: String.Index = list.lastIndex(of: "<"), let end: String.Index = list[start...].firstIndex(of: ">") else { return nil }
        let id: String = list[list.index(after: start)..<end].trimmingCharacters(in: .whitespaces).lowercased()
        return id.isEmpty ? nil : id
    }
}

private struct ScriptMethod: Method {
    let method: String
    let accountID: String
    let arguments: [String: Any]
    var needs: Capability.Key = .sieve

    // MARK: Method
    static let name: String = "SieveScript"
    let id: UUID = UUID()
    var using: [Capability.Key] { [.core, needs] }
    var object: [Any] { [method, arguments.merging(["accountId": accountID]) { $1 }, id.uuidString] }
}

extension JMAPClient {
    private var scriptAccountID: String {
        get async throws {
            let session: Session = try await currentSession
            guard session.capability(for: .sieve) != nil, let id: String = session.primaryAccounts[.sieve] else { throw JMAPError.method(.unknownMethod) }
            return id
        }
    }

    /// Whether the server lets this person write scripts.
    public var hasScripts: Bool {
        get async throws {
            let session: Session = try await currentSession
            return session.capability(for: .sieve) != nil && session.primaryAccounts[.sieve] != nil
        }
    }

    /// All of the person's scripts, and a state to give to ``save(script:as:replacing:isActive:since:)``.
    public func scripts() async throws -> (scripts: [SieveScript], state: String?) {
        let response: MethodGetResponse = try await perform([ScriptMethod(method: "SieveScript/get", accountID: try await scriptAccountID, arguments: ["ids": NSNull()])])
        return (try response.decode([SieveScript].self), response.state)
    }

    /// What a script says.
    public func text(of script: SieveScript) async throws -> String {
        let url: URL = try await currentSession.downloadURL(account: try await scriptAccountID, blob: script.blobId, name: "script.sieve", type: "application/sieve")
        return String(decoding: try await URLSession.jmap.jmapDownload(url, authorization: authorization), as: UTF8.self)
    }

    /// Saves a script. The server refuses one that it doesn't understand, and keeps the one before.
    ///
    /// - Parameters:
    ///   - text: What it says.
    ///   - name: Its name, if it's new.
    ///   - script: The script to change; `nil` for a new one.
    ///   - isActive: Whether to make it the one that the server runs.
    ///   - state: Refuses if any script changed since.
    public func save(script text: String, as name: String, replacing script: SieveScript?, isActive: Bool, since state: String?) async throws {
        let accountID: String = try await scriptAccountID
        let blobID: String = try await URLSession.jmap.jmapUpload(
            Data(text.utf8), type: "application/sieve", to: try await currentSession.uploadURL(account: accountID), authorization: authorization)
        var arguments: [String: Any] = script.map { ["update": [$0.id: ["blobId": blobID]]] } ?? ["create": ["script": ["name": name, "blobId": blobID]]]
        arguments["ifInState"] = state
        if isActive { arguments["onSuccessActivateScript"] = script?.id ?? "#script" }
        try await set([ScriptMethod(method: "SieveScript/set", accountID: accountID, arguments: arguments)])
    }

    /// What a rule can look at in an email.
    public func traits(ofEmail id: String) async throws -> EmailTraits? { try await traits([id]).first }

    /// What a rule can look at in a mailbox's emails, newest first.
    ///
    /// - Parameters:
    ///   - words: Text that has to be in one of the addresses; `nil` for all emails.
    ///   - limit: How many emails to look at.
    public func traits(in mailbox: Mailbox, addressed words: String?, limit: Int) async throws -> [EmailTraits] {
        var filter: [String: Any] = ["inMailbox": mailbox.id]
        if let words {
            filter = ["operator": "AND", "conditions": [filter, ["operator": "OR", "conditions": [["from": words], ["to": words], ["cc": words]]]]]
        }
        let response: MethodQueryResponse = try await perform([
            ScriptMethod(
                method: "Email/query", accountID: try await currentSession.mailAccountID,
                arguments: ["filter": filter, "sort": [["property": "receivedAt", "isAscending": false]], "limit": limit], needs: .mail)
        ])
        var traits: [EmailTraits] = []
        for start in stride(from: 0, to: response.ids.count, by: 250) {
            traits += try await self.traits(Array(response.ids[start..<min(start + 250, response.ids.count)]))
        }
        return traits
    }

    private func traits(_ ids: [String]) async throws -> [EmailTraits] {
        let response: MethodGetResponse = try await perform([
            ScriptMethod(
                method: "Email/get", accountID: try await currentSession.mailAccountID,
                arguments: ["ids": ids, "properties": EmailTraits.CodingKeys.allCases.map(\.rawValue)], needs: .mail)
        ])
        return try response.decode([EmailTraits].self)
    }
}
