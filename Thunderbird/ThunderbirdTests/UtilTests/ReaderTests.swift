// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import Foundation
import PDFKit
import SwiftUI
import Testing
@testable import Thunderbird
import WebKit

@MainActor @Suite("Reader tests") struct ReaderTests {
    @Test func document_escapesAndLinksPlainText() throws {
        let document: MessageDocument = try #require(MessageDocument(EmailBody(text: "1 < 2 & <b>\nhttps://example.com/?a=1&b=2")))
        #expect(document.html.contains("1 &lt; 2 &amp; &lt;b&gt;\n"))
        #expect(document.html.contains(#"<a href="https://example.com/?a=1&amp;b=2">https://example.com/?a=1&amp;b=2</a>"#))
    }

    #if os(iOS)
    //Expect: A PDF named after the subject, with who wrote it above the text, on as many pages as it takes.
    @Test(arguments: [false, true]) func pdf(_ isHTML: Bool) async throws {
        let lines: [String] = (1...120).map { "Line \($0) <end>" }
        let body: EmailBody =
            isHTML
            ? EmailBody(html: "<!DOCTYPE html><html><head><style>div { display: none }</style></head><body style='background: black; color: white'>\((1...120).map { "<p>Line \($0) &lt;end&gt;</p>" }.joined())</body></html>")
            : EmailBody(text: lines.joined(separator: "\n"))
        let email: Email = Email(
            from: [EmailAddress("ann@example.com", label: "Ann <b>Example")], to: [EmailAddress("bob@example.com")], sent: Date(timeIntervalSince1970: 0.0), subject: "Plan: 1/2",
            body: body)
        let url: URL = try await PrintedEmail(email, allowsRemoteContent: false).pdf()
        #expect(url.lastPathComponent == "Plan- 1-2.pdf")
        let document: PDFDocument = try #require(PDFDocument(url: url))
        let text: String = document.string ?? ""
        #expect(document.pageCount > 1)
        for expected in ["Plan: 1/2", "Ann <b>Example", "bob@example.com", "19", "Line 1 <end>", "Line 120 <end>"] {
            #expect(text.contains(expected), "\(expected)")
        }
    }
    #endif

    @Test func document_isNil_whenThereIsNoText() {
        #expect(MessageDocument(EmailBody(text: " \n ")) == nil)
        #expect(MessageDocument(EmailBody()) == nil)
        #expect(MessageDocument(EmailBody(html: " ", text: "Text"))?.html.contains("Text") == true)
    }

    @Test func document_keepsDoctypeFirst() throws {
        let document: MessageDocument = try #require(MessageDocument(EmailBody(html: "<!DOCTYPE html PUBLIC \"x\"><html><body>Hi</body></html>")))
        #expect(document.html.hasPrefix("<!DOCTYPE html PUBLIC \"x\"><meta"))
    }

    @Test func document_isLight_onlyWhenEmailSetsColors() throws {
        #expect(try #require(MessageDocument(EmailBody(html: "<p>Hi"))).html.contains("color-scheme: light dark"))
        #expect(try #require(MessageDocument(EmailBody(html: "<p style='color:#000'>Hi"))).html.contains("color-scheme: light;"))
    }

    @Test(arguments: [
        ("<img src=\"https://x.test/a.png\">", true), ("<IMG width=1 SRC='//x.test/a.png'>", true), ("<td background=http://x.test/a>", true),
        ("<style>a{background:url(\"http://x.test\")}</style>", true), ("<link rel=stylesheet href=\"https://x.test/a.css\">", true),
        ("<a href=\"https://x.test\">Link</a>", false), ("<img src=\"data:image/png;base64,AA\">", false), ("<img src=\"cid:a\">", false)
    ]) func hasRemoteContent(_ html: String, _ expected: Bool) {
        #expect(MessageDocument.hasRemoteContent(EmailBody(html: html)) == expected)
    }

