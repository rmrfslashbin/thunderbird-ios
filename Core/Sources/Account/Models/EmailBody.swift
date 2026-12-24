// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation
import MIME

/// Format HTML body value with media attachments inlined as base64 data.
public enum HTMLFormat: String, CustomStringConvertible {
    case inlineAttachments = "base64-encoded inline media attachments"
    case stripped = "HTML tags stripped"
    case none = "unmodified source"

    /// Required for `CustomStringConvertible` conformance.
    public var description: String { rawValue }
}

/// The `EmailBody` struct represents the body of an email message.
/// It supports plain text and HTML formatted content, along with file attachments.
/// This type provides multiple formats to represent the email body content, including plain text, HTML, and multipart structures.
public struct EmailBody: CustomStringConvertible, Sendable {
    /// Every ``EmailAttachment`` decoded from `MIME.Body`, including both `ContentDisposition.attached` and `.inline`
    public let attachments: [EmailAttachment]

    /// The attachments to list as files: all of them except the pictures that the HTML shows in place, and the
    /// nameless copy of an event.
    public var files: [EmailAttachment] {
        attachments.filter { attachment in
            // Invitations have the same event twice, once as a file
            if attachment.isCalendar, attachment.filename?.isEmpty != false,
                attachments.contains(where: { $0.isCalendar && $0.filename?.isEmpty == false && $0.data == attachment.data })
            {
                return false
            }
            guard let _html else { return true }
            return !attachment.links.contains { _html.contains($0) }
        }
    }

    /// Plain-text only or alternative message body
    public let text: String?

    /// How to leave the mailing list that the email came from, if it says so.
    public let unsubscribe: Unsubscribe?
    /// Whether it was kept on the device by an older version of the app, which didn't read everything.
    var isIncomplete: Bool = false

    /// HTML source decoded from message body with formatting options
    ///
    /// By default, related media attachments are inlined as base64-encoded data attributes`.
    public func html(_ format: HTMLFormat = .inlineAttachments) -> String? {
        switch format {
        case .inlineAttachments: _html?.inlining(attachments: attachments)
        case .stripped: _html?.htmlTagsStripped().htmlEntitiesDecoded()
        case .none: _html
        }
    }

    /// Plain text excerpt or summary of body contents, currently limited to server-provided values, described in [RFC 8970](https://www.rfc-editor.org/info/rfc8970)
    public var preview: String? {
        // TODO: For messages without a server-provided preview, derive excerpt locally
        _preview
    }

    /// Initializes a new `EmailBody`.
    /// - Parameters:
    ///   - html: An optional HTML formatted content.
    ///   - text: The plain text content of the email.
    ///   - attachments: The list of file attachments.
    ///   - preview: The plain textsummary of the email body.
    ///   - unsubscribe: How to leave the mailing list that the email came from.
    public init(
        html: String? = nil,
        text: String? = nil,
        attachments: [EmailAttachment] = [],
        preview: String? = nil,
        unsubscribe: Unsubscribe? = nil
    ) {
        self.unsubscribe = unsubscribe
        self.attachments = attachments
        self.text = text
        _preview = preview
        _html = html
    }

    private let _preview: String?
    private let _html: String?

    /// Required for `CustomStringConvertible` conformance.
    public var description: String {
        text ?? preview ?? ""
    }
}

/// Extends `EmailBody` with custom initializers from different Email types.
extension EmailBody {
    /// Initializes a new `EmailBody` from a `MIME.Body` instance.
    /// - Parameter body: The `MIME.Body` instance to convert.
    /// - Throws: If the conversion fails due to the body being nil or empty.
    init(body: MIME.Body?) throws {
        guard let body, !body.isEmpty else {
            throw AccountError.mime(.dataNotFound)
        }
        let components: MIME.Part.Components = try body.part.components()
        let html: String? = !components.html.isEmpty ? components.html.joined() : nil
        let text: String? = !components.text.isEmpty ? components.text.joined() : nil
        let preview: String? = nil  // TODO: Generate preview text
        let headers: [String: String] = body.part.listHeaders
        let unsubscribe: Unsubscribe? = Unsubscribe(headers["list-unsubscribe"], post: headers["list-unsubscribe-post"])
        self.init(html: html, text: text, attachments: components.0, preview: preview, unsubscribe: unsubscribe)
    }
}

/// Extends `MIME.Body` with a computed property to determine if it is empty.
extension MIME.Body {
    var isEmpty: Bool { part.data.count < 1 }
}

/// Extends `MIME.Part` to support additional decoding options.
extension MIME.Part {
    /// A typealias for the components that form a multipart MIME message.
    typealias Components = ([EmailAttachment], html: [String], text: [String])

    /// Recursively decodes and collect all subparts into flattened component arrays
    ///
    /// - Parameter appendedTo: An optional array to append the components to.
    /// - Throws: An error if any part cannot be traversed.
    /// - Returns: An array of components representing the MIME part and its nested parts.
    func components(appendedTo components: Components? = nil) throws -> Components {
        var components: Components = components ?? ([], [], [])
        switch contentType {
        case .multipart:
            for part in try parts {
                components = (try? part.components(appendedTo: components)) ?? components  // Show the parts that can be read
            }
        case .text(.html, _) where !isAttached:
            components.html.append(decodedText)
        case .text(.plain, _) where !isAttached:
            components.text.append(decodedText)
        default:
            components.0.append(
                EmailAttachment(
                    data: decodedData,
                    contentType: contentType,
                    contentDisposition: contentDisposition,
                    contentID: contentID
                ))
        }
        return components
    }

    private var isAttached: Bool {
        guard case .attachment = contentDisposition else { return false }
        return true
    }
}
