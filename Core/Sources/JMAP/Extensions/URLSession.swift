// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation

/// Extends `URLSessions` with helpers for JMAP operators like fetching,
/// handling, parsing, and decoding.
/// - RFC 8620 (JMAP Core) — Method invocation and responses: https://datatracker.ietf.org/doc/rfc8620/
extension URLSession {
    /// Posts one or more JMAP methods and returns their parsed responses.
    ///
    /// - Parameters:
    ///   - methods: One or more ``Method``s for JMAP service to perform
    ///   - url: API endpoint URL from ``Session``
    ///   - authorization: ``Authorization`` credentials or token for request header
    /// - Returns: An array of typed ``MethodResponse`` values.
    /// - Throws: ``URLError`` if the request fails or the response cannot be decoded.
    public func jmapAPI(_ methods: [any Method], url: URL, authorization: Authorization) async throws -> [any MethodResponse] {
        guard url.scheme == "https" else {
            throw URLError(.appTransportSecurityRequiresSecureConnection)  // Never send the credential in the clear
        }
        let (data, response): (Data, URLResponse) = try await data(for: try .jmapAPI(methods, url: url, authorization: authorization))
        try response.checkStatus(data)
        let object: Any = try JSONSerialization.jsonObject(with: data)

        // Unwrap and map responses from "envelope" array
        guard let object: [String: Any] = object as? [String: Any],
            let responses: [[Any]] = object["methodResponses"] as? [[Any]], !responses.isEmpty
        else {
            throw URLError(.cannotDecodeContentData)
        }
        return try responses.map { response in

            // Parse each raw response into return response types
            guard response.count == 3,
                let name: String = response[0] as? String,
                let object: [String: Any] = response[1] as? [String: Any],
                let id: UUID = UUID(uuidString: response[2] as? String ?? "")
            else {
                throw URLError(.cannotDecodeContentData)
            }
            if name == "error" {
                throw JMAPError.method(MethodError(rawValue: object["type"] as? String ?? "") ?? .serverFail)
            }
            switch name.components(separatedBy: "/").last {
            case "get":

                // Map generic parts of [get response.](https://jmap.io/spec/rfc8620/#section-5.1)
                let notFound: [String] = object["notFound"] as? [String] ?? []
                guard let list: [Any] = object["list"] as? [Any]
                else {
                    throw URLError(.cannotDecodeContentData)
                }

                // Re-encode as `Decodable` data; now synthesized `Codable` conformance can be used for decoding models.
                let data: Data = try JSONSerialization.data(withJSONObject: list)
                return MethodGetResponse(name, data: data, notFound: notFound, state: object["state"] as? String, id: id)
            case "parse":
                return MethodParseResponse(parsed: object["parsed"] as? [String: Any] ?? [:], name: name, id: id)
            case "changes":
                guard let oldState: String = object["oldState"] as? String, let newState: String = object["newState"] as? String else {
                    throw URLError(.cannotDecodeContentData)
                }
                return MethodChangesResponse(isEmpty: oldState == newState, name: name, id: id)
            case "query":

                // Map generic parts of [query response.](https://jmap.io/spec/rfc8620/#section-5.5)
                guard let ids: [String] = object["ids"] as? [String],
                    let position: Int = object["position"] as? Int
                else {
                    throw URLError(.cannotDecodeContentData)
                }
                return MethodQueryResponse(name, ids: ids, position: position, total: object["total"] as? Int, id: id)
            case "set", "import":

                // Map generic parts of [set response.](https://jmap.io/spec/rfc8620/#section-5.3)
                func mapErrorValues(for key: String) -> [String: SetError] {
                    (object[key] as? [String: Any] ?? [:])
                        .mapValues { SetError($0) ?? .notFound }
                }

                let created: [String: Any] = object["created"] as? [String: Any] ?? [:]
                let updated: [String] = (object["updated"] as? [String: Any] ?? [:]).keys.map { "\($0)" }
                let destroyed: [String] = object["destroyed"] as? [String] ?? []
                return MethodSetResponse(
                    name,
                    created: created,
                    updated: updated,
                    destroyed: destroyed,
                    notCreated: mapErrorValues(for: "notCreated"),
                    notUpdated: mapErrorValues(for: "notUpdated"),
                    notDestroyed: mapErrorValues(for: "notDestroyed"),
                    id: id
                )
            case "echo":
                guard object["hello"] as? Bool != nil else {
                    throw URLError(.cannotDecodeContentData)
                }
                return MethodEchoResponse(name, id: id)
            default:
                throw URLError(.cannotDecodeContentData)
            }
        }
    }

    /// Fetches the JMAP Session object using a ``Server`` configuration.
    ///
    /// - Parameter server: The server configuration.
    /// - Returns: The decoded ``Session`` accounts, capabilities, and service URLs.
    /// - Throws: ``URLError`` for authentication failures or decoding issues.
    public func jmapSession(server: Server) async throws -> Session {
        try await jmapSession(host: server.host, port: server.port, authorization: server.authorization ?? .empty)
    }

