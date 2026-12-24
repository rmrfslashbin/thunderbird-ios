// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation
import MIME
import NIOCore
import NIOIMAP

/// Saves a message in a mailbox: https://www.rfc-editor.org/rfc/rfc9051#section-6.3.12
struct AppendCommand: IMAPCommand {
    let message: Data
    let mailboxName: MailboxName
    let flags: [Flag]

    init(_ message: Data, to mailboxName: MailboxName, flags: [Flag]) {
        self.message = message
        self.mailboxName = mailboxName
        self.flags = flags
    }

    // MARK: IMAPCommand
    typealias Result = Void
    typealias Handler = TaggedResultHandler

    var name: String { "append" }
    var timeout: Int64 { .timeout + Int64(message.count / 50_000) }  // More for large files on a slow connection

    func parts(_ tag: String) -> [CommandStreamPart] {
        [
            .append(.start(tag: Command.Tag(stringLiteral: tag), appendingTo: mailboxName)),
            .append(.beginMessage(message: AppendMessage(options: AppendOptions(flagList: flags), data: AppendData(byteCount: message.count)))),
            .append(.messageBytes(ByteBuffer(bytes: message))),
            .append(.endMessage),
            .append(.finish)
        ]
    }

    func tagged(_ tag: String) -> TaggedCommand {
        TaggedCommand(tag: Command.Tag(stringLiteral: tag), command: .noop)  // Not used; an append isn't a single part
    }
}

/// Waits for the reply to its own command. What the server reports in the meantime, such as new messages and changed flags,
/// is neither a success nor a failure.
class TaggedResultHandler: IMAPCommandHandler, @unchecked Sendable {

    // MARK: IMAPCommandHandler
    typealias InboundIn = Response
    typealias InboundOut = Response
    typealias Result = Void

    var clientBug: String? = nil
    let promise: EventLoopPromise<Result>
    let tag: String

    required init(tag: String, promise: EventLoopPromise<Result>) {
        self.promise = promise
        self.tag = tag
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        if case .tagged(let response) = unwrapInboundIn(data), "\(response.tag)" == tag {
            clientBug = unwrapInboundIn(data).clientBug
            switch response.state {
            case .bad(let text), .no(let text): promise.fail(IMAPError.commandFailed(text.text))
            case .ok: promise.succeed()
            }
        }
        context.fireChannelRead(data)
    }
}
