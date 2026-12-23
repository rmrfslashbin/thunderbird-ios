// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import IMAP
import NIOCore
import NIOEmbedded
import NIOTLS
import Testing

struct ConnectionSecurityHandlerTests {
    //Expect: Ask for TLS, add the TLS handler, and be ready only after the handshake.
    //Case: When the server agrees, with its lines cut at any point.
    @Test func startTLS_isReady_afterHandshake() throws {
        let test: Fixture = try Fixture(.startTLS)
        try test.receive("* OK [CAPABILITY IMAP4rev1 STARTTLS] re")
        #expect(try test.sent() == nil)
        try test.receive("ady\r\n")
        #expect(try test.sent() == "TLS1 STARTTLS\r\n")
        try test.receive("* NOTE\r\nTLS1 OK Beg")
        #expect(test.tlsCount == 0)
        try test.receive("in TLS\r\n")
        #expect(test.tlsCount == 1)
        #expect(test.outcome == nil)
        test.channel.pipeline.fireUserInboundEventTriggered(TLSUserEvent.handshakeCompleted(negotiatedProtocol: nil))
        #expect(test.outcome == "ready")
    }

    //Expect: Close the connection without setting up TLS or sending anything else.
    //Case: When the server refuses STARTTLS or is already signed in, or when data was slipped in before the handshake.
    @Test(arguments: [
        ["* OK ready\r\n", "TLS1 NO Not today\r\n"],
        ["* OK ready\r\n", "TLS1 BAD Unknown command\r\n"],
        ["* OK ready\r\n", "TLS1 OK Begin TLS\r\n* CAPABILITY IMAP4rev1 AUTH=PLAIN\r\n"],
        ["* OK ready\r\n", "TLS1 OK Begin TLS\r\n*"],
        ["* OK ready\r\nTLS1 OK Begin TLS\r\n"],
        ["* PREAUTH signed in\r\n"],
        ["* BYE Too many connections\r\n"],
        [String(repeating: "x", count: 9000)]
    ])
    func startTLS_fails_whenServerDoesNotAgreeCleanly(_ lines: [String]) throws {
        let test: Fixture = try Fixture(.startTLS)
        for line in lines {
            try test.receive(line)
        }
        #expect(test.outcome == "failed")
        #expect(test.tlsCount == 0)
        #expect(!test.channel.isActive)
        #expect(try test.sent() == (lines.count == 2 ? "TLS1 STARTTLS\r\n" : nil))
        #expect(try test.sent() == nil)
    }

    //Expect: Wait for the handshake with TLS, and be ready at once without.
    //Case: When the connection isn't STARTTLS.
    @Test func otherSecurity_sendsNothing() throws {
        #expect(try Fixture(.none).outcome == "ready")
        let test: Fixture = try Fixture(.tls)
        #expect(test.outcome == nil)
        test.channel.pipeline.fireUserInboundEventTriggered(TLSUserEvent.handshakeCompleted(negotiatedProtocol: nil))
        #expect(test.outcome == "ready")
        #expect(try test.sent() == nil)
    }

    //Expect: Fail instead of waiting forever.
    //Case: When the server hangs up.
    @Test func fails_whenServerHangsUp() throws {
        let test: Fixture = try Fixture(.startTLS)
        try test.receive("* OK ready\r\n")
        test.channel.pipeline.fireChannelInactive()
        #expect(test.outcome == "failed")
    }
}

private final class Fixture {
    private final class TLS: ChannelInboundHandler {
        typealias InboundIn = ByteBuffer
    }

    let channel: EmbeddedChannel = EmbeddedChannel()
    private(set) var outcome: String?
    private(set) var tlsCount: Int = 0

    func receive(_ string: String) throws {
        try channel.writeInbound(ByteBuffer(string: string))
    }

    func sent() throws -> String? {
        try channel.readOutbound(as: ByteBuffer.self).map { String(buffer: $0) }
    }

    init(_ connectionSecurity: ConnectionSecurity) throws {
        try channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 143)).wait()
        let promise: EventLoopPromise<Void> = channel.eventLoop.makePromise()
        promise.futureResult.assumeIsolated().whenComplete { result in
            self.outcome = (try? result.get()) == nil ? "failed" : "ready"
        }
        let handler: ConnectionSecurityHandler = ConnectionSecurityHandler(connectionSecurity, promise: promise) {
            self.tlsCount += 1
            return TLS()
        }
        try channel.pipeline.syncOperations.addHandler(handler)
    }

    deinit {
        _ = try? channel.finish(acceptAlreadyClosed: true)
    }
}
