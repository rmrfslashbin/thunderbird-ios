// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import NIOIMAPCore

extension BodyStructure {
    /// Whether any part is a file the reader would list as an attachment.
    ///
    /// Pictures placed in the text and digital signatures don't count, so they don't put a paperclip on the message.
    var hasAttachments: Bool {
        switch self {
        case .multipart(let multipart):
            multipart.parts.contains { $0.hasAttachments }
        case .singlepart(let part):
            part.isAttachment
        }
    }
}

private extension BodyStructure.Singlepart {
    var isAttachment: Bool {
        if self.extension?.dispositionAndLanguage?.disposition?.kind == .attachment {
            return !isSignature
        }
        switch kind {
        case .basic:
            return fields.id == nil && !isSignature  // A content ID means the text refers to the part
        case .message:
            return true  // A forwarded message
        case .text:
            return false
        }
    }

    var isSignature: Bool {
        guard case .basic(let mediaType) = kind else { return false }
        return String(mediaType.sub).lowercased().hasSuffix("-signature")
    }
}