    @Test(
        arguments: [
            ("report.pdf", "report.pdf"), ("../../etc/passwd", "-..-etc-passwd"), (".hidden", "hidden.pdf"), ("a/b:c.txt", "a-b-c.txt"), (nil, "Attachment.pdf")
        ] as [(String?, String)]) func safeFilename(_ filename: String?, _ expected: String)
    {
        let attachment = EmailAttachment(data: Data(), contentType: .application("pdf"), contentDisposition: .attachment(.init(filename: filename)))
        #expect(attachment.safeFilename == expected)
    }

    // Loads a hostile email in the reader's own web view and asks the page what happened
    @Test func webView_runsNoScriptsAndLoadsNothing() async throws {
        let html: String = """
            <p id="x">safe</p><script>document.getElementById("x").textContent = "script"</script>
            <img src="x" onerror="document.getElementById('x').textContent = 'handler'">
            <img id="remote" src="https://127.0.0.1:9/a.png"><meta http-equiv="refresh" content="0;url=https://127.0.0.1:9/">
            <img id="inline" src="data:image/gif;base64,R0lGODlhAQABAAAAACH5BAEKAAEALAAAAAABAAEAAAICTAEAOw==">
            """
        let coordinator = MessageWebView<EmptyView>.Coordinator()
        let view: WKWebView = MessageWebView<EmptyView>.Coordinator.webView()
        view.navigationDelegate = coordinator
        coordinator.load(try #require(MessageDocument(EmailBody(html: html))), in: view)
        var text: String?
        for _ in 0..<100 where text == nil {
            try await Task.sleep(for: .milliseconds(50))
            text = try? await view.evaluateJavaScript("document.readyState == 'complete' ? document.getElementById('x').textContent : null") as? String
        }
        try await Task.sleep(for: .milliseconds(300))  // Time for the redirect to happen, if it were going to
        #expect(text == "safe")
        #expect(try await view.evaluateJavaScript("document.getElementById('x').textContent") as? String == "safe")
        #expect(try await view.evaluateJavaScript("document.getElementById('inline').naturalWidth") as? Int == 1)
        #expect(try await view.evaluateJavaScript("performance.getEntriesByType('resource').filter(e => e.transferSize > 0).length") as? Int == 0)
        #expect(view.url?.absoluteString == "about:blank")
    }

    //Expect: Shrink an email that is too wide until it fits, and leave others at their normal size.
    @Test(
        arguments: [
            ("<table width=800><tr><td>Wide</td></tr></table>", 400.0, 832.0),
            ("<!DOCTYPE html><meta name=viewport content='width=device-width, initial-scale=1'><div style='width:800px'>Wide</div>", 400.0, 832.0),
            ("<meta name=viewport content='width=900'><p>Narrow</p>", 400.0, 400.0),
            ("<style>div{width:800px} @media (max-width:600px){div{width:100%}}</style><div>Adapts</div>", 400.0, 400.0),
            ("<table width=800><tr><td>Fits</td></tr></table>", 1000.0, 1000.0)
        ]) func webView_fitsWidth(_ html: String, _ screen: Double, _ expected: Double) async throws
    {
        let coordinator = MessageWebView<EmptyView>.Coordinator()
        let view: WKWebView = MessageWebView<EmptyView>.Coordinator.webView()
        view.frame = CGRect(x: 0.0, y: 0.0, width: screen, height: 800.0)
        coordinator.load(try #require(MessageDocument(EmailBody(html: html))), in: view)
        func width(_ expected: Double) async throws -> Double? {
            var width: Double?
            for _ in 0..<60 where width != expected {
                try await Task.sleep(for: .milliseconds(50))
                width = try? await view.evaluateJavaScript("document.readyState == 'complete' ? document.documentElement.clientWidth : null") as? Double
            }
            return width
        }
        #expect(try await width(expected) == expected)
        // Turned sideways, there's room for all of them
        view.frame.size.width = 1000.0
        #expect(try await width(1000.0) == 1000.0)
    }
}
