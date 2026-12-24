// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation

/// One piece of a MIME message: its headers and its content, described in
/// [RFC 2045](https://www.rfc-editor.org/rfc/rfc2045#section-2.5).
///
/// `Part` can contain data for a single piece of text or binary, or they can themselves be multipart, containing one or
/// more subparts. `Part` encodes and decodes complete plain text or MIME message part using `RawRepresentable`
/// conformance.
///
/// ## Example
///
/// Read a message and walk its subparts:
///
/// ```swift
/// let message = try Part(
///     """
///     Content-Type: multipart/alternative; boundary="b1"
///
///     --b1
///     Content-Type: text/plain; charset=us-ascii
///
///     Hello
///     --b1
///     Content-Type: text/html; charset=us-ascii
///
///     <p>Hello</p>
///     --b1--
///     """
/// )
///
/// for part in try message.parts {
///     print(part.contentType)  // text/plain; charset=us-ascii, then text/html; charset=us-ascii
///     print(String(data: part.data, encoding: .ascii) ?? "")  // Hello, then <p>Hello</p>
/// }
///
/// let wire: Data = message.rawValue  // The message written back out, with CRLF line endings.
/// ```
///
/// - Important: Reading a part from text (`Part(_:)`) changes the data: CRLF line endings become `\n`, and
///   header unfolding is applied to the whole text, including the content, so a content line that starts with a space
///   and `b`, a space and `<`, or a tab is joined to the line before it (a tab is removed). A part with no Content-Type
///   header can't be read, though RFC 2045 says the type then defaults to `text/plain; charset=us-ascii`. A header
///   whose value contains `: ` is skipped. `description` and ``rawValue`` crash if the data isn't ASCII.
public struct Part: CustomStringConvertible, RawRepresentable, Sendable {

    /// Instruct mail client to display decoded body part inline, in message, or link as an attachment. Optionally include file name and other metadata for source file.
    public let contentDisposition: ContentDisposition?
    /// How the part's data is encoded, or `nil` if the header is missing (meaning 7-bit ASCII).
    public let contentTransferEncoding: ContentTransferEncoding?
    /// The part's Content-ID, used to refer to it from another part with a `cid:` URL.
    public let contentID: ContentID?
    /// The kind of content the part holds.
    public let contentType: ContentType

    /// The actual part content, encoded as an ASCII string using the transfer encoding specified in the part header; typically base64 or quoted-printable
    public let data: Data
    /// The headers that say how to leave a mailing list, by name in lowercase. They aren't written out.
    public private(set) var listHeaders: [String: String] = [:]

    /// The headers to write for this part: Content-Disposition, Content-Transfer-Encoding and Content-Type, in that
    /// order, leaving out any that are `nil`.
    ///
    /// - Important: ``contentID`` is not included, so a part that is written out loses its Content-ID.
    public var headers: [Header] {
        var headers: [Header] = []
        if let contentDisposition {
            headers.append(try! Header(.contentDisposition, "\(contentDisposition)"))
        }
        if let contentTransferEncoding {
            headers.append(try! Header(.contentTransferEncoding, "\(contentTransferEncoding)"))
        }
        headers.append(try! Header(.contentType, "\(contentType)"))
        return headers
    }

    /// Multipart data decoded into parts
    ///
    /// The data is split at every `--` followed by the boundary, whether or not it starts a line, the text before the
    /// first and after the last boundary is dropped, and each subpart is read with `Part(_:)` after its surrounding
    /// whitespace is trimmed.
    ///
    /// - Throws: `MIMEError.contentTypeNotMultipart` if the part isn't multipart, or `MIMEError.dataNotDecoded` if the
    ///   data isn't ASCII or has no subparts, plus any error reading a subpart.
    public var parts: [Self] {
        get throws {
            switch contentType {
            case .multipart(_, let boundary):
                let parts: [Self] = data.latin1.replacingOccurrences(of: crlf, with: "\n").components(boundary: boundary).compactMap { try? Self(latin1: $0) }
                guard !parts.isEmpty else {
                    throw MIMEError.dataNotDecoded(data, encoding: .ascii)
                }
                return parts
            default:
                throw MIMEError.contentTypeNotMultipart
            }
        }
    }

