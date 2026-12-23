// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation

/// Extends `String` with the helpers MIME needs: line endings, ASCII checks, header parameters,
/// [RFC 2047](https://www.rfc-editor.org/rfc/rfc2047) encoded words, HTML entities, and base64 and quoted-printable
/// decoding.
extension String {

    /// Line is defined as a sequence of octets separated by a [CRLF](https://developer.mozilla.org/en-US/docs/Glossary/CRLF)
    /// Described in [RFC 2045](https://www.rfc-editor.org/rfc/rfc2045#section-2.10)
    public static var crlf: Self { "\r\n" }

    /// ASCII-compatible UUID string separator
    public static var separator: Self { "-" }

    /// ASCII representation, if `String` is ASCII
    ///
    /// - Returns: The same text, or `nil` if any character can't be written as ASCII.
    public var ascii: Self? {
        guard let data: Data = data(using: .ascii) else {
            return nil
        }
        return Self(data: data, encoding: .ascii)
    }

    /// Capitalization case formats
    ///
    /// `sentence` capitalizes only the first letter and leaves the rest as it is. `title` capitalizes the first letter
    /// of every word, like `capitalized`.
    public enum Case: CaseIterable {
        case sentence, title
    }

    /// Overload capitalization with alternate case options
    ///
    /// - Parameter case: The capitalization to apply.
    /// - Returns: The text capitalized in that format.
    public func capitalized(_ `case`: Case) -> Self {
        switch `case` {
        case .sentence: "\(prefix(1).capitalized)\(dropFirst())"
        case .title: capitalized
        }
    }

    /// Decode common HTML entities to `Character` equivalents.
    ///
    /// Handles decimal (`&#64;`) and hexadecimal (`&#x20ac;`) numeric entities, and the named entities that
    /// `Character.init(entity:)` knows. An entity that isn't recognized is left as it is.
    ///
    /// - Returns: The text with the entities replaced.
    /// - Important: A string with an `&` that has no `;` anywhere after it never finishes: the loop doesn't move past
    ///   that `&`. `"AT&T rocks".htmlEntitiesDecoded()` hangs, and the email preview text goes through this function.
    // TODO: Fix the infinite loop: stop (`break`) instead of `continue` when no `;` follows an `&`. This hangs the app
    // on an email whose text has an `&` after its last `;` (#625).
    public func htmlEntitiesDecoded() -> Self {

        // Source - https://stackoverflow.com/a/30141700
        // Posted by Martin R, modified by community
        // Retrieved 2026-08-11, License - CC BY-SA 4.0

        // Convert the number in the string to the corresponding Unicode character.
        // Example: decodeNumeric("64", 10)   --> "@"
        //          decodeNumeric("20ac", 16) --> "€"
        func decodeNumeric(_ substring: Substring, base: Int) -> Character? {
            guard let value: UInt32 = UInt32(substring, radix: base),
                let scalar: UnicodeScalar = UnicodeScalar(value)
            else {
                return nil
            }
            return Character(scalar)
        }

        // Decode the HTML character entity to the corresponding Unicode character.
        // Example: decode("&#64;")    --> "@"
        //          decode("&#x20ac;") --> "€"
        //          decode("&lt;")     --> "<"
        //          decode("&foo;")    --> nil
        func decode(_ substring: Substring) -> Character? {
            if substring.lowercased().hasPrefix("&#x") {
                return decodeNumeric(substring.dropFirst(3).dropLast(), base: 16)
            } else if substring.hasPrefix("&#") {
                return decodeNumeric(substring.dropFirst(2).dropLast(), base: 10)
            } else {
                return Character(entity: "\(substring)")
            }
        }

        var result: Self = ""
        var position: Index = startIndex

        // Find next ampersand; copy characters preceding it to result
        while let ampRange: Range<Index> = self[position...].range(of: "&") {
            result.append(contentsOf: self[position..<ampRange.lowerBound])
            position = ampRange.lowerBound

            // Find next semicolon; copy characters between "&" and ";"
            guard let semiRange: Range<Index> = self[position...].range(of: ";") else {
                break  // No entity can follow; the rest of the string is copied below
            }
            let entity: Substring = self[position..<semiRange.upperBound]
            if let character: Character = decode(entity) {
                result.append(character)
                position = semiRange.upperBound
            } else {
                result.append(contentsOf: self[ampRange])
                position = ampRange.upperBound
            }
        }
        result.append(contentsOf: self[position...])  // Copy remaining characters to result:
        return result
    }

