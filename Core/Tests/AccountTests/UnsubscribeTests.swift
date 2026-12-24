// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import Account
import Foundation
import MIME
import Testing

struct UnsubscribeTests {
    private static let page: URL = URL(string: "https://list.example.com/u?id=1")!

    //Expect: Pick the way that takes the least effort, and nothing that can't be used.
    @Test(
        arguments: [
            ("<mailto:off@list.example.com>, <https://list.example.com/u?id=1>", "List-Unsubscribe=One-Click", Unsubscribe.request(page)),
            ("<mailto:off@list.example.com>, <https://list.example.com/u?id=1>", nil, .message(to: "off@list.example.com", subject: "unsubscribe", text: "")),
            ("<https://list.example.com/u?id=1>", nil, .page(page)), ("<https://list.example.com/\t u?id=1>", nil, .page(page)),
            ("<http://list.example.com/u>", "List-Unsubscribe=One-Click", .page(URL(string: "http://list.example.com/u")!)),
            ("<mailto:off%2B1@list.example.com?subject=Stop%20it&body=a%0Ab+c>", nil, .message(to: "off+1@list.example.com", subject: "Stop it", text: "a\nb+c")),
            ("<javascript:alert(1)>, <file:///etc/passwd>, <https:///nohost>", "List-Unsubscribe=One-Click", nil), ("https://list.example.com/u", nil, nil), ("", nil, nil),
            (nil, nil, nil)
        ] as [(String?, String?, Unsubscribe?)]) func headers(_ list: String?, _ post: String?, _ expected: Unsubscribe?)
    {
        #expect(Unsubscribe(list, post: post) == expected)
    }

    //Expect: Find the headers of a message, also folded ones.
    @Test func body() throws {
        let source: String = """
            Subject: News\r
            List-Unsubscribe: <mailto:off@list.example.com>,\r
             <https://list.example.com/u?id=1>\r
            List-Unsubscribe-Post: List-Unsubscribe=One-Click\r
            Content-Type: text/plain\r
            \r
            Hi\r
            """
        #expect(try EmailBody(body: try MIME.Body(source)).unsubscribe == .request(Self.page))
        #expect(try EmailBody(body: try MIME.Body("Subject: Hi\r\n\r\nList-Unsubscribe: <https://list.example.com>")).unsubscribe == nil)
    }

    //Expect: Write from the address that the email came to.
    @Test func message() {
        let account: Account = Account(name: "Me", identities: ["me@example.com", "shop@example.com"])
        let message: OutgoingMessage = OutgoingMessage(
            unsubscribingFrom: Email(to: [EmailAddress("Shop@example.com")]), to: "off@list.example.com", subject: "Stop", text: "", in: account)
        #expect(message.sender?.value.lowercased() == "shop@example.com")
        #expect(message.to.map(\.value) == ["off@list.example.com"])
        #expect(message.subject == "Stop")
    }

    //Expect: Send only what the standard asks for, and take nothing but a plain yes for an answer.
    @Test(arguments: [(200, true), (202, true), (302, false), (404, false)]) func request(_ status: Int, _ succeeds: Bool) async throws {
        let configuration: URLSessionConfiguration = .ephemeral
        configuration.protocolClasses = [ListServer.self]
        let url: URL = URL(string: "https://list.example.com/\(status)")!
        let result: Result<Void, Error> = await {
            do { return .success(try await Unsubscribe.request(url, session: URLSession(configuration: configuration))) } catch { return .failure(error) }
        }()
        #expect(((try? result.get()) != nil) == succeeds)
    }
}

// Answers with the status that the path names, if the request is right
private final class ListServer: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body: Data = request.httpBody ?? Data()
        if let stream: InputStream = request.httpBodyStream {
            stream.open()
            var buffer: [UInt8] = [UInt8](repeating: 0, count: 1024)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body.append(contentsOf: buffer[..<count]) }
        }
        let isRight: Bool = request.httpMethod == "POST" && String(decoding: body, as: UTF8.self) == "List-Unsubscribe=One-Click"
        let status: Int = isRight ? Int(request.url!.lastPathComponent)! : 500
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}
