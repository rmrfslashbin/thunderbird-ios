// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

#if os(iOS)
import AuthenticationServices
import Core
import Foundation
import Testing
@testable import Thunderbird

@MainActor struct NotificationSignInTests {
    private actor Endpoint {
        private(set) var requests: [String] = []

        func answer(_ request: URLRequest) -> Int {
            requests.append(String(decoding: request.httpBody ?? Data(), as: UTF8.self))
            return requests.count
        }
    }

    @MainActor private final class Saved {
        var text: String?
    }

    private let saved: Saved = Saved()
    private var storage: NotificationSignIn.Storage {
        .init {
            saved.text
        } write: {
            saved.text = $0
            return true
        }
    }

    private func save(expiration: Date) throws {
        let tokens: NotificationSignIn.Tokens = .init(access: "old", refresh: "refresh", expiration: expiration)
        saved.text = String(decoding: try JSONEncoder().encode(tokens), as: UTF8.self)
    }

    private func response(_ number: Int) throws -> TokenResponse {
        try JSONDecoder().decode(
            TokenResponse.self, from: Data(#"{"access_token":"new\#(number)","token_type":"bearer","expires_in":900,"refresh_token":"next\#(number)"}"#.utf8))
    }

    //Expect: Renew once, keep the new refresh token, and ask for nothing while the token is valid.
    @Test func token_renews() async throws {
        let endpoint: Endpoint = Endpoint()
        let signIn: NotificationSignIn = NotificationSignIn(storage: storage) { request in
            let number: Int = await endpoint.answer(request)
            try await Task.sleep(for: .milliseconds(50))
            return try await response(number)
        }
        try save(expiration: .now.addingTimeInterval(60.0))
        async let first: String = signIn.token()
        async let second: String = signIn.token()
        #expect(try await [first, second] == ["new1", "new1"])
        #expect(try await signIn.token() == "new1")
        #expect(signIn.tokens?.refresh == "next1")
        let requests: [String] = await endpoint.requests
        #expect(requests.count == 1)
        #expect(requests.first?.contains("refresh_token=refresh") == true)
        #expect(requests.first?.contains("client_secret") == false)
        signIn.signOut()
        await #expect(throws: NotificationSignIn.Failure.self) { try await signIn.token() }
    }

    //Expect: End the sign-in only when the server refuses it, not when it can't be reached.
    @Test(arguments: [
        (TokenError.server(code: "invalid_grant", description: nil, statusCode: 400), false), (.server(code: "invalid_request", description: nil, statusCode: 400), false),
        (.server(code: "invalid_client", description: nil, statusCode: 401), true), (.httpStatus(503), true), (.network(URLError(.notConnectedToInternet)), true)
    ]) func token_keepsSignIn(_ error: TokenError, _ keeps: Bool) async throws {
        let signIn: NotificationSignIn = NotificationSignIn(storage: storage) { _ in throw error }
        try save(expiration: .now.addingTimeInterval(-60.0))
        await #expect(throws: (any Error).self) { try await signIn.token() }
        #expect((signIn.tokens != nil) == keeps)
        // Still good for a minute
        try save(expiration: .now.addingTimeInterval(60.0))
        if !keeps { #expect(try await signIn.token() == "old") }
        #expect(signIn.tokens != nil)
        signIn.signOut()
    }

    //Expect: Tell a page that iOS closed from one that someone cancelled, and leave other errors alone.
    @Test func reason() {
        let cancelled: Error = ASWebAuthenticationSessionError(.canceledLogin)
        #expect(NotificationSignIn.reason(cancelled, after: .milliseconds(100)) as? NotificationSignIn.Failure == .closedBySystem)
        #expect((NotificationSignIn.reason(cancelled, after: .seconds(3)) as? ASWebAuthenticationSessionError)?.code == .canceledLogin)
        #expect(NotificationSignIn.reason(URLError(.timedOut), after: .milliseconds(100)) is URLError)
    }

    //Expect: Accept a code only if it answers this sign-in.
    @Test func code() throws {
        let page: String = "https://webby.sigler.io/mail/oauth-callback"
        #expect(try NotificationSignIn.code(try #require(URL(string: "\(page)?code=c&state=s")), state: "s") == "c")
        for query in ["code=c&state=other", "code=c", "state=s", "error=access_denied&state=s"] {
            #expect(throws: NotificationSignIn.Failure.self) { try NotificationSignIn.code(try #require(URL(string: "\(page)?\(query)")), state: "s") }
        }
    }
}
#endif