    /// Break email header value string into parameter keys and values.
    ///
    /// Keys are lowercased and trimmed; values keep their case. Quoted values may contain `;` and escaped characters, and
    /// long or non-ASCII values are put together as [RFC 2231](https://www.rfc-editor.org/rfc/rfc2231) describes.
    ///
    /// - Returns: The parameters by name. Pieces with no `=`, such as the leading `text/plain`, are skipped.
    public var parameters: [Self: Self] {
        var values: [Self: [(index: Int, value: Self, isEncoded: Bool)]] = [:]
        for parameter in quotedComponents(separatedBy: ";") {
            guard let equals: Index = parameter.firstIndex(of: "=") else { continue }
            var name: Self = parameter[..<equals].lowercased().trimmed()
            let value: Self = "\(parameter[parameter.index(after: equals)...])".trimmed().unquoted
            let isEncoded: Bool = name.hasSuffix("*")
            if isEncoded { name.removeLast() }
            var index: Int = -1  // A plain parameter; numbered ones are pieces of a long value
            if let star: Index = name.lastIndex(of: "*"), let number: Int = Int(name[name.index(after: star)...]) {
                index = number
                name = "\(name[..<star])"
            }
            values[name, default: []].append((index, value, isEncoded))
        }
        return values.mapValues { pieces in
            if let encoded: Self = pieces.last(where: { $0.index < 0 && $0.isEncoded })?.value {
                return Self(extendedValue: [(encoded, true)])
            }
            let numbered: [(Self, Bool)] = pieces.filter { $0.index >= 0 }.sorted { $0.index < $1.index }.map { ($0.value, $0.isEncoded) }
            guard numbered.isEmpty else { return Self(extendedValue: numbered) }
            let plain: Self = pieces.last?.value ?? ""
            return (try? plain.headerDecoded()) ?? plain  // Not allowed in parameters, but common
        }
    }

    /// Decode any [RFC 2047](https://www.rfc-editor.org/rfc/rfc2047)-encoded email header string
    ///
    /// Reads a value that is one encoded word, such as `=?UTF-8?B?w6l0w6k=?=`, or several of them separated by spaces.
    ///
    /// - Returns: The decoded text, or the original text if it isn't made entirely of encoded words.
    /// - Throws: `MIMEError.headerNotDecoded` if the word is malformed, uses an encoding other than `B` or `Q`, or uses
    ///   a charset other than US-ASCII, ISO-8859-1, ISO-8859-2 or UTF-8, plus the errors from decoding the content.
    /// - Important: Encoded words mixed with other text aren't decoded: `=?UTF-8?Q?Jos=C3=A9?= <jose@example.com>` and
    ///   `Re: =?UTF-8?B?w6l0w6k=?=` come back unchanged. In `Q` words, `_` should mean a space but stays an underscore
    ///   (`Hello_World`). Common charsets such as `windows-1252` throw.
    public func headerDecoded() throws -> Self {
        let word: Regex<(Substring, Substring, Substring, Substring)> = /=\?([^?\s]+)\?([^?\s]*)\?([^?]*)\?=/
        var result: Self = ""
        var position: Index = startIndex
        var pending: (charset: Self, data: Data)?  // A character may be split between words, so join their bytes first
        func flush() throws {
            guard let (charset, data): (Self, Data) = pending else { return }
            guard let string: Self = Self(data: data, encoding: try Encoding(charset)) else {
                throw MIMEError.headerNotDecoded(self)
            }
            result.append(string)
            pending = nil
        }
        for match in matches(of: word) {
            let gap: Substring = self[position..<match.range.lowerBound]
            if pending == nil || !gap.allSatisfy(\.isWhitespace) {  // Space between two encoded words isn't part of the text
                try flush()
                result.append(contentsOf: gap)
            }
            let charset: Self = "\(match.1.prefix { $0 != "*" })".uppercased()  // A language may follow the "*"
            let data: Data
            switch try ContentTransferEncoding("\(match.2)") {
            case .base64:
                guard let decoded: Data = Data(base64Encoded: "\(match.3)", options: .ignoreUnknownCharacters) else {
                    throw MIMEError.headerNotDecoded(self)
                }
                data = decoded
            default:
                data = Data(quotedPrintable: Data(match.3.replacing("_", with: "=20").utf8))
            }
            if pending?.charset == charset {
                pending?.data.append(data)
            } else {
                try flush()
                pending = (charset, data)
            }
            position = match.range.upperBound
        }
        try flush()
        result.append(contentsOf: self[position...])
        return result
    }

