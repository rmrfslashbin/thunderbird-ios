// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation
import MIME

/// A piece of a message's text that looks the same throughout.
public struct TextRun: Codable, Equatable, Sendable {
    public struct Style: Codable, Hashable, OptionSet, Sendable {
        public static let bold: Self = Self(rawValue: 1)
        public static let italic: Self = Self(rawValue: 2)
        public static let underline: Self = Self(rawValue: 4)
        public static let strikethrough: Self = Self(rawValue: 8)

        public let rawValue: Int

        public init(rawValue: Int) {
            self.rawValue = rawValue
        }
    }

    public var text: String
    public var style: Style
    public var link: URL?

    public init(_ text: String, style: Style = [], link: URL? = nil) {
        self.text = text
        self.style = style
        self.link = link
    }

    /// Whether there is anything that plain text can't show.
    public var isFormatted: Bool { !style.isEmpty || link != nil }
}

/// The HTML version of messages written here. It uses few elements, so that it can be read back to continue a draft.
extension [TextRun] {
    private static let start: String = "<body class=\"underveil-mail\">"
    private static let elements: [(name: String, style: TextRun.Style)] = [("b", .bold), ("i", .italic), ("u", .underline), ("s", .strikethrough)]

    var html: String { "<!DOCTYPE html>\n<html><head><meta charset=\"utf-8\"></head>\(Self.start)\(Self.html(lines))</body></html>\n" }

    /// Reads HTML that was written by ``html``.
    ///
    /// - Parameters:
    ///   - html: The source.
    ///   - text: The plain version of the same message, to notice changes.
    /// - Returns: `nil` if it comes from elsewhere or was changed, so that something could be lost.
    init?(html: String, text: String) {
        guard let start: Range<String.Index> = html.range(of: Self.start), let end: Range<String.Index> = html.range(of: "</body>", options: .backwards),
            start.upperBound <= end.lowerBound
        else { return nil }
        var runs: Self = []
        var style: TextRun.Style = []
        var link: URL?
        var quotes: Int = 0
        var isLineStart: Bool = true
        func append(_ text: String) {
            if isLineStart, quotes > 0 {
                runs.append(TextRun(String(repeating: ">", count: quotes) + (text.isEmpty || text.hasPrefix(">") ? "" : " ")))
            }
            isLineStart = false
            if !text.isEmpty { runs.append(TextRun(text, style: style, link: link)) }
        }
        for match in String(html[start.upperBound..<end.lowerBound]).matches(of: /<(\/?)([a-z]+)([^>]*)>|([^<]+)/) {
            if let text: Substring = match.4 {
                let text: String = String(text).replacing("\n", with: "").replacing("&nbsp;", with: " ").htmlUnescaped
                if !text.isEmpty { append(text) }
                continue
            }
            let isEnd: Bool = match.1 == "/"
            switch match.2 ?? "" {
            case "br":
                append("")
                runs.append(TextRun("\n"))
                isLineStart = true
            case "blockquote":
                quotes += isEnd ? -1 : 1
            case "a":
                link = isEnd ? nil : (match.3 ?? "").firstMatch(of: /href="([^"]*)"/).flatMap { URL(string: String($0.1).htmlUnescaped) }
            case let name:
                guard let element: TextRun.Style = Self.elements.first(where: { $0.name == name })?.style else { return nil }
                if isEnd { style.remove(element) } else { style.insert(element) }
            }
        }
        // Reading a message drops the blank space around its text
        guard runs.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines) == text.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        self = runs.merged
    }

    /// The same text in as few pieces as possible.
    public var merged: Self {
        reduce(into: []) { runs, run in
            if let last: TextRun = runs.last, last.style == run.style, last.link == run.link {
                runs[runs.count - 1].text += run.text
            } else if !run.text.isEmpty {
                runs.append(run)
            }
        }
    }

    private var lines: [Self] {
        var lines: [Self] = [[]]
        for run in self {
            for (index, text) in run.text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                if index > 0 { lines.append([]) }
                if !text.isEmpty { lines[lines.count - 1].append(TextRun(String(text), style: run.style, link: run.link)) }
            }
        }
        return lines
    }

    private static func html(_ lines: [Self]) -> String {
        var html: String = ""
        var index: Int = 0
        while index < lines.count {
            let quoted: [Self] = lines[index...].prefix { $0.first?.text.hasPrefix(">") == true }.map(\.unquoted)
            if quoted.isEmpty {
                html += lines[index].map(\.html).joined()
                index += 1
                if index < lines.count { html += "<br>\n" }
            } else {
                index += quoted.count
                html += "<blockquote type=\"cite\">\(Self.html(quoted))\(index < lines.count ? "<br>\n" : "")</blockquote>"
            }
        }
        return html
    }

    // Without the first quotation mark
    private var unquoted: Self {
        var line: Self = self
        line[0].text.removeFirst()
        if line[0].text.isEmpty { line.removeFirst() }
        if line.first?.text.hasPrefix(" ") == true { line[0].text.removeFirst() }
        return line.filter { !$0.text.isEmpty }
    }
}

private extension TextRun {
    var html: String {
        // A browser shows several spaces, or one that starts a line, only if they are "nbsp"; a real one is written as its number
        var html: String = text.htmlEscaped.replacing("\u{A0}", with: "&#160;").replacing("\t", with: "&#9;").replacing("  ", with: "&nbsp; ")
        if html.hasPrefix(" ") { html = "&nbsp;\(html.dropFirst())" }
        for (name, element) in [("b", Style.bold), ("i", .italic), ("u", .underline), ("s", .strikethrough)] where style.contains(element) {
            html = "<\(name)>\(html)</\(name)>"
        }
        guard let link, ["http", "https", "mailto"].contains(link.scheme?.lowercased()) else { return html }
        return "<a href=\"\(link.absoluteString.htmlEscaped)\">\(html)</a>"
    }
}

private extension String {
    var htmlEscaped: Self {
        replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;").replacing("\"", with: "&quot;")
    }

    var htmlUnescaped: Self {
        replacing("&lt;", with: "<").replacing("&gt;", with: ">").replacing("&quot;", with: "\"").replacing("&#160;", with: "\u{A0}").replacing("&#9;", with: "\t").replacing("&amp;", with: "&")
    }
}

extension MIME.Part {
    /// Text with formatting, and the plain version for those who prefer it.
    init(text: String, html: String) throws {
        let html: Self = Self(
            data: Data(html.utf8).base64EncodedData(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed]),
            contentTransferEncoding: .base64, contentType: .text(.html, .utf8))
        try self.init(parts: [Self(text: text), html], contentType: .multipart(.alternative))
    }
}
