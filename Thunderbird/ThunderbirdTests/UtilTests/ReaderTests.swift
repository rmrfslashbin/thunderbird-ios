// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import Foundation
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
}
