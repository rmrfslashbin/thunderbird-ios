// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

#if os(iOS)
import Core
import SwiftUI
import WebKit

/// An email on paper, or as a PDF: its subject, who wrote it and when, the names of its files, and its text.
struct PrintedEmail: Sendable {
    /// - Parameters:
    ///   - email: The email, with its body.
    ///   - allowsRemoteContent: Whether to include pictures from the internet. See ``MessageDocument``.
    init(_ email: Email, allowsRemoteContent: Bool) {
        self.email = email
        self.allowsRemoteContent = allowsRemoteContent
        title = email.subject.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "no_subject")
    }

    let title: String
    private let email: Email
    private let allowsRemoteContent: Bool

    var document: MessageDocument { MessageDocument(printing: email, title: title, allowsRemoteContent: allowsRemoteContent) }

    /// Opens the system's print screen.
    @MainActor func print() async throws {
        let page: PrintedPage = PrintedPage()
        try await page.load(document)
        let controller: UIPrintInteractionController = .shared
        let info: UIPrintInfo = .printInfo()
        info.jobName = title
        controller.printInfo = info
        controller.printFormatter = page.webView.viewPrintFormatter()
        controller.present(animated: true) { controller, _, _ in
            controller.printFormatter = nil
            page.webView.stopLoading()  // Keeps the page until printing is over
        }
    }

    /// Writes a PDF to a temporary file named after the subject.
    @MainActor func pdf() async throws -> URL {
        let page: PrintedPage = PrintedPage()
        try await page.load(document)
        let renderer: PageRenderer = PageRenderer()
        renderer.addPrintFormatter(page.webView.viewPrintFormatter(), startingAtPageAt: 0)
        let data: NSMutableData = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, renderer.paperRect, [kCGPDFContextTitle as String: title])
        for index in 0..<max(renderer.numberOfPages, 1) {
            UIGraphicsBeginPDFPage()
            renderer.drawPage(at: index, in: UIGraphicsGetPDFContextBounds())
        }
        UIGraphicsEndPDFContext()
        // Replaces what was shared before, so that copies of emails don't pile up
        let directory: URL = .temporaryDirectory.appending(path: "Shared Email")
        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url: URL = directory.appending(path: "\(title.filename).pdf")
        try data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        return url
    }
}

// MARK: Transferable
extension PrintedEmail: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .pdf) { email in
            SentTransferredFile(try await email.pdf())
        }
    }
}

extension String {
    /// The text as a file's name, without characters that mean something in a path.
    var filename: String {
        let name: String = replacing(/[\/\\:\x00-\x1F]+/, with: "-").trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        return name.isEmpty ? String(localized: "attachment_unnamed") : String(name.prefix(100))
    }
}

/// A web view that nobody sees, with the same limits as the reader's.
@MainActor
private final class PrintedPage: NSObject, WKNavigationDelegate {
    let webView: WKWebView = MessageWebView<EmptyView>.Coordinator.webView()

    private var continuation: CheckedContinuation<Void, Error>?

    func load(_ document: MessageDocument) async throws {
        webView.frame = CGRect(x: 0.0, y: 0.0, width: PageRenderer.paper.width, height: PageRenderer.paper.height)
        webView.overrideUserInterfaceStyle = .light
        webView.navigationDelegate = self
        if !document.allowsRemoteContent {
            webView.configuration.userContentController.add(try await RemoteContent.blocked)
        }
        let timer: Task<Void, Never> = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { self?.finish(.success(())) }  // Without the pictures that are still missing
        }
        defer { timer.cancel() }
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            webView.loadHTMLString(document.html, baseURL: nil)
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }

    // MARK: WKNavigationDelegate
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        action.request.url?.absoluteString == "about:blank" ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finish(.success(()))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(.failure(URLError(.cannotDecodeContentData)))
    }
}

/// Lays out pages on the paper that is usual here.
private final class PageRenderer: UIPrintPageRenderer {
    static var paper: CGSize {
        Locale.current.measurementSystem == .us ? CGSize(width: 612.0, height: 792.0) : CGSize(width: 595.0, height: 842.0)
    }

    // MARK: UIPrintPageRenderer
    override var paperRect: CGRect { CGRect(origin: .zero, size: Self.paper) }
    override var printableRect: CGRect { paperRect.insetBy(dx: 36.0, dy: 36.0) }
}
#endif
