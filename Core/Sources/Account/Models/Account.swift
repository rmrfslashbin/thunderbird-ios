// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@_exported import Autoconfiguration
@_exported import EmailAddress
@_exported import IMAP
@_exported import JMAP
@_exported import MIME
@_exported import SMTP
import Foundation
import NewMail

/// Represents a user email account, including configuration, identities, servers, and authorization information.
///
/// The `Account` struct encapsulates the configuration and state for an email account, supporting various authentication and email protocols.
public struct Account: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var deletePolicy: DeletePolicy
    public var identities: [EmailAddress]
    public var servers: [Server]
    public var avatarColor: String
    public var autoconfigured: Source?
    /// Which folders to archive in; `nil` to go on with the ones that are there. See ``ArchiveFolders``.
    public var archiveFolders: ArchiveFolders?
    /// Which of the ``identities`` new messages come from; `nil` for the first.
    var defaultIdentity: String?
    /// The text to end messages with, by address in lowercase.
    private var signatures: [String: String]?

    /// The incoming server used by the account, preferring JMAP and falling back to IMAP.
    public var incomingServer: Server? { server(.jmap) ?? server(.imap) ?? nil }
    /// The outgoing server used by the account, preferring JMAP and falling back to SMTP.
    public var outgoingServer: Server? { server(.jmap) ?? server(.smtp) ?? nil }
    /// The primary email address identity of the account.
    public var emailAddress: EmailAddress? { identities.first }
    /// The address that new messages come from.
    public var sender: EmailAddress? { defaultIdentity.flatMap { identity($0) } ?? identities.first }

    /// The account's own version of an address, if it is one of its ``identities``.
    public func identity(_ address: String) -> EmailAddress? {
        identities.first { $0.value.lowercased() == address.lowercased() }
    }

    /// Adds an address to send from, or changes one.
    ///
    /// The first one stays the first, because the account signs in with it.
    ///
    /// - Parameters:
    ///   - identity: The address and the name to show with it.
    ///   - address: The address it was before; `nil` to add it.
    ///   - isDefault: Whether new messages come from it.
    public mutating func set(_ identity: EmailAddress, replacing address: String?, isDefault: Bool) {
        if let index: Int = identities.firstIndex(where: { [address, identity.value].contains($0.value) }) {
            identities[index] = index == 0 ? EmailAddress(identities[0].value, label: identity.label) : identity
        } else {
            identities.append(identity)
        }
        if isDefault {
            defaultIdentity = identity.value
        }
    }

    /// The text to end messages with that come from an address; empty for none.
    public func signature(for address: String) -> String { signatures?[address.lowercased()] ?? "" }

    public mutating func setSignature(_ signature: String, for address: String) {
        let signature: String = signature.trimmingCharacters(in: .whitespacesAndNewlines)
        var signatures: [String: String] = signatures ?? [:]
        signatures[address.lowercased()] = signature.isEmpty ? nil : signature
        self.signatures = signatures.isEmpty ? nil : signatures
    }

    /// The date when the authentication credentials were last changed.
    public private(set) var authChanged: Date?

    /// The OAuth2 configuration associated with the account's email address.
    ///
    /// - Throws: `AccountError.emailAddressNotFound` if the email address is not set.
    /// - Returns: An `OAuth2.Configuration` object for the account's email address.
    public var authConfig: OAuth2.Configuration? {
        get async throws {
            guard let emailAddress else {
                throw AccountError.emailAddressNotFound
            }
            return try await OAuth2.configuration(emailAddress.value)
        }
    }

    /// The authentication type used for all servers associated with the account.
    ///
    /// Setting this value updates the authentication type on all servers and updates the `authChanged` date.
    public var authenticationType: AuthenticationType {
        set {
            servers = servers.map { server in
                var server: Server = server
                server.authenticationType = newValue
                return server
            }
            authChanged = .now
        }
        get { servers.first?.authenticationType ?? .none }
    }

    /// Store account credentials locally in the [Apple keychain.](https://developer.apple.com/documentation/security/storing-keys-in-the-keychain)
    ///
    /// - Note: Setting this property stores or deletes the credentials in the system keychain.
    public var authorization: Authorization {
        set {
            guard let user: String = emailAddress?.value, !user.isEmpty else { return }
            authChanged = .now
            guard !newValue.password.isEmpty else {
                CredentialStore.shared.delete(user)
                return
            }
            CredentialStore.shared.set(Authorization(user: user, password: newValue.password))
        }
        get {
            guard let user: String = emailAddress?.value, !user.isEmpty,
                let authorization: Authorization = CredentialStore.shared.authorization(for: user)
            else {
                return .none
            }
            return Authorization(user: user, password: authorization.password)
        }
    }

    /// Deletes the stored authorization credentials for the account's email address from the keychain.
    public func deleteAuthorization() {
        guard let user: String = emailAddress?.value, !user.isEmpty else { return }
        CredentialStore.shared.delete(user)
    }

    /// The email protocol used by the account, preferring JMAP if any server supports it, otherwise IMAP.
    public var emailProtocol: EmailProtocol {
        servers.map { $0.serverProtocol }.contains(.jmap) ? .jmap : .imap
    }

    /// Returns the first server matching the specified protocol.
    ///
    /// - Parameter serverProtocol: The protocol of the server to find.
    /// - Returns: A `Server` instance matching the protocol or `nil` if none found.
    public func server(_ serverProtocol: ServerProtocol) -> Server? {
        servers.filter { $0.serverProtocol == serverProtocol }.first
    }

    /// Initialize an `Account` using an email address string.
    ///
    /// - Parameter emailAddress: The email address string.
    public init(_ emailAddress: String) {
        self.init(EmailAddress(emailAddress))
    }

    /// Initialize an `Account` using an `EmailAddress`.
    ///
    /// - Parameter emailAddress: The email address.
    public init(_ emailAddress: EmailAddress) {
        self.init(
            name: emailAddress.value,
            identities: [
                emailAddress
            ]
        )
    }

    /// Configure an `Account` using memberwise initializer.
    ///
    /// - Parameters:
    ///   - id: The unique identifier for the account. Defaults to a new UUID.
    ///   - name: The display name of the account.
    ///   - deletePolicy: The deletion policy for the account. Defaults to `.never`.
    ///   - identities: The list of email identities associated with the account.
    ///   - servers: The list of email servers associated with the account.
    ///   - avatar: The avatar color or identifier for the account.
    public init(
        id: UUID = UUID(),
        name: String = "",
        deletePolicy: DeletePolicy = .never,
        identities: [EmailAddress] = [],
        servers: [Server] = [],
        avatar: String = "user-blue",
    ) {
        self.name = name
        self.deletePolicy = deletePolicy
        self.identities = identities
        self.servers = servers
        self.id = id
        self.avatarColor = avatar
    }
}

