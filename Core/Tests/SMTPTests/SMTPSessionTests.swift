// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation
import MIME
import NIOCore
import NIOPosix
@testable import SMTP
import Synchronization
import Testing

struct SMTPSessionTests {
    private static let email: Email = Email(
        sender: "s@example.com", recipients: ["a@example.com", "b@example.com"], copied: ["A@example.com"], blindCopied: ["c@example.com"], subject: "Hi",
        body: try! Body(part: Part(text: "One\n.two")))

    //Expect: Deliver once, with every recipient named once.
    @Test func send_deliversOnceToEveryone() async throws {
        let server: FakeServer = try await FakeServer()
        try await server.client().send(Self.email)
        let commands: [String] = server.received
        #expect(commands.filter { $0.hasPrefix("MAIL") } == ["MAIL FROM:<s@example.com>"])
        #expect(commands.filter { $0.hasPrefix("RCPT") } == ["RCPT TO:<a@example.com>", "RCPT TO:<b@example.com>", "RCPT TO:<c@example.com>"])
        #expect(commands.filter { $0 == "DATA" }.count == 1)
        #expect(commands.contains("..two"))
        #expect(commands.contains("AUTH PLAIN \(Data("\0user\0pass".utf8).base64EncodedString())"))
        #expect(commands.last == "QUIT")
    }

    //Expect: Send to nobody, and name the address.
    //Case: When the server turns one recipient down.
    @Test func send_sendsNothing_whenRecipientIsRefused() async throws {
        let server: FakeServer = try await FakeServer(["RCPT TO:<b@example.com>": "550 5.1.1 No such user"])
        await #expect(throws: SMTPError.recipientsRefused(["b@example.com"], "5.1.1 No such user")) { try await server.client().send(Self.email) }
        #expect(!server.received.contains("DATA"))
    }

    //Expect: Report what went wrong.
    @Test(arguments: [
        ("AUTH", "535 5.7.8 Wrong", SMTPError.signInRefused("5.7.8 Wrong")), ("MAIL", "550 Not yours", .senderRefused("Not yours")),
        (".", "554 Spam", .messageRefused("Spam")), (".", "close", .deliveryUnknown), ("MAIL", "close", .remoteConnectionClosed),
        ("EHLO", "250-Hi\r\n250 SIZE 10", .signInNotSupported), ("EHLO", "250-Hi\r\n250-AUTH PLAIN\r\n250 SIZE 10", .messageTooLarge(limit: 10)),
        ("EHLO", "hello?", .responseNotDecoded)
    ]) func send_reportsProblem(_ command: String, _ reply: String, _ expected: SMTPError) async throws {
        let server: FakeServer = try await FakeServer([command: reply])
        await #expect(throws: expected) { try await server.client().send(Self.email) }
    }

    //Expect: Sign in with a token.
    @Test func send_usesToken() async throws {
        let server: FakeServer = try await FakeServer(["EHLO": "250-Hi\r\n250 AUTH XOAUTH2"])
        try await server.client(.token("t")).verify()
        #expect(server.received.contains("AUTH XOAUTH2 \(Data("user=user\u{1}auth=Bearer t\u{1}\u{1}".utf8).base64EncodedString())"))
    }

    //Expect: Send no password.
    //Case: When the server doesn't offer STARTTLS, or somebody adds data before it starts.
    @Test(arguments: [
        (["EHLO": "250 Hi"], SMTPError.startTLSNotSupported),
        (["EHLO": "250-Hi\r\n250-AUTH PLAIN\r\n250 STARTTLS", "STARTTLS": "220 Go\r\n250 AUTH PLAIN"], .untrustedConnection)
    ]) func startTLS_sendsNoPassword(_ replies: [String: String], _ expected: SMTPError) async throws {
        let server: FakeServer = try await FakeServer(replies)
        await #expect(throws: expected) { try await server.client(security: .startTLS).send(Self.email) }
        #expect(!server.received.contains { $0.hasPrefix("AUTH") })
    }

    //Expect: Say that nothing answered.
    @Test func send_reportsClosedPort() async {
        let client: SMTPClient = SMTPClient(Server(.none, hostname: "127.0.0.1", username: "u", password: "p", port: 1), logger: nil)
        await #expect(throws: SMTPError.cannotConnect(host: "127.0.0.1")) { try await client.send(Self.email) }
    }
}

/// Answers each command with a set reply, or a friendly one. "close" ends the connection instead.
private final class FakeServer: Sendable {
    init(_ replies: [String: String] = [:]) async throws {
        let log: Log = Log()
        self.log = log
        channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(Handler(replies, log: log))
                }
            }
            .bind(host: "127.0.0.1", port: 0).get()
    }

    deinit {
        channel.close(promise: nil)
    }

    private let channel: Channel
    private let log: Log

    var received: [String] { log.lines.withLock { $0 } }

    func client(_ credential: Server.Credential = .password("pass"), security: ConnectionSecurity = .none) -> SMTPClient {
        SMTPClient(Server(security, hostname: "127.0.0.1", username: "user", credential: credential, port: channel.localAddress!.port!), logger: nil)
    }

    final class Log: Sendable {
        let lines: Mutex<[String]> = Mutex([])
    }

    final class Handler: ChannelInboundHandler, @unchecked Sendable {
        init(_ replies: [String: String], log: Log) {
            self.replies = replies
            self.log = log
        }

        private let replies: [String: String]
        private let log: Log
        private var isReadingMessage: Bool = false
        private var text: String = ""

        typealias InboundIn = ByteBuffer
        typealias OutboundOut = ByteBuffer

        private func write(_ reply: String, _ context: ChannelHandlerContext) {
            context.writeAndFlush(wrapOutboundOut(ByteBuffer(string: "\(reply)\r\n")), promise: nil)
        }

        private func answer(_ line: String, _ context: ChannelHandlerContext) {
            log.lines.withLock { $0.append(line) }
            if isReadingMessage, line != "." { return }
            isReadingMessage = line == "DATA"
            let set: String? = replies.first { line.hasPrefix($0.key) }?.value
            if set == "close" {
                context.close(promise: nil)
                return
            }
            let usual: String =
                switch line.prefix(4) {
                case "EHLO": "250-Hi\r\n250 AUTH PLAIN LOGIN"
                case "AUTH": "235 Welcome"
                case "DATA": "354 Go"
                default: "250 OK"
                }
            write(set ?? usual, context)
        }

        func channelActive(context: ChannelHandlerContext) {
            write("220 Fake", context)
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            text += String(buffer: unwrapInboundIn(data))
            var lines: [String] = text.components(separatedBy: "\r\n")
            text = lines.removeLast()
            for line in lines {
                answer(line, context)
            }
        }
    }
}
