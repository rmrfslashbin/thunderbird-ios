// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import Foundation

/// An email's text as a web page that is safe to show.
///
/// The page's content security policy forbids scripts, forms, frames and, unless ``allowsRemoteContent``, anything from
/// the network. ``MessageWebView`` enforces the same limits itself, so neither has to be right for the other to hold.
struct MessageDocument: Equatable {
    let html: String
    let allowsRemoteContent: Bool

    /// - Parameters:
    ///   - body: The email's body. Its HTML is used if it has any, otherwise its plain text.
    ///   - allowsRemoteContent: Whether pictures and styles may load from the internet, which tells the sender that the
    ///     email was opened.
    /// - Returns: `nil` if the body has no text.
    init?(_ body: EmailBody, allowsRemoteContent: Bool = false) {
        self.allowsRemoteContent = allowsRemoteContent
        if let source: String = body.html(), !source.isBlank {
            html = source.insertingAfterDoctype(Self.head(allowsRemoteContent, style: source.setsColors ? Self.lightStyle : Self.style))
        } else if let text: String = body.text, !text.isBlank {
            html = "<!DOCTYPE html>\(Self.head(allowsRemoteContent, style: Self.style))<div class=\"plain-text\" dir=\"auto\">\(text.linkedHTML)</div>"
        } else {
            return nil
        }
    }

    /// An email for paper: with its subject, sender, recipients, date and files above the text, and always on white.
    init(printing email: Email, title: String, allowsRemoteContent: Bool) {
        self.allowsRemoteContent = allowsRemoteContent
        func names(_ addresses: [EmailAddressProtocol]) -> String { addresses.flatMap(\.addresses).map(\.description).joined(separator: ", ") }
        let rows: [(title: String, value: String)] = [
            (String(localized: "from_header"), names(email.from.isEmpty ? email.sender : email.from)), (String(localized: "to_header"), names(email.to)),
            (String(localized: "cc_header"), names(email.cc)), (String(localized: "date_header"), (email.sent ?? email.received)?.timestamp ?? ""),
            (String(localized: "files_header"), email.body?.files.map(\.displayName).joined(separator: ", ") ?? "")
        ]
        let lines: String = rows.filter { !$0.value.isEmpty }.map { "<div style=\"display: block\"><b>\($0.title.htmlEscaped)</b> \($0.value.htmlEscaped)</div>" }.joined()
        let header: String = """
            <div style="all: initial; display: block; color: black; font: 11pt -apple-system; border-bottom: 1px solid gray; padding-bottom: 8pt; margin-bottom: 12pt">\
            <div style="display: block; font-size: 16pt; font-weight: bold; margin-bottom: 6pt" dir="auto">\(title.htmlEscaped)</div>\(lines)</div>
            """
        let head: String = Self.head(allowsRemoteContent, style: Self.lightStyle)
        if let source: String = email.body?.html(), !source.isBlank {
            html = source.insertingAfterDoctype(head + header)
        } else {
            html = "<!DOCTYPE html>\(head)\(header)<div class=\"plain-text\" dir=\"auto\">\((email.body?.text ?? "").linkedHTML)</div>"
        }
    }

    /// Whether the body refers to pictures or styles on the internet.
    static func hasRemoteContent(_ body: EmailBody) -> Bool {
        guard let html: String = body.html(.none) else { return false }
        return html.contains(/(?i)<[^>]+\s(src|srcset|background|poster)\s*=\s*["']?\s*(https?:)?\/\//)
            || html.contains(/(?i)url\(\s*["']?\s*(https?:)?\/\//)
            || html.contains(/(?i)<link[^>]+href\s*=\s*["']?\s*(https?:)?\/\//)
    }

    private static func head(_ allowsRemoteContent: Bool, style: String) -> String {
        let remote: String = allowsRemoteContent ? " https: http:" : ""
        return """
            <meta charset="utf-8">\
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:\(remote); media-src data:\(remote); font-src data:\(remote); style-src 'unsafe-inline'\(remote); form-action 'none'; base-uri 'none'">\
            <meta http-equiv="x-dns-prefetch-control" content="off">\
            <meta name="viewport" content="width=device-width, initial-scale=1">\
            <style>\(style)</style>
            """
    }

    private static let style: String = """
        :root { color-scheme: light dark; }
        body { font: -apple-system-body; margin: 16px; overflow-wrap: break-word; }
        img { max-width: 100%; }
        .plain-text { white-space: pre-wrap; }
        """

    // An email that picks its own colors assumes a white page, so it gets one in dark mode too
    private static let lightStyle: String = style.replacing("light dark", with: "light").replacing("body {", with: "body { background: white;")
}

private extension String {
    var isBlank: Bool { allSatisfy(\.isWhitespace) }

    var setsColors: Bool { contains(/(?i)(color|background)\s*[:=]/) }

    // Before the doctype, the head would switch the page to quirks mode
    func insertingAfterDoctype(_ head: String) -> String {
        guard let doctype: Range<Index> = firstRange(of: /(?i)^\s*<!doctype[^>]*>/) else { return head + self }
        return replacingCharacters(in: doctype, with: self[doctype] + head)
    }

    var htmlEscaped: String {
        replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;").replacing("\"", with: "&quot;")
    }

    // Plain text as HTML, with web and email addresses as links
    var linkedHTML: String {
        guard let detector: NSDataDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return htmlEscaped }
        var html: String = ""
        var position: Index = startIndex
        for match in detector.matches(in: self, range: NSRange(startIndex..., in: self)) {
            guard let url: URL = match.url, let range: Range<Index> = Range(match.range, in: self) else { continue }
            html += "\(self[position..<range.lowerBound])".htmlEscaped
            html += "<a href=\"\(url.absoluteString.htmlEscaped)\">\("\(self[range])".htmlEscaped)</a>"
            position = range.upperBound
        }
        return html + "\(self[position...])".htmlEscaped
    }
}