/// Adds the `EmailProtocol` enum, representing supported email protocols.
extension Account {
    /// Defines supported email protocols for an account.
    public enum EmailProtocol: String, CaseIterable, CustomStringConvertible, Identifiable, Sendable {
        case imap = "IMAP"
        case jmap = "JMAP"

        // MARK: CustomStringConvertible
        public var description: String { rawValue }

        // MARK: Identifiable
        public var id: String { rawValue }
    }
}

/// Adds autoconfiguration support to create accounts from email addresses.
extension Account {
    /// Autoconfigure a new account from an email address `String`.
    ///
    /// - Parameter emailAddress: The email address string to autoconfigure.
    /// - Throws: An error if autoconfiguration fails.
    /// - Returns: A configured `Account` instance.
    public static func autoconfigured(_ emailAddress: String) async throws -> Self {
        try await autoconfigured(EmailAddress(emailAddress))
    }

    /// Autoconfigure a new account from an `EmailAddress`.
    ///
    /// - Parameter emailAddress: The email address to autoconfigure.
    /// - Throws: An error if autoconfiguration fails.
    /// - Returns: A configured `Account` instance.
    public static func autoconfigured(_ emailAddress: EmailAddress) async throws -> Self {
        try await Self(emailAddress).autoconfigured()
    }

    /// Autoconfigure a new account using its ``EmailAddress``.
    ///
    /// - Throws: An error if autoconfiguration fails or email address is not found.
    /// - Returns: A configured `Account` instance.
    public func autoconfigured() async throws -> Self {
        do {
            guard let emailAddress else {
                throw AccountError.emailAddressNotFound
            }
            let autoconfig: (ClientConfig, Source) = try await URLSession.lookup.autoconfig(emailAddress.value)
            var account: Self = Self(
                id: id,
                name: emailAddress.value,
                identities: [
                    emailAddress
                ],
                servers: (autoconfig.0.emailProvider?.servers ?? []).compactMap { Server($0) }
            )
            account.autoconfigured = autoconfig.1  // Source
            return account
        } catch {
            throw AccountError.autoconfig(error)
        }
    }
}