    /// Encode any string as a UTF-8, base64 email header.
    /// Described in [RFC 2047](https://www.rfc-editor.org/rfc/rfc2047)
    ///
    /// - Returns: The text unchanged if it is already ASCII, otherwise one `=?UTF-8?B?...?=` encoded word.
    /// - Throws: `MIMEError.dataNotFound` if the text can't be written as UTF-8.
    /// - Important: The whole string becomes one encoded word, so apply it to a display name and not to a complete
    ///   address like `José <jose@example.com>`, and a long string makes a word longer than the 75 characters RFC 2047
    ///   allows.
    // TODO: Split long text into several encoded words of at most 75 characters. Nothing in the app calls this yet.
    public func headerEncoded() throws -> Self {
        if let data: Data = data(using: .ascii),
            let string: Self = Self(data: data, encoding: .ascii)
        {
            return string  // Already plain ASCII
        }
        guard let data: Data = data(using: .utf8) else {
            throw MIMEError.dataNotFound
        }
        return [
            "=",
            "UTF-8",
            "B",
            data.base64EncodedString(),
            "="
        ].joined(separator: "?")
    }

    /// Decode quoted-printable data to given `String.Encoding`.
    ///
    /// - Parameters:
    ///   - data: The quoted-printable content as ASCII bytes.
    ///   - encoding: The character encoding of the decoded bytes. Defaults to UTF-8.
    /// - Throws: `MIMEError.dataNotDecoded` if the bytes aren't ASCII, and the errors from
    ///   `init(quotedPrintable:encoding:)` with text.
    public init(quotedPrintable data: Data, encoding: Encoding = .utf8) throws {
        guard let string: String = String(data: data, encoding: .ascii) else {
            throw MIMEError.dataNotDecoded(data, encoding: encoding)
        }
        self = try Self(quotedPrintable: string, encoding: encoding)
    }

    /// Decode quoted-printable string to given `String.Encoding`.
    ///
    /// Soft line breaks (`=` at the end of a line) are removed first, and so is a `=` followed by a space, which
    /// repairs lines that were wrapped badly. Then each run of `=HH` hex escapes is turned into bytes and read with
    /// `encoding`.
    ///
    /// - Parameters:
    ///   - string: The quoted-printable content.
    ///   - encoding: The character encoding of the decoded bytes. Defaults to UTF-8.
    /// - Throws: `MIMEError.dataNotQuotedPrintable` if any `=` isn't followed by two hex digits, or the bytes aren't
    ///   valid in `encoding`. One stray `=` makes the whole decode fail.
    public init(quotedPrintable string: Self, encoding: Encoding = .utf8) throws {
        self = try string.decodingQuotedPrintable(to: encoding)
    }

