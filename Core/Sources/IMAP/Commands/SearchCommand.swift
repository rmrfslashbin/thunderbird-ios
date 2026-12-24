// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import NIOCore
import NIOIMAP

/// Finds messages in the selected mailbox. Returns their UIDs, lowest first.
struct UIDSearchCommand: IMAPCommand {
    let key: SearchKey

    // MARK: IMAPCommand
    typealias Result = [UID]
    typealias Handler = SearchHandler

    var name: String { "search" }

    func tagged(_ tag: String) -> NIOIMAPCore.TaggedCommand {
        TaggedCommand(tag: Command.Tag(stringLiteral: tag), command: .uidSearch(key: key, charset: key.isASCII ? nil : "UTF-8"))
    }
}

/// Finds the sequence numbers of messages in the selected mailbox.
struct SearchCommand: IMAPCommand {
    let key: SearchKey

    // MARK: IMAPCommand
    typealias Result = [UID]  // Numbers of either kind; see `SearchHandler`
    typealias Handler = SearchHandler

    var name: String { "search" }

    func tagged(_ tag: String) -> NIOIMAPCore.TaggedCommand {
        TaggedCommand(tag: Command.Tag(stringLiteral: tag), command: .search(key: key))
    }
}

class SearchHandler: IMAPCommandHandler, @unchecked Sendable {

    // MARK: IMAPCommandHandler
    typealias InboundIn = Response
    typealias InboundOut = Response
    typealias Result = [UID]

    private var found: Set<UID> = []
    var clientBug: String? = nil
    let promise: EventLoopPromise<Result>
    let tag: String

    required init(tag: String, promise: EventLoopPromise<Result>) {
        self.promise = promise
        self.tag = tag
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let response: Response = unwrapInboundIn(data)
        switch response {
        case .untagged(.mailboxData(.search(let numbers, _))):
            found.formUnion(numbers.map { UID(rawValue: $0.rawValue) })
        case .untagged(.mailboxData(.extendedSearch(let result))):
            for case .all(.set(let set)) in result.returnData {
                found.formUnion(set.set.map { UID(rawValue: $0.rawValue) })
            }
        case .tagged(let response) where "\(response.tag)" == tag:
            clientBug = unwrapInboundIn(data).clientBug
            switch response.state {
            case .bad(let text), .no(let text): promise.fail(IMAPError.commandFailed(text.text))
            case .ok: promise.succeed(found.sorted())
            }
        default:
            break
        }
        context.fireChannelRead(data)
    }
}

extension SearchKey {
    /// Messages that contain every word, in the headers or the text.
    static func words(in text: String) -> Self {
        .and(text.split(whereSeparator: \.isWhitespace).map { .text(ByteBuffer(string: String($0))) })
    }

    // Other text needs a charset
    fileprivate var isASCII: Bool {
        switch self {
        case .text(let text): text.readableBytesView.allSatisfy { $0 < 0x80 }
        case .and(let keys): keys.allSatisfy(\.isASCII)
        default: true
        }
    }
}