/// Adds support for configuring accounts specifically for JMAP and Fastmail.
extension Account {
    /// Finds the servers for the account's address: JMAP where the provider offers it, and IMAP and SMTP.
    ///
    /// With a password account, JMAP comes first when it's there, and the other servers are kept to fall back on.
    ///
    /// - Throws: ``AccountError/autoconfig(_:)`` if neither was found.
    public func configured() async throws -> Self {
        guard let emailAddress else {
            throw AccountError.emailAddressNotFound
        }
        async let advertised: [(host: String, port: Int)] = Self.advertisedJMAP(emailAddress)
        let found: Result<Self, Error>
        do {
            found = .success(try await autoconfigured())
        } catch {
            found = .failure(error)
        }
        var account: Self = (try? found.get()) ?? Account(id: id, name: emailAddress.value, identities: [emailAddress])
        if account.authenticationType == .oauth2 {
            do {
                _ = try await OAuth2.configuration(emailAddress.value)
                return account  // Its tokens are for IMAP
            } catch URLError.unsupportedURL {
                account.authenticationType = .password  // The provider has a sign-in page, but doesn't know this app
            } catch {
                return account
            }
        }

        // The servers that DNS names first, then likely ones
        let domain: String = String(emailAddress.value.split(separator: "@").last ?? "")
        let named: [(host: String, port: Int)] = await advertised
        let likely: [String] = [account.server(.imap)?.hostname, domain].compactMap { $0 }.filter { !$0.isEmpty }
        for (host, port, isAdvertised) in named.map({ ($0.host, $0.port, true) }) + likely.map({ ($0, 443, false) }) {
            guard await URLSession.lookup.jmapIsOffered(host: host, port: port, isAdvertised: isAdvertised) else { continue }
            let server: Server = Server(
                .jmap, connectionSecurity: .tls, authenticationType: .password, username: emailAddress.value, hostname: host, port: port)
            account.servers.insert(server, at: 0)
            return account
        }
        _ = try found.get()
        return account
    }

    // From the domain's SRV record (RFC 8620, section 2.2), and for domains at Fastmail from its mail servers
    private static func advertisedJMAP(_ emailAddress: EmailAddress) async -> [(host: String, port: Int)] {
        let records: [SRVRecord] = (try? await DNSResolver.querySRV(emailAddress.value, service: .jmap)) ?? []
        let servers: [(host: String, port: Int)] = records.sorted { $0.priority < $1.priority }.map { ($0.host, Int($0.port)) }
        guard servers.isEmpty, (try? await emailAddress.isFastmail) == true else { return servers }
        return [("api.fastmail.com", 443)]
    }
}

/// Adds properties for accessing IMAP and JMAP clients associated with the account.
extension Account {
    /// Runs `operation` with the account's signed-in IMAP client, connecting first if needed. See ``AccountConnection``.
    ///
    /// Signs in with a current credential, and once more with a new token if the server turns an OAuth token away (see
    /// `IMAPClient.authenticate(with:invalidate:)`).
    ///
    /// - Parameter isRepeatable: Whether `operation` only reads. If the server had closed the connection since it was last
    ///   used, as servers do after a while, the operation then runs again on a new one.
    func withIMAP<T>(isRepeatable: Bool = false, _ operation: (IMAPClient) async throws -> T) async throws -> T {
        let connection: AccountConnection = .shared(id)
        return try await connection.exclusively {
            if let client: IMAPClient = connection.imap, client.isConnected {
                do {
                    return try await operation(client)
                } catch IMAPError.notConnected, IMAPError.serverDisconnected {
                    connection.imap = nil
                    guard isRepeatable else { throw IMAPError.serverDisconnected }
                } catch IMAPError.timedOut(let seconds) {
                    connection.imap = nil  // The answer could still arrive, and be taken for the next command's
                    throw IMAPError.timedOut(seconds: seconds)
                }
            }
            guard let server: Server = server(.imap) else {
                throw IMAPError.serverProtocolMismatch
            }
            let client: IMAPClient = IMAPClient(try IMAP.Server(server, authorization: .none))
            try await client.connect()
            try await client.authenticate(with: imapAuthentication, invalidate: invalidate)
            connection.imap = client
            return try await operation(client)
        }
    }