    /// Decode base64 data to given `String.Encoding`.
    ///
    /// - Parameters:
    ///   - data: The base64 content as ASCII bytes.
    ///   - encoding: The character encoding of the decoded bytes. Defaults to UTF-8.
    /// - Throws: `MIMEError.dataNotDecoded` if the bytes aren't ASCII, and the errors from `init(base64:encoding:)`
    ///   with text.
    public init(base64 data: Data, encoding: Encoding = .utf8) throws {
        guard let string: String = String(data: data, encoding: .ascii) else {
            throw MIMEError.dataNotDecoded(data, encoding: encoding)
        }
        self = try string.decodingBase64(to: encoding)
    }

    /// Decode base64 string to given `String.Encoding`.
    ///
    /// Characters that aren't part of base64, such as line breaks, are ignored.
    ///
    /// - Parameters:
    ///   - string: The base64 content.
    ///   - encoding: The character encoding of the decoded bytes. Defaults to UTF-8.
    /// - Throws: `MIMEError.dataNotDecoded` if the text isn't base64 or the bytes aren't valid in `encoding`, or
    ///   `MIMEError.dataNotFound` if the text isn't base64 and also isn't ASCII.
    public init(base64 string: Self, encoding: Encoding = .utf8) throws {
        self = try string.decodingBase64(to: encoding)
    }

    /// Decode base64 text to a string; see `init(base64:encoding:)`.
    func decodingBase64(to encoding: Encoding = .utf8) throws -> Self {
        guard let data: Data = Data(base64Encoded: self, options: .ignoreUnknownCharacters) else {
            if let data: Data = self.data(using: .ascii) {
                throw MIMEError.dataNotDecoded(data, encoding: encoding)
            } else {
                throw MIMEError.dataNotFound
            }
        }
        guard let string: Self = Self(data: data, encoding: encoding) else {
            throw MIMEError.dataNotDecoded(data, encoding: encoding)
        }
        return string
    }

    /// Remove soft line breaks, then decode the `=HH` escapes; see `init(quotedPrintable:encoding:)`.
    func decodingQuotedPrintable(to encoding: Encoding = .utf8) throws -> Self {
        try replacingOccurrences(of: "= ", with: "=\n")  // Fix failed line-limit wrapping
            .replacingOccurrences(of: "=\r\n", with: "")  // Remove quoted-printable line-limit wrapping
            .replacingOccurrences(of: "=\n", with: "")  // Remove quoted-printable line-limit wrapping
            .decodingQuotedPrintableEncoding(to: encoding)
    }

    /// Replace each run of `=HH` escapes with the characters the bytes spell in `encoding`.
    func decodingQuotedPrintableEncoding(to encoding: Encoding = .utf8) throws -> Self {

        // Source - https://stackoverflow.com/a/32827598
        // Posted by Martin R, modified by community
        // Retrieved 2026-07-28, License - CC BY-SA 4.0
        var result: Self = ""
        var position: Index = startIndex

        // Find next "=" control character; copy characters preceding it to the result
        while let range: Range<Index> = range(of: "=", range: position..<endIndex) {
            result.append(contentsOf: self[position..<range.lowerBound])
            position = range.lowerBound

            // Decode one or more successive "=HH" sequences to a byte array
            var data: Data = Data()
            repeat {
                let hexCode: Substring = self[position...].dropFirst().prefix(2)
                guard hexCode.count == 2, let byte: UInt8 = UInt8(hexCode, radix: 16) else {
                    throw MIMEError.dataNotQuotedPrintable
                }
                data.append(byte)
                position = index(position, offsetBy: 3)
            } while position != endIndex && self[position] == "="

            // Convert the byte array to a string; append it to the result
            guard let string: Self = Self(data: data, encoding: encoding) else {
                throw MIMEError.dataNotQuotedPrintable
            }
            result.append(contentsOf: string)
        }
        result.append(contentsOf: self[position..<endIndex])
        return result
    }

