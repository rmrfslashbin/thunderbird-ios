// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation

/// How to leave the mailing list that an email came from, as its sender says in the headers.
public enum Unsubscribe: Codable, Equatable, Sendable {
    /// Ask the list's server, which needs nothing else. See [RFC 8058](https://www.rfc-editor.org/info/rfc8058).
    case request(URL)
    /// Write to the list.
    case message(to: String, subject: String, text: String)
    /// Open a web page.
    case page(URL)

    /// Reads the headers, and picks the way that takes the least effort.
    ///
    /// - Parameters:
    ///   - list: The value of `List-Unsubscribe`, as [RFC 2369](https://www.rfc-editor.org/info/rfc2369) describes it.
    ///   - post: The value of `List-Unsubscribe-Post`.
    /// - Returns: `nil` if there is no way that can be used.
    public init?(_ list: String?, post: String? = nil) {
        let urls: [URL] = (list ?? "").matches(of: /<([^<>]+)>/).compactMap { URL(string: $0.output.1.filter { !$0.isWhitespace }) }
        func isWeb(_ url: URL, _ schemes: [String]) -> Bool { schemes.contains(url.scheme?.lowercased() ?? "") && url.host()?.isEmpty == false }
        if post?.filter({ !$0.isWhitespace }).lowercased() == "list-unsubscribe=one-click", let url: URL = urls.first(where: { isWeb($0, ["https"]) }) {
            self = .request(url)
        } else if let message: Self = urls.lazy.compactMap({ Self(mailto: $0) }).first {
            self = message
        } else if let url: URL = urls.first(where: { isWeb($0, ["https", "http"]) }) {
            self = .page(url)
        } else {
            return nil
        }
    }

    private init?(mailto url: URL) {
        guard url.scheme?.lowercased() == "mailto", let components: URLComponents = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.path.isEmailAddress
        else { return nil }
        func value(_ name: String) -> String? { components.queryItems?.first { $0.name.lowercased() == name }?.value }
        self = .message(to: components.path, subject: value("subject") ?? "unsubscribe", text: value("body") ?? "")
    }

    /// Asks the list's server to stop. It learns nothing but what the address already says.
    public static func request(_ url: URL, session: URLSession = .unsubscribing) async throws {
        var request: URLRequest = URLRequest(url: url, timeoutInterval: 20.0)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("List-Unsubscribe=One-Click".utf8)
        let (_, response): (Data, URLResponse) = try await session.data(for: request, delegate: NoRedirects())
        guard let status: Int = (response as? HTTPURLResponse)?.statusCode, 200..<300 ~= status else {
            throw URLError(.badServerResponse)
        }
    }

    // The answer must come from the address in the email. A redirect usually leads to a page that wants a click.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
        ) async -> URLRequest? { nil }
    }
}

extension URLSession {
    /// Sends no cookies and keeps nothing.
    public static let unsubscribing: URLSession = URLSession(configuration: .ephemeral)
}

extension OutgoingMessage {
    /// Writes to a mailing list to leave it, from the address that its email came to.
    public init(unsubscribingFrom email: Email, to address: String, subject: String, text: String, in account: Account) {
        self.init(from: account)
        if let own: EmailAddress = account.identity(in: email.to + email.cc + email.bcc) { setSender(own, in: account) }
        to = [EmailAddress(address)]
        self.subject = subject
        plainText = text  // Read by a program, so without a signature
    }
}
