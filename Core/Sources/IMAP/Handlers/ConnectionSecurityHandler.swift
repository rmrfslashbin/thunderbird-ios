// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import NIOCore
import NIOTLS

/// Gets a new connection ready for IMAP commands: waits for the TLS handshake or, for STARTTLS, asks the server for TLS
/// first and then waits for the handshake.
///
/// Goes between the TLS handler and the IMAP handler, and passes data through unchanged once the connection is ready.
///
/// A STARTTLS connection starts as plain text, which anyone on the network can read and change. So nothing but the
/// `STARTTLS` command is sent before the handshake, and anything that arrives along with the server's reply to it ends the
/// connection: it could only have been put there to be mistaken for part of the encrypted conversation (CVE-2011-0411).
final class ConnectionSecurityHandler: ChannelInboundHandler, @unchecked Sendable {
    /// Succeeds when commands can be sent; fails with the reason that they can't.
    let promise: EventLoopPromise<Void>

    /// - Parameters:
    ///   - connectionSecurity: How the server expects the connection to be protected.
    ///   - promise: Told when the connection is ready.
    ///   - tls: Makes the TLS handler to add after the server agrees to STARTTLS.
    init(_ connectionSecurity: ConnectionSecurity, promise: EventLoopPromise<Void>, tls: @escaping () throws -> ChannelHandler) {
        self.promise = promise
        self.tls = tls
        state =
            switch connectionSecurity {
            case .startTLS: .greeting
            case .tls: .handshake
            case .none: .ready
            }
    }

    private enum State {
        case greeting, reply, handshake, ready, failed
    }

    private static let tag: String = "TLS1"
    private static let lengthLimit: Int = 8192  // More than any greeting; a server that sends more isn't an IMAP server
    private let tls: () throws -> ChannelHandler
    private var state: State
    private var received: ByteBuffer = ByteBuffer()

    private func readLine() -> String? {
        guard let index: Int = received.readableBytesView.firstIndex(of: UInt8(ascii: "\n")) else { return nil }
        return received.readString(length: index - received.readerIndex + 1)
    }

    private func fail(_ error: Error, context: ChannelHandlerContext) {
        state = .failed
        promise.fail(error)
        context.close(promise: nil)
    }

    private func readGreeting(context: ChannelHandlerContext) {
        guard let line: String = readLine() else { return }
        // `PREAUTH` means already signed in, which leaves no way to ask for TLS (RFC 9051, section 11.3)
        guard line.uppercased().hasPrefix("* OK"), received.readableBytes == 0 else {
            fail(IMAPError.unexpectedResponse(line), context: context)
            return
        }
        state = .reply
        context.writeAndFlush(wrapOutboundOut(ByteBuffer(string: "\(Self.tag) STARTTLS\r\n")), promise: nil)
        context.fireChannelRead(wrapInboundOut(ByteBuffer(string: line)))  // The IMAP handler expects a greeting too
    }

    private func readReply(context: ChannelHandlerContext) {
        while let line: String = readLine() {
            guard line.hasPrefix("\(Self.tag) ") else { continue }
            guard line.uppercased().hasPrefix("\(Self.tag) OK") else {
                fail(IMAPError.capabilityNotSupported("STARTTLS"), context: context)
                return
            }
            guard received.readableBytes == 0 else {
                fail(IMAPError.unexpectedResponse("Data after STARTTLS"), context: context)
                return
            }
            state = .handshake
            do {
                try context.pipeline.syncOperations.addHandler(try tls(), position: .first)
            } catch {
                fail(error, context: context)
            }
            return
        }
    }

    // MARK: ChannelInboundHandler
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer
    typealias OutboundOut = ByteBuffer

    func handlerAdded(context: ChannelHandlerContext) {
        guard state == .ready else { return }
        promise.succeed()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard state == .greeting || state == .reply else {
            if state != .failed {
                context.fireChannelRead(data)
            }
            return
        }
        var buffer: ByteBuffer = unwrapInboundIn(data)
        received.writeBuffer(&buffer)
        guard received.readableBytes <= Self.lengthLimit else {
            fail(IMAPError.unexpectedResponse("Too much data before STARTTLS"), context: context)
            return
        }
        if state == .greeting {
            readGreeting(context: context)
        } else {
            readReply(context: context)
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if case .handshakeCompleted? = event as? TLSUserEvent, state == .handshake {
            state = .ready
            promise.succeed()
        }
        context.fireUserInboundEventTriggered(event)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        promise.fail(error)
        context.fireErrorCaught(error)
    }

    func channelInactive(context: ChannelHandlerContext) {
        promise.fail(IMAPError.serverDisconnected)
        context.fireChannelInactive()
    }
}