    /// The text with every occurrence of the given characters removed.
    func removing(_ characters: [Character]) -> Self {
        var string: Self = "\(self)"
        for character in characters {
            string = string.replacingOccurrences(of: "\(character)", with: "")
        }
        return string
    }

    /// The text without the given prefix and suffix, each removed only if present.
    func unwrapping(_ prefix: String, _ suffix: String) -> Self {
        var string: Self = "\(self)"
        if hasPrefix(prefix) {
            string = "\(string.dropFirst(prefix.count))"
        }
        if hasSuffix(suffix) {
            string = "\(string.dropLast(suffix.count))"
        }
        return string
    }

    /// The text without leading and trailing whitespace and line breaks.
    func trimmed() -> Self {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Shorthand for `String.crlf`, a carriage return and line feed.
public var crlf: String { .crlf }

extension [Character] {
    static var quotes: Self { ["\"", "'"] }
}

/// Extends `ContentTransferEncoding` with the one-letter names [RFC 2047](https://www.rfc-editor.org/rfc/rfc2047) uses
/// in encoded words.
extension ContentTransferEncoding {
    /// Read the `B` or `Q` of an encoded word.
    ///
    /// - Parameter string: `B` for base64 or `Q` for quoted-printable, without regard to case.
    /// - Throws: `MIMEError.headerNotDecoded` for any other letter.
    init(_ string: String) throws {
        switch string.trimmed().uppercased() {
        case "B":
            self = .base64
        case "Q":
            self = .quotedPrintable
        default:
            throw MIMEError.headerNotDecoded(string)
        }
    }
}

/// Extends `String.Encoding` with reading the charset name of an encoded word.
extension String.Encoding {

    /// Read a charset name.
    ///
    /// - Parameter string: `US-ASCII`, `ISO-8859-1`, `ISO-8859-2` or `UTF-8`, without regard to case.
    /// - Throws: `MIMEError.headerNotDecoded` for any other charset.
    init(_ string: String) throws {
        guard let encoding: Self = Self(iana: string) else {
            throw MIMEError.headerNotDecoded(string)
        }
        self = encoding
    }
}

private extension String {
    // Splits on a separator, except inside quotation marks
    func quotedComponents(separatedBy separator: Character) -> [String] {
        var components: [String] = [""]
        var isQuoted: Bool = false
        var isEscaped: Bool = false
        for character in self {
            if character == separator, !isQuoted {
                components.append("")
                continue
            }
            if character == "\"", !isEscaped { isQuoted.toggle() }
            isEscaped = character == "\\" && isQuoted && !isEscaped
            components[components.count - 1].append(character)
        }
        return components
    }

    // The value without its quotation marks and the backslashes that protect characters inside them
    var unquoted: String {
        guard count > 1, hasPrefix("\""), hasSuffix("\"") else {
            return count > 1 && hasPrefix("'") && hasSuffix("'") ? "\(dropFirst().dropLast())" : self
        }
        return "\(dropFirst().dropLast())".replacing(/\\(.)/) { "\($0.1)" }
    }

    // Joins and decodes an extended value, such as `UTF-8''na%C3%AFve.txt`: https://www.rfc-editor.org/rfc/rfc2231
    init(extendedValue pieces: [(value: String, isEncoded: Bool)]) {
        var charset: String = "UTF-8"
        var data: Data = Data()
        for (index, piece) in pieces.enumerated() {
            var value: Substring = piece.value[...]
            guard piece.isEncoded else {
                data.append(Data(value.utf8))
                continue
            }
            let fields: [Substring] = value.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
            if index == 0, fields.count == 3 {
                charset = "\(fields[0])"
                value = fields[2]
            }
            data.append(Data(quotedPrintable: Data(value.replacing("=", with: "=3D").replacing("%", with: "=").utf8)))
        }
        self = String.Encoding(iana: charset).flatMap { String(data: data, encoding: $0) } ?? String(decoding: data, as: UTF8.self)
    }
}