    /// The IMAP credential to sign in with, from ``AuthorizationProvider``.
    ///
    /// - Throws: ``IMAPError/authenticationCredentialNotFound`` if the account has no credential, or an error from
    ///   ``AuthorizationProvider/authorization(for:)``.
    func imapAuthentication() async throws -> IMAP.Authentication {
        let authorization: Authorization = try await AuthorizationProvider.shared.authorization(for: self)
        return try imapAuthentication(authorization)
    }

    // Some servers know the user by another name than the email address
    private func imapAuthentication(_ authorization: Authorization) throws -> IMAP.Authentication {
        guard let authentication: IMAP.Authentication = IMAP.Authentication(authorization: authorization) else {
            throw IMAPError.authenticationCredentialNotFound
        }
        guard case .plain(_, let password) = authentication, let username: String = server(.imap)?.username, !username.isEmpty else {
            return authentication
        }
        return .plain(username, password: password)
    }

    /// Signs in to the account's servers and out again, to check the settings before they're saved.
    ///
    /// - Parameter authorization: The credential to try; `nil` for the stored one.
    /// - Throws: ``IMAPError``, ``SMTPError`` or ``JMAPError`` saying what went wrong.
    public func verify(_ authorization: Authorization? = nil) async throws {
        switch emailProtocol {
        case .imap:
            guard let server: Server = server(.imap) else {
                throw IMAPError.serverProtocolMismatch
            }
            let client: IMAPClient = IMAPClient(try IMAP.Server(server, authorization: .none))
            try await client.connect()
            defer { try? client.disconnect() }
            if let authorization {
                try await client.authenticate(try imapAuthentication(authorization))
            } else {
                try await client.authenticate(with: imapAuthentication, invalidate: invalidate)
            }
            try? await client.logout()
            guard let outgoing: Server = self.server(.smtp), !outgoing.hostname.isEmpty else { return }
            let credential: Authorization
            if let authorization {
                credential = authorization
            } else {
                credential = try await AuthorizationProvider.shared.authorization(for: self)
            }
            try await SMTPClient(try SMTP.Server(outgoing, authorization: credential)).verify()
        case .jmap:
            guard let server: Server = server(.jmap) else {
                throw JMAPError.serverProtocolMismatch
            }
            let client: JMAPClient = try await .session(try JMAP.Server(server, authorization: authorization ?? self.authorization))
            guard client.session != nil else {
                throw JMAPError.sessionNotFound
            }
        }
    }

    /// Closes the account's connection, so that the next request connects with the current settings and credential.
    func disconnect() {
        AccountConnection.forget(id)
    }

    /// Tell ``AuthorizationProvider`` that a server rejected this credential's OAuth token, so the next sign-in
    /// refreshes it. Does nothing for a password.
    func invalidate(_ rejected: IMAP.Authentication) async {
        guard let token: String = rejected.oauthToken else { return }
        await AuthorizationProvider.shared.invalidate(token, for: self)
    }

    /// Runs `operation` with the account's signed-in JMAP client, starting a session first if needed.
    func withJMAP<T>(_ operation: (JMAPClient) async throws -> T) async throws -> T {
        let connection: AccountConnection = .shared(id)
        return try await connection.exclusively {
            if let client: JMAPClient = connection.jmap, client.session != nil {
                do {
                    return try await operation(client)
                } catch let error as JMAPError where error == .signInRefused {
                    connection.jmap = nil  // Sign in again next time, in case the credential changed
                    throw error
                }
            }
            guard let server: Server = server(.jmap) else {
                throw JMAPError.serverProtocolMismatch
            }
            let authorization: Authorization = try await AuthorizationProvider.shared.authorization(for: self)
            let client: JMAPClient = try await .session(try JMAP.Server(server, authorization: authorization))
            guard client.session != nil else {
                throw JMAPError.sessionNotFound
            }
            connection.jmap = client
            return try await operation(client)
        }
    }

}

