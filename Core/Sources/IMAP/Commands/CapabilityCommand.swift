// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import NIOCore
import NIOIMAP

// Fetch advertised server capabilities
// https://www.iana.org/assignments/imap-capabilities/imap-capabilities.xhtml
struct CapabilityCommand: IMAPCommand {

    // MARK: IMAPCommand
    typealias Result = [Capability]
    typealias Handler = CapabilityHandler

    var name: String { "capability" }

    func tagged(_ tag: String) -> NIOIMAPCore.TaggedCommand {
        TaggedCommand(tag: Command.Tag(stringLiteral: tag), command: .capability)
    }
}

class CapabilityHandler: IMAPCommandHandler, @unchecked Sendable {

    // MARK: IMAPCommandHandler
    typealias InboundIn = Response
    typealias InboundOut = Response
    typealias Result = [Capability]

    var capabilities: Result = []
    var clientBug: String? = nil
    let promise: EventLoopPromise<Result>
    let tag: String

    required init(tag: String, promise: EventLoopPromise<Result>) {
        self.promise = promise
        self.tag = tag
    }

    /// The error to report when the server answers `NO`.
    func refusal(_ text: ResponseText) -> IMAPError {
        .commandFailed(text.text)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let response: Response = unwrapInboundIn(data)
        clientBug = response.clientBug
        switch response {
        case .tagged(let taggedResponse):
            switch taggedResponse.state {
            case .bad(let text):
                promise.fail(IMAPError.commandFailed(text.text))
            case .no(let text):
                promise.fail(refusal(text))
            case .ok(let text):
                // Many servers list the capabilities in the reply instead of in a response of their own
                if case .capability(let capabilities)? = text.code {
                    self.capabilities = capabilities.map { Capability($0) }
                }
                promise.succeed(capabilities)
            }
        case .untagged(let payload):
            switch payload {
            case .capabilityData(let capabilities):
                self.capabilities = capabilities.map { Capability($0) }
            default:
                break
            }
        default:
            break
        }
        context.fireChannelRead(data)
    }
}