    /// Encode multiple data parts  into a single part.
    ///
    /// - Parameters:
    ///   - parts: The subparts, each written after a boundary line.
    ///   - contentType: A multipart type whose boundary separates the subparts. Defaults to `multipart/mixed` with a
    ///     new random boundary.
    /// - Throws: `MIMEError.contentTypeNotPossible` if the type isn't multipart, or `MIMEError.dataNotFound` if there
    ///   are no subparts.
    // TODO: Nothing outside the MIME tests builds a part from subparts yet; the app only reads messages.
    public init(parts: [Self], contentType: ContentType = .multipart(.mixed)) throws {
        switch contentType {
        case .multipart(_, let boundary):
            let data: Data = try parts.data(using: boundary)
            self.init(data: data, contentType: contentType)
        default:
            throw MIMEError.contentTypeNotPossible(contentType)
        }
    }

    /// Read headers and decode body part from raw ASCII blob.
    ///
    /// Only Content-Disposition, Content-Transfer-Encoding, Content-Type and Content-ID are kept, and header names are
    /// matched without regard to case. The content is everything after the first blank line, trimmed.
    ///
    /// - Parameter description: The part as text: header lines, a blank line, then the content.
    /// - Throws: `MIMEError.dataNotFound` if there is no blank line, or `MIMEError.dataNotDecoded` if there's no
    ///   readable Content-Type header or the content isn't ASCII.
    public init(_ description: String) throws {
        try self.init(Data(description.utf8))
    }

    /// Creates a part from its source: headers, a blank line, then the content.
    ///
    /// Only the headers are unfolded and interpreted. The content keeps its bytes, except that line endings become `\n`
    /// and the blank space around it is removed. A part that doesn't declare a usable content type is plain text, as
    /// [RFC 2045](https://www.rfc-editor.org/rfc/rfc2045#section-5.2) says.
    public init(_ description: Data) throws {
        try self.init(latin1: description.latin1)
    }

    // ISO 8859-1 maps every byte to one character and back, so the source can be handled as text without losing any
    private init(latin1 source: String) throws {
        let source: String = source.replacingOccurrences(of: crlf, with: "\n")
        let head: Substring
        let content: Substring
        if source.hasPrefix("\n") {
            head = ""
            content = source.dropFirst()
        } else if let blank: Range<String.Index> = source.range(of: "\n\n") {
            head = source[..<blank.lowerBound]
            content = source[blank.upperBound...]
        } else {
            throw MIMEError.dataNotFound
        }
        var headers: [String: String] = [:]
        for line in head.replacing(/\n[ \t]+/, with: " ").components(separatedBy: "\n") {
            guard let colon: String.Index = line.firstIndex(of: ":") else { continue }
            let name: String = line[..<colon].lowercased().trimmed()
            let value: Data = Data(latin1: "\(line[line.index(after: colon)...])".trimmed())
            headers[name] = headers[name] ?? String(data: value, encoding: .utf8) ?? value.latin1
        }
        var contentDisposition: ContentDisposition? = headers["content-disposition"].flatMap { ContentDisposition(rawValue: $0) }
        let contentID: ContentID? = headers["content-id"].map { ContentID($0) }
        if contentDisposition?.file?.filename == nil, let name: String = headers["content-type"]?.parameters["name"], !name.isEmpty {
            // Older senders name the file here only
            let file: ContentDisposition.File = ContentDisposition.File(filename: name)
            switch contentDisposition {
            case .attachment: contentDisposition = .attachment(file)
            case .inline: contentDisposition = .inline(file)
            default: contentDisposition = contentID == nil ? .attachment(file) : .inline(file)
            }
        }
        let contentTransferEncoding: ContentTransferEncoding? = headers["content-transfer-encoding"].flatMap { ContentTransferEncoding(rawValue: $0) }
        self.init(
            data: Data(latin1: contentTransferEncoding == .binary ? "\(content)" : "\(content)".trimmed()),
            contentDisposition: contentDisposition,
            contentTransferEncoding: contentTransferEncoding,
            contentID: contentID,
            contentType: headers["content-type"].flatMap { ContentType(rawValue: $0) } ?? .text(.plain, .ascii)
        )
        listHeaders = headers.filter { ["list-unsubscribe", "list-unsubscribe-post"].contains($0.key) }
    }