/// Adds functions for accessing emails and email details from the account.
extension Account {
    /// How many of a mailbox's newest messages ``emails(in:)`` fetches.
    ///
    /// Fetching every message instead can take minutes on a large mailbox, longer than the client waits for a command,
    /// and holds up the account's other commands on the shared connection meanwhile. thunderbird-android syncs a
    /// folder's newest 25 messages by default (`AccountDefaultsProvider.DEFAULT_VISIBLE_LIMIT`):
    /// https://github.com/thunderbird/thunderbird-android/blob/9368fc26317eacf8701fb2fbd30328957cfaf90c/core/android/account/src/main/kotlin/net/thunderbird/core/android/account/AccountDefaultsProvider.kt#L46-L51
    public static let visibleLimit: Int = 25

    /// The most emails to fetch again when a list that has grown is refreshed.
    public static let refreshLimit: Int = 200

    /// Fetches the newest emails in the specified mailbox, up to ``visibleLimit``.
    public func emails(in mailbox: Mailbox = Mailbox("INBOX", role: .inbox)) async throws -> [Email] {
        try await page(of: mailbox).emails
    }

    /// Fetches some of a mailbox's emails, newest first.
    ///
    /// Each returned email records the mailbox's name and UIDVALIDITY, so ``email(_:)`` can open the same mailbox later
    /// and tell whether its UIDs still mean the same messages. Messages flagged `\Deleted` are left out, so there may be
    /// fewer than `limit` even if there are older ones; thunderbird-android leaves them out of a sync too (`NOT DELETED`).
    ///
    /// - Parameters:
    ///   - mailbox: The mailbox.
    ///   - limit: The most emails to fetch.
    ///   - text: Only fetch emails that contain all of these words, anywhere.
    ///   - filter: Only fetch emails that it lets through.
    ///   - email: Only fetch emails older than this one, the last of the page before.
    ///   - isEverywhere: Search all other mailboxes too, except the trash and junk. Each email says where it is. IMAP can
    ///     only search one mailbox.
    /// - Throws: An error if fetching fails, or ``IMAPError/unexpectedResponse(_:)`` if the server didn't say how many
    ///   messages the mailbox holds, or if it renumbered them since `email` was fetched.
    public func page(of mailbox: Mailbox, limit: Int = visibleLimit, containing text: String? = nil, filter: EmailFilter = .all, after email: Email? = nil, isEverywhere: Bool = false)
        async throws -> EmailPage
    {
        switch emailProtocol {
        case .imap:
            return try await withIMAP(isRepeatable: true) { client in
                let status: IMAP.Mailbox.Status = try await client.select(mailbox: IMAP.Mailbox.Name(mailbox.name))
                if let expected: UIDValidity = email?.uidValidity, let actual: UIDValidity = status.uidValidity, actual != expected {
                    throw IMAPError.unexpectedResponse("UIDVALIDITY of \(mailbox.name) changed")
                }
                // A server MUST report it: "The server MUST return the following untagged responses: EXISTS …" (RFC 9051,
                // section 6.3.2). Without it the newest messages can't be found, and fetching all of them is what this
                // avoids.
                guard var count: Int = status.messageCount else {
                    throw IMAPError.unexpectedResponse("SELECT \(mailbox.name) didn't report a message count")
                }
                guard count > 0 else {
                    return EmailPage()  // Fetching from an empty mailbox is an error on some servers
                }
                var isSearch: Bool = text != nil || filter != .all
                if let uid: UID = email?.uid, !isSearch {
                    if let number: Int = try await client.sequenceNumber(of: uid) {
                        count = number - 1
                    } else {
                        isSearch = true  // It was removed, so its place isn't known. Finding all older ones takes longer.
                    }
                }
                let messages: MessageSet
                let hasOlder: Bool
                if isSearch {
                    let uids: [UID] = try await client.search(text, isUnseen: filter == .unread, isFlagged: filter == .flagged, before: email?.uid)
                    guard let newest: UIDSet = UIDSet(uids.suffix(limit)) else { return EmailPage() }
                    messages = try await client.fetch(uid: newest)
                    hasOlder = uids.count > limit
                } else {
                    guard let newest: SequenceSet = SequenceSet.newest(limit, of: count) else { return EmailPage() }
                    messages = try await client.fetch(newest)
                    hasOlder = count > limit
                }
                return EmailPage(emails: Self.emails(messages, mailboxName: mailbox.name, uidValidity: status.uidValidity), hasOlder: hasOlder)
            }
        case .jmap:
            return try await withJMAP { client in
                var conditions: [JMAP.Email.Condition] = text.map { [.text($0)] } ?? []
                switch filter {
                case .all: break
                case .unread: conditions.append(.notKeyword("\(JMAP.Email.Keyword.seen)"))
                case .flagged: conditions.append(.hasKeyword("\(JMAP.Email.Keyword.flagged)"))
                }
                var anchor: String? = email?.serverID
                if filter != .all, let received: Date = email?.received {
                    // It may have been read since, and so not be in the list anymore. The time goes on from there as well.
                    // Emails of the same second come again.
                    conditions.append(.before(received.addingTimeInterval(1.0)))
                    anchor = nil
                }
                if isEverywhere {
                    let mailboxes: [Mailbox] = try await client.mailboxes().map { Mailbox($0) }
                    let left: [Mailbox] = mailboxes.leftOut(of: mailbox)
                    if !left.isEmpty { conditions.append(.inMailboxOtherThan(left.map(\.id))) }
                    let (emails, state): ([JMAP.Email], String?) = try await client.emails(in: nil, limit: limit, where: conditions, after: anchor)
                    return EmailPage(
                        emails: emails.map { message in
                            var email: Email = Email(message)
                            email.location = mailboxes.location(of: message.mailboxIDs, besides: left)
                            return email
                        }, hasOlder: emails.count >= limit, state: state)
                }
                let (emails, state): ([JMAP.Email], String?) = try await client.emails(
                    in: try await Self.resolved(mailbox, client), limit: limit, where: conditions, after: anchor)
                return EmailPage(emails: emails.map { Email($0) }, hasOlder: emails.count >= limit, state: state)
            }
        }
    }