    /// Fetches the JMAP Session object using host/port and authorization.
    /// - Parameters:
    ///   - host: Host name of the JMAP service provider.
    ///   - port: Optional port number.
    ///   - authorization: Authorization credentials or token.
    /// - Returns: The decoded ``Session`` accounts, capabilities, and service URLs.
    /// - Throws: ``URLError`` for authentication failures or decoding issues.
    public func jmapSession(host: String, port: Int? = nil, authorization: Authorization) async throws -> Session {
        var request: URLRequest = try .jmapSession(host: host, port: port, authorization: authorization)
        request.timeoutInterval = 15.0  // A small answer; a server that takes longer is likely another kind
        let (data, response): (Data, URLResponse) = try await data(for: request, delegate: SameHostRedirects(authorization))
        if let response: HTTPURLResponse = response as? HTTPURLResponse, response.statusCode == 401, case .basic = authorization, !response.accepts("Basic"),
            response.accepts("Bearer")
        {
            throw BearerRequired()
        }
        if (response as? HTTPURLResponse)?.statusCode == 404 {
            throw JMAPError.sessionNotFound
        }
        try response.checkStatus(data)
        guard let session: Session = try? JSONDecoder().decode(Session.self, from: data) else {
            throw JMAPError.sessionNotFound  // Another kind of web server
        }
        guard !session.accounts.isEmpty else {
            throw JMAPError.signInRefused  // Some servers also describe themselves to people who aren't signed in
        }
        return session
    }

    /// Whether a server offers JMAP, asked without signing in.
    ///
    /// - Parameter isAdvertised: Whether the provider names this server for JMAP. Otherwise a bare refusal isn't enough,
    ///   because other servers refuse every address too.
    public func jmapIsOffered(host: String, port: Int? = nil, isAdvertised: Bool = false) async -> Bool {
        guard let url: URL = try? .jmapSession(host: host, port: port) else { return false }
        var request: URLRequest = URLRequest(url: url, timeoutInterval: 5.0)
        request.setAccept()
        guard let (data, response): (Data, URLResponse) = try? await data(for: request), let response: HTTPURLResponse = response as? HTTPURLResponse else {
            return false
        }
        switch response.statusCode {
        case 200:
            let object: [String: Any]? = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            return (object?["capabilities"] as? [String: Any])?[Capability.Key.core.rawValue] != nil
        case 401: return isAdvertised || response.url?.path() != url.path()
        default: return false
        }
    }

    /// Downloads a blob, such as an email's source.
    func jmapDownload(_ url: URL, authorization: Authorization) async throws -> Data {
        guard url.scheme == "https" else {
            throw URLError(.appTransportSecurityRequiresSecureConnection)
        }
        var request: URLRequest = URLRequest(url: url)
        request.setAuthorization(authorization)
        let (data, response): (Data, URLResponse) = try await data(for: request)
        try response.checkStatus(data)
        return data
    }

    /// Keeps no cookies, credentials or copies of mail on disk.
    /// Stores data on the server for use in a method: https://www.rfc-editor.org/rfc/rfc8620#section-6.1
    ///
    /// - Returns: The id of the stored data.
    func jmapUpload(_ data: Data, type: String, to url: URL, authorization: Authorization) async throws -> String {
        guard url.scheme == "https" else {
            throw URLError(.appTransportSecurityRequiresSecureConnection)
        }
        var request: URLRequest = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setAuthorization(authorization)
        request.setContentType(type)
        let (data, response): (Data, URLResponse) = try await upload(for: request, from: data)
        if (response as? HTTPURLResponse)?.statusCode == 413 {
            throw JMAPError.set(.tooLarge)
        }
        try response.checkStatus(data)
        guard let id: String = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["blobId"] as? String else {
            throw URLError(.cannotDecodeContentData)
        }
        return id
    }

    static let jmap: URLSession = {
        let configuration: URLSessionConfiguration = .ephemeral
        configuration.timeoutIntervalForRequest = 30.0
        return URLSession(configuration: configuration)
    }()
}

/// The server takes access tokens but no passwords.
struct BearerRequired: Error {}

// The well-known address redirects to the session, and `URLSession` drops the credential on the way. It is sent again only
// to the server that was asked for.
final class SameHostRedirects: NSObject, URLSessionTaskDelegate {
    init(_ authorization: Authorization) {
        self.authorization = authorization
    }

    private let authorization: Authorization

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        redirect(request, from: response.url)
    }

    func redirect(_ request: URLRequest, from url: URL?) -> URLRequest {
        var request: URLRequest = request
        let isSameServer: Bool = request.url?.scheme == "https" && request.url?.host() == url?.host() && request.url?.port == url?.port
        if isSameServer {
            request.setAuthorization(authorization)
        } else {
            request.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        return request
    }
}

extension HTTPURLResponse {
    // Whether the server names a way to sign in: https://www.rfc-editor.org/rfc/rfc9110#section-11.6.1
    func accepts(_ scheme: String) -> Bool {
        let challenges: String = value(forHTTPHeaderField: "WWW-Authenticate") ?? ""
        return challenges.range(of: "(^|,)\\s*\(scheme)\\b(?!\\s*=)", options: [.regularExpression, .caseInsensitive]) != nil
    }
}

private extension URLResponse {
    func checkStatus(_ data: Data) throws {
        switch (self as? HTTPURLResponse)?.statusCode ?? 200 {
        case 200..<300: break
        case 401, 403: throw JMAPError.signInRefused
        default:
            if let error: RequestError = try? JSONDecoder().decode(RequestError.self, from: data) {
                throw JMAPError.request(error)
            }
            throw JMAPError.underlying(URLError(.badServerResponse))
        }
    }
}