    /// Make a part from its content and headers.
    ///
    /// - Parameters:
    ///   - data: The content, already encoded as ASCII with `contentTransferEncoding`.
    ///   - contentDisposition: How to present the part, if it's an attachment or inline.
    ///   - contentTransferEncoding: How the content is encoded.
    ///   - contentID: The part's identifier for `cid:` references.
    ///   - contentType: The kind of content.
    public init(
        data: Data,
        contentDisposition: ContentDisposition? = nil,
        contentTransferEncoding: ContentTransferEncoding? = nil,
        contentID: ContentID? = nil,
        contentType: ContentType
    ) {
        self.contentDisposition = contentDisposition
        self.contentTransferEncoding = contentTransferEncoding
        self.contentID = contentID
        self.contentType = contentType
        self.data = data
    }

    // MARK: CustomStringConvertible
    public var description: String { String(decoding: rawValue, as: UTF8.self) }

    // MARK: RawRepresentable
    /// The part as ASCII data: each header on its own line, a blank line, then the content, with every line ending in
    /// CRLF.
    public var rawValue: Data {
        var data: Data = Data()
        for header in headers {
            data.append("\(header)".data(using: .ascii)!)
            data.append(.crlf)
        }
        data.append(.crlf)
        data.append(self.data)
        data.append(.crlf)
        return data
    }

    /// Read a part from raw data, or return `nil` if it can't be read.
    public init?(rawValue: Data) {
        try? self.init(rawValue)
    }
}

/// Extends arrays of ``Part`` with writing them as multipart content.
extension [Part] {
    /// The parts written one after another, each after a `--` boundary line, ending with the closing `--` line.
    ///
    /// - Parameter boundary: The boundary that separates the parts.
    /// - Throws: `MIMEError.dataNotFound` if the array is empty.
    func data(using boundary: Boundary) throws -> Data {
        guard !isEmpty else {
            throw MIMEError.dataNotFound
        }
        var data: Data = Data()
        data.append(.crlf)
        for part in self {
            data.append("--\(boundary)".data(using: .ascii)!)
            data.append(.crlf)
            data.append(part.rawValue)
        }
        data.append("--\(boundary)--".data(using: .ascii)!)
        data.append(.crlf)
        return data
    }
}

/// Extends `Data` with the line ending used in MIME data.
extension Data {
    /// A carriage return and line feed as bytes.
    static let crlf: Self = String.crlf.data(using: .ascii)!
}

extension Part {
    /// The content with its transfer encoding undone. Content that isn't validly encoded is returned as it is.
    public var decodedData: Data {
        switch contentTransferEncoding {
        case .base64: Data(base64Encoded: data, options: .ignoreUnknownCharacters) ?? data
        case .quotedPrintable: Data(quotedPrintable: data)
        default: data
        }
    }

    /// The content as text. Never fails: mislabeled text is read as UTF-8 or Windows-1252, whichever fits.
    public var decodedText: String {
        let data: Data = decodedData
        let declared: String.Encoding? = contentType.charset.flatMap { String.Encoding(iana: $0.rawValue) }
        // Mail labeled ISO 8859-1 or ASCII is often Windows-1252, which only adds to them: https://encoding.spec.whatwg.org/#names-and-labels
        let encodings: [String.Encoding] = declared == .isoLatin1 || declared == .ascii ? [.utf8, .windowsCP1252] : [declared, .utf8, .windowsCP1252].compactMap(\.self)
        for encoding in encodings {
            if let text: String = String(data: data, encoding: encoding) { return text }
        }
        return data.latin1
    }
}