    // The inbox can be asked for before the mailboxes were listed, so its id may not be known
    static func resolved(_ mailbox: Mailbox, _ client: JMAPClient) async throws -> JMAP.Mailbox {
        guard mailbox.role == .inbox else { return JMAP.Mailbox(name: mailbox.name, id: mailbox.id) }
        guard let inbox: JMAP.Mailbox = try await client.mailboxes().first(where: { $0.role == .inbox }) else {
            throw JMAPError.method(.invalidArguments)
        }
        return inbox
    }

    /// Whether anything may have changed since a page was fetched. IMAP can't tell, so it always may have.
    public func hasChanges(since page: EmailPage) async throws -> Bool {
        guard emailProtocol == .jmap, let state: String = page.state else { return true }
        return try await withJMAP { try await $0.hasChangedEmails(since: state) }
    }

    /// The emails for fetched `messages`, newest first, leaving out messages flagged `\Deleted`.
    ///
    /// `\Deleted` marks a message for removal at the next expunge, so it's on its way out of the mailbox.
    /// thunderbird-android leaves such messages out when it syncs (`UID SEARCH … NOT DELETED` in `RealImapFolder`).
    ///
    /// - Parameters:
    ///   - messages: Fetched messages, by sequence number.
    ///   - mailboxName: The mailbox they were fetched from.
    ///   - uidValidity: That mailbox's UIDVALIDITY.
    static func emails(_ messages: MessageSet, mailboxName: String, uidValidity: UIDValidity?) -> [Email] {
        messages.keys.sorted().reversed().compactMap { number in
            guard let message: Message = messages[number], !message.flags.contains(.deleted) else {
                return nil
            }
            return Email(message, mailboxName: mailboxName, uidValidity: uidValidity)
        }
    }

