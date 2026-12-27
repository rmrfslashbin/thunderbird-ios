// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import EmailAddress
import Foundation
import OSLog

/// Configure `JMAPClient` with a single ``Server``.
public class JMAPClient {

    /// Convenience
    /// - Parameter server: ``Server`` configuration for JMAP service provider
    /// - Returns: `JMAPClient` with an authenticated ``Session`` already started
    public static func session(_ server: Server) async throws -> Self {
        let client: Self = Self(server)
        try await client.session()  // Start session
        return client
    }

    public let server: Server
    public private(set) var session: Session?

    /// The server's id of the account whose mail this client reads; `nil` before a session was started.
    public var mailAccountID: String? { try? session?.mailAccountID }

    /// The emails of the thread that `email` belongs to.
    public func thread(for email: Email) async throws -> [Email] {
        let response: MethodGetResponse = try await perform([Thread.GetMethod(try await accountID, ids: [email.threadID])])
        let threads: [JMAP.Thread] = try response.decode([JMAP.Thread].self)
        guard let ids: [String] = threads.first?.emailIDs, !ids.isEmpty else {
            throw JMAPError.underlying(URLError(.cannotDecodeContentData))
        }
        return try await emails(ids)
    }

    /// Fetches the newest emails in a mailbox, newest first.
    ///
    /// - Parameters:
    ///   - mailbox: The mailbox; `nil` for all.
    ///   - limit: The most emails to fetch.
    ///   - conditions: What else has to be true of the emails.
    ///   - id: Only fetch emails that come after this one in the list. It has to meet the conditions itself.
    public func emails(in mailbox: Mailbox?, limit: Int = 25, where conditions: [Email.Condition] = [], after id: String? = nil) async throws -> (
        emails: [Email], state: String?
    ) {
        let query: Email.QueryMethod = try Email.QueryMethod(
            try await accountID,
            filter: .all((mailbox.map { [.inMailbox($0.id)] } ?? []) + conditions),
            sort: [.newestFirst],
            limit: limit,
            after: id)
        // One request for both: the server fills in the ids that the query found
        let get: Email.GetMethod = try Email.GetMethod(query.accountID, resultOf: query)
        let responses: [any MethodResponse] = try await perform([query, get])
        guard let ids: [String] = (responses.first as? MethodQueryResponse)?.ids, let response: MethodGetResponse = responses.last as? MethodGetResponse else {
            throw JMAPError.underlying(URLError(.cannotDecodeContentData))
        }
        // A get may answer in any order
        let emails: [String: Email] = Dictionary(try response.decode([Email].self).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return (ids.compactMap { emails[$0] }, response.state)
    }

    /// Whether any email may have changed since a state that ``emails(in:limit:where:after:)`` returned.
    public func hasChangedEmails(since state: String) async throws -> Bool {
        do {
            let response: MethodChangesResponse = try await perform([Email.ChangesMethod(state: state, accountID: try await accountID)])
            return !response.isEmpty
        } catch JMAPError.method {
            return true  // Too long ago for the server to know, or more than it wants to list
        }
    }

    /// The emails with these ids, without their bodies. Ids that don't exist are left out.
    public func emails(_ ids: [String]) async throws -> [Email] {
        let response: MethodGetResponse = try await perform([Email.GetMethod(try await accountID, ids: ids)])
        return try response.decode([Email].self)
    }

    /// An email's source, as it was sent.
    public func source(of email: Email) async throws -> Data {
        let id: String = try await accountID
        let session: Session = try await currentSession
        return try await URLSession.jmap.jmapDownload(
            try session.downloadURL(account: id, blob: email.blobID, name: "message.eml", type: "message/rfc822"), authorization: authorization)
    }

    /// The addresses that the server lets this person send from, with their names.
    public func identities() async throws -> [EmailAddress] {
        let response: MethodGetResponse = try await perform([Identity.GetMethod(accountID: try await accountID)])
        return try response.decode([Identity].self).map { EmailAddress($0.email, label: $0.name) }
    }

    /// Sends a message and moves it to the Sent mailbox.
    ///
    /// - Parameters:
    ///   - message: The email's source. The server removes a Bcc header before it sends the email.
    ///   - sender: The address to send as.
    ///   - recipients: Everyone who receives it.
    /// - Returns: Whether the email is in the Sent mailbox.
    /// - Throws: ``JMAPError/deliveryUnknown`` if the connection ended before the server confirmed; after any other error the
    ///   email wasn't sent.
    public func send(_ message: Data, from sender: EmailAddress, to recipients: [String]) async throws -> Bool {
        let accountID: String = try await accountID
        guard try await currentSession.capability(for: .submission) != nil else {
            throw JMAPError.set(.forbiddenToSend)
        }
        let response: MethodGetResponse = try await perform([Identity.GetMethod(accountID: accountID)])
        let identityID: String
        if let identity: Identity = try response.decode([Identity].self).first(where: { $0.covers(sender.value) }) {
            identityID = identity.id
        } else {
            // The server refuses if the person may not send from this address
            let response: MethodSetResponse = try await perform([Identity.CreateMethod(address: sender, accountID: accountID)])
            guard let id: String = (response.created["identity"] as? [String: Any])?["id"] as? String else {
                throw JMAPError.set(.forbiddenFrom)
            }
            identityID = id
        }
        let mailboxes: [Mailbox] = try await mailboxes()
        let sent: Mailbox? = mailboxes.first { $0.role == .sent }
        guard let start: Mailbox = mailboxes.first(where: { $0.role == .drafts }) ?? sent ?? mailboxes.first else {
            throw JMAPError.set(.notFound)
        }
        let emailID: String = try await add(message, to: start, keywords: [.draft, .seen])
        var changes: [String: Any] = ["keywords/\(Email.Keyword.draft)": NSNull()]
        if let sent, sent != start {
            changes["mailboxIds/\(start.id)"] = NSNull()
            changes["mailboxIds/\(sent.id)"] = true
        }
        let submission: SubmissionMethod = SubmissionMethod(
            emailID: emailID, identityID: identityID, sender: sender.value, recipients: recipients, changes: changes, accountID: accountID)
        do {
            // The second response is about the changes to the email
            let responses: [MethodSetResponse] = try await perform([submission]).compactMap { $0 as? MethodSetResponse }
            if let error: SetError = responses.first?.notCreated.values.first {
                throw JMAPError.set(error)
            }
            guard responses.first?.created.isEmpty == false else {
                throw JMAPError.deliveryUnknown
            }
            return sent != nil && responses.dropFirst().allSatisfy(\.notUpdated.isEmpty)
        } catch let error as URLError where ![.notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .secureConnectionFailed].contains(error.code) {
            throw JMAPError.deliveryUnknown
        } catch JMAPError.deliveryUnknown {
            throw JMAPError.deliveryUnknown
        } catch {
            try? await destroy(emails: [emailID])  // Not sent, and the text is still with the person who wrote it
            throw error
        }
    }

    /// Saves a message in the Drafts mailbox.
    public func saveDraft(_ message: Data) async throws {
        guard let drafts: Mailbox = try await mailboxes().first(where: { $0.role == .drafts }) else {
            throw JMAPError.set(.notFound)
        }
        _ = try await add(message, to: drafts, keywords: [.draft, .seen])
    }

    /// Deletes emails for good.
    public func destroy(emails ids: [String]) async throws {
        _ = try await set([Email.SetMethod(destroys: ids, accountID: try await accountID)])
    }

    /// Moves emails between mailboxes.
    ///
    /// - Parameter source: The mailbox to take them out of. They stay in any others. `nil` to take them out of all.
    public func move(emails ids: [String], from source: Mailbox?, to target: Mailbox) async throws {
        let change: [String: Any] =
            source.map { ["mailboxIds/\($0.id)": NSNull(), "mailboxIds/\(target.id)": true] } ?? ["mailboxIds": [target.id: true]]
        _ = try await set([Email.SetMethod(updates: Dictionary(uniqueKeysWithValues: ids.map { ($0, change) }), accountID: try await accountID)])
    }

    /// Adds a keyword to emails, or removes it.
    public func set(_ keyword: Email.Keyword, _ isSet: Bool, for ids: [String]) async throws {
        let change: [String: Any] = ["keywords/\(keyword)": isSet ? true : NSNull()]
        _ = try await set([Email.SetMethod(updates: Dictionary(uniqueKeysWithValues: ids.map { ($0, change) }), accountID: try await accountID)])
    }

    /// Adds a keyword to every email in a mailbox that doesn't have it.
    public func setAll(_ keyword: Email.Keyword, in mailbox: Mailbox) async throws {
        for _ in 0..<40 {  // An end, should the server keep finding the same emails
            let query: Email.QueryMethod = try Email.QueryMethod(
                try await accountID, filter: .all([.inMailbox(mailbox.id), .notKeyword("\(keyword)")]), limit: 250)
            let response: MethodQueryResponse = try await perform([query])
            guard !response.ids.isEmpty else { return }
            try await set(keyword, true, for: response.ids)
        }
    }

    private func add(_ message: Data, to mailbox: Mailbox, keywords: [Email.Keyword]) async throws -> String {
        let accountID: String = try await accountID
        let blobID: String = try await URLSession.jmap.jmapUpload(
            message, type: "message/rfc822", to: try await currentSession.uploadURL(account: accountID), authorization: authorization)
        let response: MethodSetResponse = try await set([
            Email.ImportMethod(blobID: blobID, mailboxID: mailbox.id, keywords: keywords, accountID: accountID)
        ])
        guard let id: String = (response.created["message"] as? [String: Any])?["id"] as? String else {
            throw JMAPError.underlying(URLError(.cannotDecodeContentData))
        }
        return id
    }

    /// Create a new mailbox.
    @discardableResult public func create(mailbox: Mailbox) async throws -> MethodSetResponse? {
        let accountID: String = try await accountID
        logger?.info("Creating \"\(mailbox.name)\" mailbox…")
        var properties: [String: Any] = ["name": mailbox.name, "isSubscribed": mailbox.isSubscribed]
        if let parentID: String = mailbox.parentID { properties["parentId"] = parentID }
        return try await set(
            [
                Mailbox.SetMethod(
                    accountID,
                    actions: [
                        .create([mailbox.id: properties])
                    ])
            ])
    }

    /// Update an existing mailbox.
    @discardableResult public func update(mailbox: Mailbox) async throws -> MethodSetResponse? {
        let accountID: String = try await accountID
        logger?.info("Updating \"\(mailbox.name)\" mailbox…")
        return try await set(
            [
                Mailbox.SetMethod(
                    accountID,
                    actions: [
                        .update([
                            mailbox.id: [
                                "name": mailbox.name,
                                "isSubscribed": mailbox.isSubscribed
                            ]
                        ])
                    ])
            ])
    }

    /// Renames a mailbox and puts it into another one, or at the top if there is none.
    public func move(mailbox id: String, to parentID: String?, name: String) async throws {
        let change: [String: Any] = ["name": name, "parentId": parentID ?? NSNull()]
        _ = try await set([Mailbox.SetMethod(try await accountID, actions: [.update([id: change])])])
    }

    /// Destroys a mailbox.
    ///
    /// - Parameter withEmails: Whether to also remove the emails in it. Otherwise the server refuses if there are any.
    public func destroy(mailbox id: String, withEmails: Bool) async throws {
        _ = try await set([Mailbox.SetMethod(try await accountID, actions: [.destroy([id])], removesEmails: withEmails)])
    }

    /// Destroy an existing mailbox.
    @discardableResult public func destroy(mailbox: Mailbox) async throws -> MethodSetResponse? {
        let accountID: String = try await accountID
        logger?.info("Destroying \"\(mailbox.name)\" mailbox…")
        return try await set(
            [
                Mailbox.SetMethod(
                    accountID,
                    actions: [
                        .destroy([
                            mailbox.id
                        ])
                    ])
            ])
    }

    public func mailboxes() async throws -> [Mailbox] {
        let response: MethodGetResponse = try await perform([Mailbox.GetMethod(try await accountID)])
        return try response.decode([Mailbox].self)
    }

    @discardableResult public func session() async throws -> Session {
        let session: Session
        do {
            session = try await URLSession.jmap.jmapSession(host: server.host, port: server.port, authorization: authorization)
        } catch is BearerRequired {
            // The server takes no password here, but what was typed as one can be an access token, as Fastmail issues them
            guard case .basic(_, let password) = authorization else { throw JMAPError.signInRefused }
            authorization = .bearer(password)
            session = try await URLSession.jmap.jmapSession(host: server.host, port: server.port, authorization: authorization)
        }
        self.session = session
        return session
    }

    required public init(
        _ server: Server,
        logger: Logger? = Logger(subsystem: "net.thunderbird", category: "JMAP")
    ) {
        self.server = server
        self.logger = logger
        authorization = server.authorization ?? .empty
    }

    private let logger: Logger?
    var authorization: Authorization

    var currentSession: Session {
        get async throws {
            if let session { return session }
            return try await session()
        }
    }

    private var accountID: String {
        get async throws { try await currentSession.mailAccountID }
    }

    func perform(_ methods: [any Method]) async throws -> [any MethodResponse] {
        try await URLSession.jmap.jmapAPI(methods, url: try await currentSession.apiURL, authorization: authorization)
    }

    func perform<Response: MethodResponse>(_ methods: [any Method]) async throws -> Response {
        guard let response: Response = try await perform(methods).last as? Response else {
            throw JMAPError.underlying(URLError(.cannotDecodeContentData))
        }
        return response
    }

    // A set method succeeds as a whole even if the server refused a change in it
    @discardableResult func set(_ methods: [any Method]) async throws -> MethodSetResponse {
        let response: MethodSetResponse = try await perform(methods)
        if let error: SetError = [response.notCreated, response.notUpdated, response.notDestroyed].lazy.compactMap(\.values.first).first {
            throw JMAPError.set(error)
        }
        return response
    }
}

extension Filter {
    static func all(_ conditions: [Email.Condition]) -> Self {
        Self(conditions, operator: .and)
    }

    static func inMailbox(_ id: String) -> Self {
        Self([
            Email.Condition.inMailbox(id)
        ])
    }
}
