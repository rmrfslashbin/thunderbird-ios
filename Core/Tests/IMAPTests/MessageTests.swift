// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import IMAP
import NIOIMAPCore
import Testing

struct MessageTests {
    @Test func preview() {
        #expect(Message([.uid(1), .preview("Hello")]).preview == "Hello")
        #expect(Message([.uid(1)]).preview == nil)
        #expect(Message([Message.Component(.preview(PreviewText("Hello")))].compactMap(\.self)).preview == "Hello")
        #expect(Message.Component(.preview(nil)) == nil)
    }

    @Test func hasAttachments() {
        #expect(!Message([.uid(1)]).hasAttachments)
        #expect(!Message([.bodyStructure(.text)]).hasAttachments)
        #expect(Message([.bodyStructure(.mixed([.text, .file("application", "pdf", disposition: .attachment)]))]).hasAttachments)
        #expect(Message([.bodyStructure(.mixed([.text, .file("application", "pdf")]))]).hasAttachments)
    }

    @Test func hasAttachments_isFalse_whenPictureIsPartOfText() {
        let structure: BodyStructure = .mixed([.text, .file("image", "png", id: "<logo>", disposition: .inline)])
        #expect(!Message([.bodyStructure(structure)]).hasAttachments)
    }

    @Test func hasAttachments_isFalse_whenMessageIsOnlySigned() {
        let structure: BodyStructure = .mixed([.text, .file("application", "pgp-signature", disposition: .attachment)])
        #expect(!Message([.bodyStructure(structure)]).hasAttachments)
    }
}

private extension BodyStructure {
    static func fields(id: String? = nil) -> Fields {
        Fields(parameters: [:], id: id, contentDescription: nil, encoding: nil, octetCount: 1)
    }

    static let text: Self = .singlepart(Singlepart(kind: .text(Singlepart.Text(mediaSubtype: "plain", lineCount: 1)), fields: fields()))

    static func file(_ topLevel: String, _ sub: String, id: String? = nil, disposition: DispositionKind? = nil) -> Self {
        .singlepart(
            Singlepart(
                kind: .basic(Media.MediaType(topLevel: topLevel, sub: sub)),
                fields: fields(id: id),
                extension: disposition.map {
                    Singlepart.Extension(digest: nil, dispositionAndLanguage: DispositionAndLanguage(disposition: Disposition(kind: $0, parameters: [:])))
                }
            ))
    }

    static func mixed(_ parts: [Self]) -> Self {
        .multipart(Multipart(parts: parts, mediaSubtype: "mixed"))
    }
}

struct MessageSetTests {
    @Test func messages() {
        let messageSet: MessageSet = [
            4: Message([.uid(9)]),
            1: Message([.uid(1)]),
            5: Message([.uid(2)]),
            3: Message([.uid(5)]),
            2: Message([.uid(3)])
        ]
        #expect(messageSet.messages.compactMap { $0.uid } == [1, 3, 5, 9, 2])
    }
}