    /// Fetches a single email by its identifier.
    ///
    /// UIDs are only unique within a mailbox, so this opens the email's `mailboxName` before fetching. An email
    /// without one is fetched from whichever mailbox the account's IMAP client last selected.
    ///
    /// The mailbox is opened read-only (`EXAMINE`), since reading needs no write access. If its UIDVALIDITY no longer
    /// matches the email's, the email's UID may now name another message, so this throws instead of fetching (see
    /// `UIDValidity`). thunderbird-android also downloads a message read-only, and drops a folder's stored messages
    /// when its UIDVALIDITY changes.
    ///
    /// - Parameter email: The email identifier to fetch.
    /// - Throws: An error if fetching fails, UID is not available, the mailbox's UIDVALIDITY changed, or protocol is
    ///   unsupported.
    /// - Returns: The fetched `Email` object.
    public func email(_ email: Email) async throws -> Email {
        switch emailProtocol {
        case .imap:
            guard let uid: UID = email.uid else {
                throw IMAPError.capabilityNotSupported("UID")
            }
            return try await withIMAP(isRepeatable: true) { client in
                if let mailboxName: String = email.mailboxName {
                    let status: IMAP.Mailbox.Status = try await client.examine(mailbox: IMAP.Mailbox.Name(mailboxName))
                    if let expected: UIDValidity = email.uidValidity, let actual: UIDValidity = status.uidValidity, actual != expected {
                        throw IMAPError.unexpectedResponse("UIDVALIDITY of \(mailboxName) changed")
                    }
                }
                let message: Message = try await client.fetch(uid: uid)
                return Email(message, mailboxName: email.mailboxName, uidValidity: email.uidValidity)
            }
        case .jmap:
            return try await withJMAP { client in
                guard let message: JMAP.Email = try await client.emails([email.serverID]).first else {
                    throw JMAPError.underlying(URLError(.resourceUnavailable))  // Deleted since it was listed
                }
                return Email(message, source: try await client.source(of: message))
            }
        }
    }
}

extension Account {
    /// The email that a link names, without its body, and the mailbox it's in: the inbox, or where a rule or another app
    /// put it.
    ///
    /// - Returns: `nil` if the link is about another account, or the email is gone.
    public func email(for link: MailLink) async throws -> (email: Email, mailbox: Mailbox)? {
        guard emailProtocol == .jmap else { return nil }
        return try await withJMAP { client in
            guard let id: String = link.messageID, client.mailAccountID == link.accountID else { return nil }
            guard let email: JMAP.Email = try await client.emails([id]).first else { return nil }
            let mailboxes: [Mailbox] = try await client.mailboxes().map { Mailbox($0) }
            return mailboxes.mailbox(holding: email.mailboxIDs).map { (Email(email), $0) }
        }
    }

    /// The emails that have these ids on the account's server, without their bodies, and where they are. Others are left out.
    public func emails(serverIDs ids: [String]) async throws -> [(email: Email, mailbox: Mailbox)] {
        guard emailProtocol == .jmap, !ids.isEmpty else { return [] }
        return try await withJMAP { client in
            let emails: [JMAP.Email] = try await client.emails(ids)
            guard !emails.isEmpty else { return [] }
            let mailboxes: [Mailbox] = try await client.mailboxes().map { Mailbox($0) }
            return emails.compactMap { email in mailboxes.mailbox(holding: email.mailboxIDs).map { (Email(email), $0) } }
        }
    }

    /// Whether a link is about this account.
    public func matches(_ link: MailLink) async throws -> Bool {
        guard emailProtocol == .jmap else { return false }
        return try await withJMAP { $0.mailAccountID == link.accountID }
    }
}

extension Account {
    /// An email's text and attachments, from the device if they were kept there.
    public func body(of email: Email) async throws -> EmailBody? {
        let kept: EmailBody? = await MailCache.shared.body(of: email, in: id)
        if let kept, !kept.isIncomplete { return kept }
        let body: EmailBody?
        do {
            body = try await self.email(email).body
        } catch {
            guard let kept, !(error is CancellationError) else { throw error }
            return kept
        }
        if let body {
            await MailCache.shared.save(body, of: email, in: id)
        }
        return body
    }
}

/// Extends `Account` with mailbox operations on the account's incoming server, for IMAP and JMAP alike.
///
/// These run off the main actor with the account's shared client, and take and return only `Sendable` values, so
/// main-actor code such as `MailboxManager` can call them without handing a client across actors.
extension Account {
    /// Fetch every mailbox on the account's incoming server.
    ///
    /// - Parameter previous: Mailboxes from an earlier fetch. An IMAP mailbox with the same name keeps its `id`,
    ///   because IMAP has no stable mailbox identifiers of its own.
    /// - Throws: An error if connecting, signing in or listing fails.
    /// - Returns: The mailboxes, in the order the server listed them.
    public func mailboxes(previous: [Mailbox] = []) async throws -> [Mailbox] {
        switch emailProtocol {
        case .imap:
            return try await withIMAP(isRepeatable: true) { client in
                let listed: [(IMAP.Mailbox, IMAP.Mailbox.Status?)] = try await client.list()
                let ids: [String: String] = Dictionary(previous.map { ($0.name, $0.id) }, uniquingKeysWith: { first, _ in first })
                return listed.map { Mailbox($0, id: ids[$0.0.path.name.description]) }  // Transfer ids from previous list
            }
        case .jmap:
            return try await withJMAP { client in try await client.mailboxes().map { Mailbox($0) } }
        }
    }

