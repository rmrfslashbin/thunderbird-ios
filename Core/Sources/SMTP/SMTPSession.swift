// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation
import NIOCore
import NIOPosix
import NIOSSL

/// One connection to a server: set up securely, signed in, and used for one email.
final class SMTPSession {
    /// How long to wait for a reply. The standard allows for minutes, but someone is watching:
    /// https://www.rfc-editor.org/rfc/rfc5321#section-4.5.3.2
    private static let timeout: TimeAmount = .seconds(30)
    private static let deliveryTimeout: TimeAmount = .minutes(5)  // A server may scan an email before it accepts it

    /// Connects, sets up TLS and signs in.
    static func start(_ server: Server) async throws -> SMTPSession {
        let session: SMTPSession = try await connect(server)
        do {
            try await session.signIn()
            return session
        } catch {
            session.close()
            throw error
        }
    }

    private init(_ server: Server, channel: Channel, handler: ReplyHandler, secured: EventLoopPromise<Void>) {
        self.server = server
        self.channel = channel
        self.handler = handler
        self.secured = secured
    }

    private let server: Server
    private let channel: Channel
    private let handler: ReplyHandler
    private let secured: EventLoopPromise<Void>
    private var extensions: [String: String] = [:]  // What the server offers, by keyword

    private static func connect(_ server: Server) async throws -> SMTPSession {
        let group: EventLoopGroup = MultiThreadedEventLoopGroup.singleton
        let eventLoop: EventLoop = group.next()
        let secured: EventLoopPromise<Void> = eventLoop.makePromise()
        let handler: ReplyHandler = ReplyHandler(secured: secured)
        let channel: Channel
        do {
            channel = try await ClientBootstrap(group: eventLoop)
                .connectTimeout(.seconds(20))
                .channelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        if server.connectionSecurity == .tls {
                            try channel.pipeline.syncOperations.addHandler(try tlsHandler(server.hostname))
                        }
                        try channel.pipeline.syncOperations.addHandler(handler)
                    }
                }
                .connect(host: server.hostname, port: server.port)
                .get()
        } catch {
            secured.fail(error)
            throw error
        }
        let session: SMTPSession = SMTPSession(server, channel: channel, handler: handler, secured: secured)
        do {
            try await session.greet()
            return session
        } catch {
            session.close()
            throw error
        }
    }

    private static func tlsHandler(_ hostname: String) throws -> NIOSSLClientHandler {
        // An IP address can't be sent as a server name; without one, the certificate is checked against the address itself
        let isIPAddress: Bool = (try? SocketAddress(ipAddress: hostname, port: 0)) != nil
        let context: NIOSSLContext = try NIOSSLContext(configuration: .makeClientConfiguration())
        return try NIOSSLClientHandler(context: context, serverHostname: isIPAddress ? nil : hostname)
    }

    private func reply(within timeout: TimeAmount = timeout) async throws -> Reply {
        let (handler, eventLoop): (ReplyHandler, EventLoop) = (handler, channel.eventLoop)
        return try await eventLoop.flatSubmit { handler.next(on: eventLoop, within: timeout) }.get()
    }

    private func command(_ command: String, within timeout: TimeAmount = timeout) async throws -> Reply {
        guard !command.utf8.contains(where: { $0 == 0x0D || $0 == 0x0A }) else {
            throw SMTPError.response("A command can't have line breaks")
        }
        // Not awaited: if writing fails the connection closes, and waiting for the reply reports that
        channel.writeAndFlush(ByteBuffer(string: "\(command)\r\n"), promise: nil)
        return try await reply(within: timeout)
    }

    private func waitForTLS() async throws {
        let (handler, eventLoop): (ReplyHandler, EventLoop) = (handler, channel.eventLoop)
        let limit: Scheduled<Void> = eventLoop.scheduleTask(in: .seconds(20)) { handler.fail(SMTPError.timedOut) }
        defer { limit.cancel() }
        try await secured.futureResult.get()
    }

    private func greet() async throws {
        if server.connectionSecurity == .tls {
            try await waitForTLS()
        } else {
            secured.futureResult.whenFailure { _ in }
        }
        let greeting: Reply = try await reply()
        guard greeting.code == 220 else {
            throw SMTPError.response(greeting.text)
        }
        try await hello()
        if server.connectionSecurity == .startTLS {
            try await startTLS()
            try await hello()  // Only what the server says now, over TLS, counts
        }
        if server.connectionSecurity == .none {
            secured.succeed()  // Nothing to wait for
        }
    }

    private func hello() async throws {
        // Doesn't give away the device's name or address. The server sees where the connection comes from anyway.
        let reply: Reply = try await command("EHLO [127.0.0.1]")
        guard reply.code == 250 else {
            throw SMTPError.response(reply.text)
        }
        extensions = [:]
        for line in reply.lines.dropFirst() {
            let words: [Substring] = line.split(maxSplits: 1) { $0 == " " || $0 == "=" }  // Old servers write "AUTH=LOGIN"
            guard let keyword: Substring = words.first else { continue }
            extensions[keyword.uppercased(), default: ""] += " " + (words.count > 1 ? words[1].uppercased() : "")
        }
    }

    private func startTLS() async throws {
        guard extensions["STARTTLS"] != nil else {
            throw SMTPError.startTLSNotSupported
        }
        guard try await command("STARTTLS").code == 220 else {
            throw SMTPError.startTLSNotSupported
        }
        let (handler, channel, hostname): (ReplyHandler, Channel, String) = (handler, channel, server.hostname)
        try await channel.eventLoop.submit {
            guard !handler.hasUnreadData else {
                throw SMTPError.untrustedConnection
            }
            try channel.pipeline.syncOperations.addHandler(try Self.tlsHandler(hostname), position: .first)
        }.get()
        try await waitForTLS()
    }

    private func signIn() async throws {
        let methods: [Substring] = (extensions["AUTH"] ?? "").split(separator: " ")
        var reply: Reply
        switch server.credential {
        case .password(let password) where methods.contains("PLAIN"):
            reply = try await command("AUTH PLAIN \("\0\(server.username)\0\(password)".base64)")
        case .password(let password) where methods.contains("LOGIN"):
            reply = try await command("AUTH LOGIN")
            if reply.code == 334 {
                reply = try await command(server.username.base64)
            }
            if reply.code == 334 {
                reply = try await command(password.base64)
            }
        case .token(let token) where methods.contains("XOAUTH2"):
            reply = try await command("AUTH XOAUTH2 \("user=\(server.username)\u{01}auth=Bearer \(token)\u{01}\u{01}".base64)")
            if reply.code == 334 {
                reply = try await command("")  // The server explains in the challenge, and refuses after an empty answer
            }
        default:
            throw SMTPError.signInNotSupported
        }
        switch reply.code {
        case 235: break
        case 400..<500: throw SMTPError.response(reply.text)  // Can't check right now, which says nothing about the password
        default: throw SMTPError.signInRefused(reply.text)
        }
    }

    /// Delivers a message to every recipient, or to none of them.
    func deliver(_ message: Data, from sender: String, to recipients: [String]) async throws {
        if let limit: Int = extensions["SIZE"].flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }), limit > 0, message.count > limit {
            throw SMTPError.messageTooLarge(limit: limit)
        }
        let from: Reply = try await command("MAIL FROM:<\(sender)>")
        guard from.code == 250 else {
            throw SMTPError.senderRefused(from.text)
        }
        var refused: [String] = []
        var reason: String = ""
        for recipient in recipients {
            let reply: Reply = try await command("RCPT TO:<\(recipient)>")
            guard reply.code != 250, reply.code != 251 else { continue }
            refused.append(recipient)
            reason = reply.text
        }
        guard refused.isEmpty else {
            throw SMTPError.recipientsRefused(refused, reason)  // Nothing is sent, so correcting the address can't send it twice
        }
        let ready: Reply = try await command("DATA")
        guard ready.code == 354 else {
            throw SMTPError.messageRefused(ready.text)
        }
        var content: ByteBuffer = ByteBuffer(bytes: message.dotStuffed)
        content.writeString(".\r\n")
        channel.writeAndFlush(content, promise: nil)
        let accepted: Reply
        do {
            accepted = try await reply(within: Self.deliveryTimeout)
        } catch {
            throw SMTPError.deliveryUnknown  // The server may have it, so sending again could deliver it twice
        }
        guard accepted.code == 250 else {
            throw SMTPError.messageRefused(accepted.text)
        }
    }

    /// Says goodbye and closes the connection. What was delivered stays delivered, whatever happens here.
    func quit() async {
        _ = try? await command("QUIT", within: .seconds(3))
        close()
    }

    func close() {
        channel.close(promise: nil)
    }
}

private extension String {
    var base64: String { Data(utf8).base64EncodedString() }
}

extension Data {
    /// Ready to send after `DATA`: every line ends in CRLF, and lines that start with a dot have another one, because a dot
    /// by itself ends the message: https://www.rfc-editor.org/rfc/rfc5321#section-4.5.2
    ///
    /// Lone CR or LF characters become line ends here. Servers that disagree about them can be tricked into seeing a second
    /// message inside this one.
    var dotStuffed: Data {
        var result: Data = Data()
        result.reserveCapacity(count + count / 50)
        var isLineStart: Bool = true
        var previous: UInt8 = 0
        for byte in self {
            defer { previous = byte }
            switch byte {
            case 0x0A where previous == 0x0D: break  // Written with the CR
            case 0x0D, 0x0A:
                result.append(contentsOf: [0x0D, 0x0A])
                isLineStart = true
            default:
                if isLineStart, byte == UInt8(ascii: ".") {
                    result.append(byte)
                }
                result.append(byte)
                isLineStart = false
            }
        }
        if !isLineStart {
            result.append(contentsOf: [0x0D, 0x0A])
        }
        return result
    }
}
