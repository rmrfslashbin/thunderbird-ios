// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation
@testable import JMAP
import Testing

struct ReadingTests {
    //Expect: Ask for the newest emails and their list details in one request.
    //Case: When listing a mailbox.
    @Test func request_combinesQueryAndGet() throws {
        let query: Email.QueryMethod = try Email.QueryMethod("a", filter: .inMailbox("m"), sort: [.newestFirst], limit: 25)
        let request: URLRequest = try .jmapAPI([query, Email.GetMethod("a", resultOf: query)], url: api, authorization: .bearer("t"))
        let body: Data = try #require(request.httpBody)
        let object: [String: Any] = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let calls: [[Any]] = try #require(object["methodCalls"] as? [[Any]])
        let first: [String: Any] = try #require(calls[0][1] as? [String: Any])
        let second: [String: Any] = try #require(calls[1][1] as? [String: Any])
        #expect(first["limit"] as? Int == 25)
        #expect((first["sort"] as? [[String: Any]])?.first?["isAscending"] as? Bool == false)
        #expect((second["#ids"] as? [String: String])?["resultOf"] == calls[0][2] as? String)
        #expect(second["ids"] == nil)
        #expect((second["properties"] as? [String])?.contains("preview") == true)
    }

    //Expect: Ask for emails that meet every condition, or for just the mailbox.
    @Test func filter_combinesConditions() throws {
        func object(_ conditions: [Email.Condition]) throws -> [String: Any] {
            let query: Email.QueryMethod = try Email.QueryMethod("a", filter: .all(conditions))
            let body: Data = try #require(try URLRequest.jmapAPI([query], url: api, authorization: .bearer("t")).httpBody)
            let calls: [[Any]] = try #require((try JSONSerialization.jsonObject(with: body) as? [String: Any])?["methodCalls"] as? [[Any]])
            return try #require((calls[0][1] as? [String: Any])?["filter"] as? [String: Any])
        }
        #expect((try object([.inMailbox("m")])["conditions"] as? [[String: Any]])?.count == 1)
        let both: [String: Any] = try object([.inMailbox("m"), .notKeyword("$seen")])
        #expect(both["operator"] as? String == "AND")
        #expect((both["conditions"] as? [[String: Any]])?.compactMap { $0["notKeyword"] as? String } == ["$seen"])
    }

    //Expect: Read every mailbox, with its parent, and no role for one the app doesn't know.
    //Case: When a server has roles of its own.
    @Test func mailbox_decodesUnknownRoleAndParent() throws {
        let json: String = #"[{"id":"1","name":"Snoozed","role":"snoozed","parentId":null},{"id":"2","name":"A","role":"inbox","parentId":"1"}]"#
        let mailboxes: [Mailbox] = try JSONDecoder().decode([Mailbox].self, from: Data(json.utf8))
        #expect(mailboxes.map(\.role) == [nil, .inbox])
        #expect(mailboxes.map(\.parentID) == [nil, "1"])
    }

    //Expect: Read dates with and without fractions.
    @Test func date_decodesFractions() throws {
        let json: String = #"["2026-12-23T23:24:27Z","2026-12-23T18:24:27-05:00","2026-12-23T23:24:27.500Z"]"#
        let dates: [Date] = try JSONDecoder(date: .jmap).decode([Date].self, from: Data(json.utf8))
        #expect(dates[0] == dates[1])
        #expect(abs(dates[2].timeIntervalSince(dates[0]) - 0.5) < 0.01)
    }