    /// Create a mailbox with the given name.
    ///
    /// - Parameters:
    ///   - name: The full name of the new mailbox.
    ///   - parentID: The `id` of the mailbox to create it in, for JMAP. For IMAP, the full name says where it goes.
    /// - Throws: An error if the server refuses or the request fails.
    public func createMailbox(_ name: String, in parentID: String? = nil) async throws {
        switch emailProtocol {
        case .imap:
            try await withIMAP { try await $0.create(mailbox: IMAP.Mailbox.Name(name)) }
        case .jmap:
            try await withJMAP { try await $0.create(mailbox: JMAP.Mailbox(name: name, parentID: parentID)) }
        }
    }

    /// Rename a mailbox.
    ///
    /// - Parameters:
    ///   - mailbox: The mailbox to rename.
    ///   - name: Its new full name.
    /// - Throws: An error if the server refuses or the request fails.
    public func rename(_ mailbox: Mailbox, to name: String) async throws {
        switch emailProtocol {
        case .imap:
            try await withIMAP { try await $0.rename(mailbox: IMAP.Mailbox.Name(mailbox.name), to: IMAP.Mailbox.Name(name)) }
        case .jmap:
            try await withJMAP { try await $0.update(mailbox: JMAP.Mailbox(name: name, isSubscribed: mailbox.isSubscribed, id: mailbox.id)) }
        }
    }

    /// Delete a mailbox.
    ///
    /// - Parameter mailbox: The mailbox to delete.
    /// - Throws: An error if the server refuses or the request fails.
    public func delete(_ mailbox: Mailbox) async throws {
        switch emailProtocol {
        case .imap:
            try await withIMAP { try await $0.delete(mailbox: IMAP.Mailbox.Name(mailbox.name)) }
        case .jmap:
            try await withJMAP { try await $0.destroy(mailbox: JMAP.Mailbox(name: mailbox.name, id: mailbox.id)) }
        }
    }

    /// Subscribe to a mailbox, or unsubscribe from it.
    ///
    /// - Parameters:
    ///   - mailbox: The mailbox to change.
    ///   - isSubscribed: Whether the account should be subscribed to it.
    /// - Throws: An error if the server refuses or the request fails.
    public func setSubscribed(_ mailbox: Mailbox, _ isSubscribed: Bool) async throws {
        switch emailProtocol {
        case .imap:
            try await withIMAP { client in
                if isSubscribed {
                    try await client.subscribe(mailbox: IMAP.Mailbox.Name(mailbox.name))
                } else {
                    try await client.unsubscribe(mailbox: IMAP.Mailbox.Name(mailbox.name))
                }
            }
        case .jmap:
            try await withJMAP { try await $0.update(mailbox: JMAP.Mailbox(name: mailbox.name, isSubscribed: isSubscribed, id: mailbox.id)) }
        }
    }
}

/// Private extension providing DNS-based checks for fastmail domains.
private extension EmailAddress {
    /// Checks asynchronously whether the email address is a Fastmail address by querying MX records.
    ///
    /// - Throws: An error if DNS query fails.
    /// - Returns: `true` if the email address domain's MX records indicate Fastmail, otherwise `false`.
    var isFastmail: Bool {
        get async throws {
            let records: [MXRecord] = try await DNSResolver.queryMX(value)
            for record in records {
                guard record.host.hasSuffix("messagingengine.com") else { continue }
                return true
            }
            return false
        }
    }
}

private extension URLSession {
    /// For finding settings: some of the servers asked may not exist, so it doesn't wait long for any of them.
    static let lookup: URLSession = {
        let configuration: URLSessionConfiguration = .ephemeral
        configuration.timeoutIntervalForRequest = 6.0
        return URLSession(configuration: configuration)
    }()
}
