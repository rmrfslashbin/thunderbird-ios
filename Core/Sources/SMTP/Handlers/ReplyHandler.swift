// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation
import NIOCore
import NIOTLS

/// A server's answer to one command: https://www.rfc-editor.org/rfc/rfc5321#section-4.2
struct Reply: Equatable, Sendable {
    let code: Int
    let lines: [String]

    /// The server's own words.
    var text: String { lines.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Reads replies, and hands them out one by one. Everything runs on the channel's event loop.
final class ReplyHandler: ChannelInboundHandler, @unchecked Sendable {
    /// - Parameter secured: Succeeds once TLS is set up.
    init(secured: EventLoopPromise<Void>) {
        self.secured = secured
    }

    private static let lengthLimit: Int = 65_536  // Far more than any reply; a server that sends more isn't a mail server
    private let secured: EventLoopPromise<Void>
    private var received: ByteBuffer = ByteBuffer()
    private var lines: [String] = []
    private var replies: [Reply] = []
    private var waiting: EventLoopPromise<Reply>?
    private var failure: Error?

    /// Whether the server sent anything that hasn't been read. Before TLS starts, that could come from someone else on the
    /// network, and must not be taken for the server's: https://www.rfc-editor.org/rfc/rfc3207#section-6
    var hasUnreadData: Bool { received.readableBytes > 0 || !lines.isEmpty || !replies.isEmpty }

    /// The next reply, within a time limit.
    func next(on eventLoop: EventLoop, within timeout: TimeAmount) -> EventLoopFuture<Reply> {
        if !replies.isEmpty {
            return eventLoop.makeSucceededFuture(replies.removeFirst())
        }
        if let failure {
            return eventLoop.makeFailedFuture(failure)
        }
        let promise: EventLoopPromise<Reply> = eventLoop.makePromise()
        waiting = promise
        let limit: Scheduled<Void> = eventLoop.scheduleTask(in: timeout) { self.fail(SMTPError.timedOut) }
        promise.futureResult.whenComplete { _ in limit.cancel() }
        return promise.futureResult
    }

    func fail(_ error: Error) {
        failure = failure ?? error
        secured.fail(error)
        waiting?.fail(error)
        waiting = nil
    }

    private func read(_ line: String) throws {
        guard line.count >= 3, let code: Int = Int(line.prefix(3)), (200..<600).contains(code) else {
            throw SMTPError.responseNotDecoded
        }
        lines.append(String(line.dropFirst(4)))
        guard line.dropFirst(3).first != "-" else { return }  // More lines follow
        let reply: Reply = Reply(code: code, lines: lines)
        lines = []
        if let waiting {
            self.waiting = nil
            waiting.succeed(reply)
        } else {
            replies.append(reply)
        }
    }

    // MARK: ChannelInboundHandler
    typealias InboundIn = ByteBuffer

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard failure == nil else { return }
        var buffer: ByteBuffer = unwrapInboundIn(data)
        received.writeBuffer(&buffer)
        do {
            while let index: Int = received.readableBytesView.firstIndex(of: UInt8(ascii: "\n")) {
                let line: String = received.readString(length: index - received.readerIndex + 1) ?? ""
                try read(line.trimmingCharacters(in: .newlines))
            }
            guard received.readableBytes <= Self.lengthLimit, lines.count <= 1000, replies.count <= 10 else {
                throw SMTPError.responseNotDecoded
            }
        } catch {
            fail(error)
            context.close(promise: nil)
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if case .handshakeCompleted? = event as? TLSUserEvent {
            secured.succeed()
        }
        context.fireUserInboundEventTriggered(event)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        fail(error)
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        fail(SMTPError.remoteConnectionClosed)
        context.fireChannelInactive()
    }
}