    //Expect: Use the main mail account, not one that is shared.
    @Test(arguments: [(#"{"urn:ietf:params:jmap:mail":"z"}"#, "z"), ("{}", "b")]) func session_choosesMailAccount(_ primary: String, _ expected: String) throws {
        let session: Session = try JSONDecoder().decode(Session.self, from: Data(sessionJSON(primary: primary).utf8))
        #expect(try session.mailAccountID == expected)
    }

    //Expect: Send the credential again only to the server that was asked for, and never without HTTPS.
    @Test(arguments: [
        ("https://mail.example.com/jmap/session", true), ("https://other.example.com/jmap/session", false), ("http://mail.example.com/jmap/session", false),
        ("https://mail.example.com:8443/jmap/session", false)
    ]) func redirect_keepsCredentialOnSameServer(_ target: String, _ expected: Bool) throws {
        var request: URLRequest = URLRequest(url: try #require(URL(string: target)))
        request.setAuthorization(.bearer("secret"))
        let actual: URLRequest = SameHostRedirects(.bearer("secret")).redirect(request, from: URL(string: "https://mail.example.com/.well-known/jmap"))
        #expect((actual.value(forHTTPHeaderField: "Authorization") != nil) == expected)
    }

    //Expect: Tell which ways to sign in a server names.
    @Test(arguments: [
        ("Bearer resource_metadata=\"https://api.example.com/\"", false, true), ("Bearer realm=\"x\", Basic realm=\"x\"", true, true),
        ("basic realm=\"x\"", true, false), ("", false, false)
    ]) func challenge_namesSchemes(_ header: String, _ basic: Bool, _ bearer: Bool) throws {
        let response: HTTPURLResponse = try #require(
            HTTPURLResponse(url: api, statusCode: 401, httpVersion: nil, headerFields: ["WWW-Authenticate": header]))
        #expect(response.accepts("Basic") == basic)
        #expect(response.accepts("Bearer") == bearer)
    }
}

@Suite(.serialized) struct JMAPServerTests {
    //Expect: Say what went wrong.
    //Case: When a server answers a sign-in with something other than a session.
    @Test(arguments: [
        (401, "{}", JMAPError.signInRefused), (404, "", .sessionNotFound), (200, "<html>", .sessionNotFound),
        (200, sessionJSON(accounts: "{}"), .signInRefused), (503, "", .underlying(URLError(.badServerResponse)))
    ]) func session_reportsProblem(_ status: Int, _ body: String, _ expected: JMAPError) async {
        await StubProtocol.answer(status, body)
        await #expect(throws: expected) { try await stubbed.jmapSession(host: "mail.example.com", authorization: .basic("u", "p")) }
    }

    //Expect: Report a method's error instead of an unreadable answer.
    @Test func api_reportsMethodError() async {
        await StubProtocol.answer(200, #"{"methodResponses":[["error",{"type":"accountNotFound"},"\#(UUID().uuidString)"]]}"#)
        await #expect(throws: JMAPError.method(.accountNotFound)) {
            try await stubbed.jmapAPI([Mailbox.GetMethod("a")], url: api, authorization: .bearer("t"))
        }
    }

    //Expect: Send nothing.
    //Case: When a session names an address without HTTPS.
    @Test func api_refusesInsecureAddress() async {
        await #expect(throws: URLError(.appTransportSecurityRequiresSecureConnection)) {
            try await stubbed.jmapAPI([Mailbox.GetMethod("a")], url: URL(string: "http://mail.example.com/")!, authorization: .bearer("t"))
        }
    }

    //Expect: Recognize JMAP, and not any other web server.
    @Test(arguments: [
        (200, sessionJSON(), false, true), (200, "<html>", true, false), (200, "{}", true, false), (401, "", true, true), (401, "", false, false),
        (404, "", true, false)
    ]) func isOffered(_ status: Int, _ body: String, _ isAdvertised: Bool, _ expected: Bool) async {
        await StubProtocol.answer(status, body)
        #expect(await stubbed.jmapIsOffered(host: "mail.example.com", isAdvertised: isAdvertised) == expected)
    }
}

private let api: URL = URL(string: "https://mail.example.com/jmap/")!

private let stubbed: URLSession = {
    let configuration: URLSessionConfiguration = .ephemeral
    configuration.protocolClasses = [StubProtocol.self]
    return URLSession(configuration: configuration)
}()

private func sessionJSON(primary: String = "{}", accounts: String? = nil) -> String {
    let mail: String = #""accountCapabilities":{"urn:ietf:params:jmap:mail":{}},"isReadOnly":false,"isPersonal":true"#
    let all: String = accounts ?? #"{"a":{"name":"no mail","isReadOnly":false,"isPersonal":true},"b":{"name":"b",\#(mail)},"z":{"name":"z",\#(mail)}}"#
    let urls: String = ["apiUrl", "downloadUrl", "uploadUrl", "eventSourceUrl"].map { "\"\($0)\":\"https://mail.example.com/jmap/\"" }.joined(separator: ",")
    return #"{"username":"u","capabilities":{"urn:ietf:params:jmap:core":{}},"accounts":\#(all),"primaryAccounts":\#(primary),\#(urls)}"#
}

private final class StubProtocol: URLProtocol {
    @MainActor static var reply: (Int, String) = (200, "")

    @MainActor static func answer(_ status: Int, _ body: String) {
        reply = (status, body)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let (status, body): (Int, String) = DispatchQueue.main.sync { MainActor.assumeIsolated { Self.reply } }
        client?.urlProtocol(
            self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