private extension String {
    // The parts between delimiter lines. A missing closing delimiter, from a message cut short, ends the last part.
    func components(boundary: Boundary) -> [String] {
        var parts: [[Substring]] = []
        for line in split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("--\(boundary)") {
                switch line.dropFirst("--\(boundary)".count).trimmingCharacters(in: .whitespaces) {
                case "":
                    parts.append([])
                    continue
                case "--":
                    return parts.map { $0.joined(separator: "\n") }
                default:
                    break  // Another boundary that starts the same way
                }
            }
            if !parts.isEmpty {
                parts[parts.count - 1].append(line)
            }
        }
        return parts.map { $0.joined(separator: "\n") }
    }
}

extension Data {
    var latin1: String { String(data: self, encoding: .isoLatin1)! }  // Every byte is a character in ISO 8859-1

    init(latin1 string: String) {
        self = string.data(using: .isoLatin1) ?? Data(string.utf8)
    }

    /// Decodes quoted-printable content, leaving anything that isn't a valid escape as it is.
    init(quotedPrintable data: Data) {
        let bytes: [UInt8] = [UInt8](data)
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count)
        var index: Int = 0
        while index < bytes.count {
            guard bytes[index] == UInt8(ascii: "=") else {
                result.append(bytes[index])
                index += 1
                continue
            }
            if index + 2 < bytes.count, let high: Int = Character(UnicodeScalar(bytes[index + 1])).hexDigitValue, let low: Int = Character(UnicodeScalar(bytes[index + 2])).hexDigitValue {
                result.append(UInt8(high << 4 | low))
                index += 3
                continue
            }
            // A soft line break: "=", optional blank space, then the end of the line
            var end: Int = index + 1
            while end < bytes.count, [0x20, 0x09, 0x0D].contains(bytes[end]) { end += 1 }
            if end == bytes.count || bytes[end] == 0x0A {
                index = end + 1
            } else {
                result.append(bytes[index])
                index += 1
            }
        }
        self.init(result)
    }
}

extension String.Encoding {
    /// Looks up a character set by its [IANA name](https://www.iana.org/assignments/character-sets), such as "windows-1252".
    init?(iana name: String) {
        let encoding: CFStringEncoding = CFStringConvertIANACharSetNameToEncoding(name.trimmed() as CFString)
        guard encoding != kCFStringEncodingInvalidId else { return nil }
        self.init(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
    }
}

extension Part {
    /// Plain text to send. Long lines and other scripts than Latin arrive as they were typed.
    public init(text: String) {
        let text: String = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        self.init(
            data: Data(text.quotedPrintable.utf8), contentTransferEncoding: .quotedPrintable, contentType: .text(.plain, .utf8))
    }
}

extension String {
    /// The text in quoted-printable: https://www.rfc-editor.org/rfc/rfc2045#section-6.7
    var quotedPrintable: String {
        split(separator: "\n", omittingEmptySubsequences: false).map { line in
            var lines: [String] = [""]
            let bytes: [UInt8] = [UInt8](line.utf8)
            for (index, byte) in bytes.enumerated() {
                let isBlank: Bool = byte == 0x20 || byte == 0x09
                let isPlain: Bool = (0x21...0x7E).contains(byte) && byte != UInt8(ascii: "=") || isBlank && index < bytes.count - 1
                let encoded: String = isPlain ? String(UnicodeScalar(byte)) : "=" + (byte < 16 ? "0" : "") + String(byte, radix: 16, uppercase: true)
                if lines[lines.count - 1].utf8.count + encoded.utf8.count > 75 {
                    lines.append("")  // 75 and the "=" that says the line goes on
                }
                lines[lines.count - 1] += encoded
            }
            return lines.joined(separator: "=\r\n")
        }.joined(separator: "\r\n")
    }
}
