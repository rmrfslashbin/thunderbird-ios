// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

#if os(iOS)
import AuthenticationServices
import Autoconfiguration
import NewMail
import OSLog
import SwiftUI
import UIKit

/// The sign-in to Underveil, for notifications about new mail and for ``RelatedSearch``. It has nothing to do with the mail
/// accounts.
@MainActor
final class NotificationSignIn {
    static let shared: NotificationSignIn = NotificationSignIn()

    enum Failure: Error {
        /// There is no sign-in, or it has ended.
        case signedOut
        /// iOS closed the page itself, as it does when it hasn't linked this app to the site.
        case closedBySystem
        /// The page returned something that doesn't belong to this sign-in.
        case unexpectedAnswer
    }

    struct Tokens: Codable, Equatable {
        let access: String
        let refresh: String
        let expiration: Date

        init(access: String, refresh: String, expiration: Date) {
            self.access = access
            self.refresh = refresh
            self.expiration = expiration
        }

        init(_ response: TokenResponse, refresh: String = "") {
            self.init(access: response.accessToken, refresh: response.refreshToken ?? refresh, expiration: response.expiration())
        }
    }

    static let callback: (host: String, path: String) = ("webby.sigler.io", "/mail/oauth-callback")

    private static let configuration: OAuth2.Configuration = try! OAuth2.Configuration(
        authURI: "https://auth.webby.sigler.io/api/oidc/authorization",
        tokenURI: "https://auth.webby.sigler.io/api/oidc/token",
        redirectURI: "https://\(callback.host)\(callback.path)",
        responseType: "code",
        scope: ["openid", "profile", "email", "groups", "offline_access"],
        clientID: "underveil-platform")

    /// Where the tokens are kept.
    struct Storage {
        let read: () -> String?
        /// `nil` deletes them. Returns whether it worked.
        let write: (String?) -> Bool

        static var keychain: Self {
            let keychain: Keychain = Keychain(service: "notification-sign-in")
            return Self {
                keychain.read("tokens").text
            } write: { text in
                guard let text else {
                    keychain.delete("tokens")
                    return true
                }
                return keychain.write(text, for: "tokens")
            }
        }
    }

    /// - Parameters:
    ///   - storage: Where to keep the tokens.
    ///   - send: Asks the token endpoint.
    init(storage: Storage = .keychain, send: @escaping @Sendable (URLRequest) async throws -> TokenResponse = { try await URLSession.shared.token($0) }) {
        self.storage = storage
        self.send = send
    }

    private let storage: Storage
    private let send: @Sendable (URLRequest) async throws -> TokenResponse
    private let logger: Logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "notifications")
    private var renewal: Task<Tokens, Error>?

    private(set) var tokens: Tokens? {
        get { storage.read().flatMap { try? JSONDecoder().decode(Tokens.self, from: Data($0.utf8)) } }
        set {
            let text: String? = newValue.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) }
            if !storage.write(text) { logger.fault("The sign-in couldn't be saved") }  // The one before no longer works
        }
    }

    /// Shows the sign-in page. Someone who is already signed in there needn't type anything.
    func signIn(_ session: WebAuthenticationSession) async throws {
        let pkce: OAuth2.PKCE = OAuth2.PKCE()
        let state: String = UUID().uuidString
        let page: URL = Self.configuration.authURL(pkce: pkce).appending(queryItems: [URLQueryItem(name: "state", value: state)])
        let start: ContinuousClock.Instant = .now
        let answer: URL
        do {
            answer = try await session.authenticate(
                using: page, callback: .https(host: Self.callback.host, path: Self.callback.path), additionalHeaderFields: [:])
        } catch {
            throw Self.reason(error, after: .now - start)
        }
        let code: String = try Self.code(answer, state: state)
        tokens = Tokens(try await send(Self.request(Self.configuration.tokenURL(code, pkce: pkce))))
    }

    /// iOS reports the same error when someone cancels and when it closes the page itself. Nobody cancels within a second.
    static func reason(_ error: Error, after duration: Duration) -> Error {
        guard (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin, duration < .seconds(1) else { return error }
        return Failure.closedBySystem
    }

    func signOut() {
        renewal?.cancel()
        renewal = nil
        tokens = nil
    }

    /// A token that is valid for a while.
    func token() async throws -> String {
        if let renewal { return try await renewal.value.access }
        guard let tokens else { throw Failure.signedOut }
        guard tokens.expiration < .now.addingTimeInterval(120.0) else { return tokens.access }
        // The server forgets a refresh token once it was used, so nothing may come between its answer and saving it
        let task: Task<Tokens, Error> = Task {
            let background: UIBackgroundTaskIdentifier = UIApplication.shared.beginBackgroundTask()
            defer { UIApplication.shared.endBackgroundTask(background) }
            let renewed: Tokens = Tokens(try await send(Self.request(Self.configuration.refreshTokenURL(tokens.refresh))), refresh: tokens.refresh)
            try Task.checkCancellation()
            self.tokens = renewed
            return renewed
        }
        renewal = task
        defer { if renewal == task { renewal = nil } }
        do {
            return try await task.value.access
        } catch let error as TokenError where error.endsSignIn {
            if tokens.expiration > .now { return tokens.access }
            self.tokens = nil
            throw Failure.signedOut
        }
    }

    static func code(_ answer: URL, state: String) throws -> String {
        let items: [URLQueryItem] = URLComponents(url: answer, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.first(where: { $0.name == "state" })?.value == state,
            let code: String = items.first(where: { $0.name == "code" })?.value, !code.isEmpty
        else { throw Failure.unexpectedAnswer }
        return code
    }

    // The parameters go into the body, without the empty secret that some providers want
    static func request(_ url: URL) -> URLRequest {
        var components: URLComponents = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.percentEncodedQueryItems?.removeAll { $0.name == "client_secret" }
        let body: Data = Data((components.percentEncodedQuery ?? "").utf8)
        components.query = nil
        var request: URLRequest = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }
}

private extension TokenError {
    // A refresh token that the server can no longer read is reported as a bad request
    var endsSignIn: Bool {
        guard case .server(let code, _, _) = self else { return false }
        return ["invalid_grant", "invalid_request"].contains(code)
    }
}
#endif
