// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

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

    /// The emails of the thread that `email` belongs to.
    public func thread(for email: Email) async throws -> [Email] {
        let response: MethodGetResponse = try await perform([Thread.GetMethod(try await accountID, ids: [email.threadID])])
        let threads: [JMAP.Thread] = try response.decode([JMAP.Thread].self)
        guard let ids: [String] = threads.first?.emailIDs, !ids.isEmpty else {
            throw JMAPError.underlying(URLError(.cannotDecodeContentData))
        }
        return try await emails(ids)
    }

    /// The newest emails in a mailbox, newest first, without their bodies.
    ///
    /// - Parameters:
    ///   - mailbox: The mailbox to list.
    ///   - limit: The most emails to return.
    public func emails(in mailbox: Mailbox, limit: Int = 25) async throws -> [Email] {
        let query: Email.QueryMethod = try Email.QueryMethod(
            try await accountID, filter: .inMailbox(mailbox.id), sort: [.newestFirst], limit: limit)
        // One request for both: the server fills in the ids that the query found
        let get: Email.GetMethod = try Email.GetMethod(query.accountID, resultOf: query)
        let responses: [any MethodResponse] = try await perform([query, get])
        guard let ids: [String] = (responses.first as? MethodQueryResponse)?.ids, let response: MethodGetResponse = responses.last as? MethodGetResponse else {
            throw JMAPError.underlying(URLError(.cannotDecodeContentData))
        }
        // A get may answer in any order
        let emails: [String: Email] = Dictionary(try response.decode([Email].self).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { emails[$0] }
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

    /// Create a new mailbox.
    @discardableResult public func create(mailbox: Mailbox) async throws -> MethodSetResponse? {
        let accountID: String = try await accountID
        logger?.info("Creating \"\(mailbox.name)\" mailbox…")
        return try await set(
            [
                Mailbox.SetMethod(
                    accountID,
                    actions: [
                        .create([
                            mailbox.id: [
                                "name": mailbox.name,
                                "isSubscribed": mailbox.isSubscribed
                            ]
                        ])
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
    private var authorization: Authorization

    private var currentSession: Session {
        get async throws {
            if let session { return session }
            return try await session()
        }
    }

    private var accountID: String {
        get async throws { try await currentSession.mailAccountID }
    }

    private func perform(_ methods: [any Method]) async throws -> [any MethodResponse] {
        try await URLSession.jmap.jmapAPI(methods, url: try await currentSession.apiURL, authorization: authorization)
    }

    private func perform<Response: MethodResponse>(_ methods: [any Method]) async throws -> Response {
        guard let response: Response = try await perform(methods).last as? Response else {
            throw JMAPError.underlying(URLError(.cannotDecodeContentData))
        }
        return response
    }

    // A set method succeeds as a whole even if the server refused a change in it
    private func set(_ methods: [any Method]) async throws -> MethodSetResponse {
        let response: MethodSetResponse = try await perform(methods)
        if let error: SetError = [response.notCreated, response.notUpdated, response.notDestroyed].lazy.compactMap(\.values.first).first {
            throw JMAPError.set(error)
        }
        return response
    }
}

extension Filter {
    static func inMailbox(_ id: String) -> Self {
        Self([
            Email.Condition.inMailbox(id)
        ])
    }
}
