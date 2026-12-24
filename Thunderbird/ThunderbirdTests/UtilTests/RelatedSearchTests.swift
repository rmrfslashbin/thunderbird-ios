// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

#if os(iOS)
import Core
import Foundation
import Testing
@testable import Thunderbird

struct RelatedSearchTests {
    // Answers like the services, and remembers what it was asked
    private actor Services {
        private(set) var asked: [String: String] = [:]
        private let statuses: [String: Int]

        init(_ statuses: [String: Int] = [:]) {
            self.statuses = statuses
        }

        private static let answers: [String: String] = [
            "email": """
            {"results":[
            {"type":"email","id":"1","score":0.7,"snippet":"s","source_ref":{"provider":"jmap","source_id":"home/abc"},
             "metadata":{"subject":"Quote","from":"ann@example.com","date":"2026-12-01T10:00:00Z","message_id":"<1@example.com>"}},
            {"type":"email","id":"2","score":0.61,"source_ref":{"provider":"proton","source_id":"INBOX:7"},
             "metadata":{"subject":"Old","from":"bob@example.com","date":"2020-12-01T10:00:00.123Z"}},
            {"type":"email","id":"3","score":0.5,"metadata":{"subject":"Unrelated"}}]}
            """,
            "document,package": """
            {"results":[{"type":"package","id":"4","score":0.6,"snippet":"Pump","metadata":{"tracking_number":"1Z","carrier":"UPS","status":"in_transit","sender":"Shop"}}]}
            """,
            "contact": """
            {"results":[{"type":"contact","id":"5","score":0.9,"metadata":{"display_name":"Ann Example","org":"Example","primary_email":"ann@example.com"}},
            {"type":"contact","id":"6","score":0.5,"metadata":{"display_name":"Someone Else"}}]}
            """,
            "api.engram.webby.sigler.io": """
            {"results":[{"id":"7","content":"# Pump\\n\\nReplaced in 2020.","score":0.5,"created_at":"2026-01-02T12:00:00Z","collections":["house"],"metadata":{"title":5}},
            {"id":"8","content":"Noise","score":0.2}]}
            """,
            "api.pbj.webby.sigler.io": """
            {"results":[{"entry":{"id":"9","content":"Call the plumber\\nabout the pump","status":"done","entry_date":"2026-12-03"},"distance":0.3},
            {"entry":{"id":"10","content":"Noise"},"distance":0.5}]}
            """
        ]

        func answer(_ request: URLRequest) throws -> (Data, URLResponse) {
            let body: [String: Any] = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any] ?? [:]
            let name: String = (body["types"] as? [String])?.joined(separator: ",") ?? request.url?.host() ?? ""
            asked[name] = body["query"] as? String
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
            let response: HTTPURLResponse = HTTPURLResponse(url: request.url!, statusCode: statuses[name] ?? 200, httpVersion: nil, headerFields: nil)!
            return (Data((Self.answers[name] ?? "").utf8), response)
        }
    }

    private func search(_ services: Services) -> RelatedSearch {
        RelatedSearch(token: { "token" }, send: { try await services.answer($0) })
    }

    //Expect: Everything that is close enough, and nothing else.
    @Test func find_all() async throws {
        let services: Services = Services()
        let results: RelatedSearch.Results = try await search(services).find(RelatedQuery("pump"))
        #expect(results.emails.map(\.id) == ["1", "2"])
        #expect(results.emails.map(\.serverID) == ["abc", nil])
        #expect(results.emails.allSatisfy { $0.date != nil })
        #expect(results.items(.task).map(\.title) == ["Call the plumber"])
        #expect(results.items(.task).first?.url?.absoluteString == "underveil://entry/9")
        #expect(results.items(.task).first?.isDone == true)
        #expect(results.items(.note).map(\.title) == ["Pump"])
        #expect(results.items(.note).first?.text == "Replaced in 2020.")
        #expect(results.items(.file).map(\.detail) == ["UPS · in transit"])
        #expect(results.items(.person).map(\.title) == ["Ann Example"])
        #expect(results.problem == nil)
        #expect(await services.asked.count == 5)
    }

    //Expect: One service that doesn't answer leaves the rest.
    @Test func find_incomplete() async throws {
        let results: RelatedSearch.Results = try await search(Services(["api.engram.webby.sigler.io": 503, "contact": 403])).find(RelatedQuery("pump"))
        #expect(results.items(.note).isEmpty)
        #expect(results.missing == [.notes, .people])
        #expect(results.emails.count == 2)
        #expect(results.items(.task).count == 1)
        #expect(results.problem != nil)
    }

    //Expect: The subject without prefixes, the sender, and the text without quotes and links.
    @Test func query_email() async throws {
        let email: Email = Email(
            from: [EmailAddress("ann@example.com", label: "Ann Example")], subject: "Re: FWD: AW[2]: Water pump",
            body: EmailBody(text: "Hi,\n\nsee https://example.com/a?b=c for it.\n> Older words\n\(String(repeating: "x", count: 2_000))"))
        let query: RelatedQuery = RelatedQuery(email)
        #expect(query.text.hasPrefix("Water pump\nAnn Example\nHi, see for it. xxx"))
        #expect(!query.text.contains("Older"))
        #expect(query.text.count < 700)
        #expect(query.person == "Ann Example")
    }

    //Expect: A subject that only looks like it has a prefix stays.
    @Test func query_subject() {
        #expect(RelatedQuery(Email(subject: "Reading list")).text == "Reading list")
    }
}
#endif
