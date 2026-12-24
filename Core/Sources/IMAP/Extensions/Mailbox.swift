// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation
import NIOCore
import NIOIMAPCore

public typealias Mailbox = NIOIMAPCore.MailboxInfo

extension Mailbox {
    public typealias Attribute = NIOIMAPCore.MailboxInfo.Attribute
    public typealias Name = NIOIMAPCore.MailboxName
    public typealias Path = NIOIMAPCore.MailboxPath
    public typealias Status = NIOIMAPCore.MailboxStatus
}

extension MailboxName: @retroactive CustomStringConvertible, @retroactive ExpressibleByStringLiteral {
    /// Encodes a name as it's shown to people, such as "Café", in the way that servers expect: `Caf&AOk-`.
    ///
    /// - Important: A name that a server sent in another encoding, against
    ///   [RFC 3501](https://www.rfc-editor.org/rfc/rfc3501#section-5.1.3), can't be given back to it this way.
    public init(_ string: String) {
        self = (try? MailboxPath.makeRootMailbox(displayName: string).name) ?? Self(ByteBuffer(string: string))
    }

    // MARK: CustomStringConvertible
    public var description: String { (try? MailboxPath(name: self))?.displayStringComponents().first ?? "" }

    // MARK: ExpressibleByStringLiteral
    public init(stringLiteral value: String) {
        self.init(value)
    }
}

extension MailboxPath: @retroactive CustomStringConvertible {
    public var lastPathComponent: String {
        guard let pathSeparator else {
            return name.description
        }
        return name.description.components(separatedBy: "\(pathSeparator)").last!
    }

    // MARK: CustomStringConvertible
    public var description: String { name.description }
}
