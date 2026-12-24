// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import SwiftUI
import WebKit

/// Shows an email's text, with SwiftUI content above it that scrolls along.
///
/// The email can't run scripts, keep cookies or replace the page, and loads nothing from the network unless its
/// ``MessageDocument`` allows it. Tapped links open outside the app through `openURL`.
struct MessageWebView<Header: View> {
    let document: MessageDocument
    let openURL: OpenURLAction
    @ViewBuilder let header: Header

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var openURL: OpenURLAction?
        private var document: MessageDocument?
        private var loading: Task<Void, Never>?

        static func webView() -> WKWebView {
            let configuration: WKWebViewConfiguration = WKWebViewConfiguration()
            configuration.defaultWebpagePreferences.allowsContentJavaScript = false
            configuration.websiteDataStore = .nonPersistent()
            configuration.userContentController.addUserScript(
                WKUserScript(source: fitWidth, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
            return WKWebView(frame: .zero, configuration: configuration)
        }

        // Shrinks an email that is wider than the screen until it fits. Many have a fixed width, made for a computer.
        // This is the app's own script, apart from the email's, which stay off.
        private static var fitWidth: String {
            """
            (() => {
                let width = 0;
                const viewport = document.createElement("meta");
                viewport.name = "viewport";
                const fit = () => {
                    width = window.outerWidth;
                    // Try the real width first: the email may adapt to it
                    viewport.content = "width=device-width, initial-scale=1";
                    const page = document.documentElement;
                    if (!document.body || page.scrollWidth <= page.clientWidth + 1) return;
                    const margin = parseFloat(getComputedStyle(document.body).marginRight) || 0;
                    viewport.content = "width=" + Math.ceil(page.scrollWidth + margin);
                };
                document.querySelectorAll("meta[name=viewport i]").forEach(other => other.remove());
                document.head.append(viewport);
                fit();
                window.addEventListener("load", fit);  // Pictures can make it wider
                window.addEventListener("resize", () => { if (window.outerWidth != width) fit(); });
            })()
            """
        }

        func load(_ document: MessageDocument, in view: WKWebView) {
            guard document != self.document else { return }  // SwiftUI updates often; reloading would lose the place
            self.document = document
            loading?.cancel()
            loading = Task {
                let blockAll: WKContentRuleList?
                do {
                    blockAll = document.allowsRemoteContent ? nil : try await RemoteContent.blocked
                } catch {
                    return  // Never show the email without the block
                }
                guard !Task.isCancelled else { return }
                view.configuration.userContentController.removeAllContentRuleLists()
                if let blockAll {
                    view.configuration.userContentController.add(blockAll)
                }
                view.loadHTMLString(document.html, baseURL: nil)
            }
        }

        // MARK: WKNavigationDelegate
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard action.navigationType == .linkActivated else {
                return action.request.url?.absoluteString == "about:blank" ? .allow : .cancel  // The email itself, or a redirect in it
            }
            if let url: URL = action.request.url, ["https", "http", "mailto", "tel"].contains(url.scheme?.lowercased()) {
                openURL?(url)
            }
            return .cancel
        }
    }

    @MainActor func makeCoordinator() -> Coordinator {
        Coordinator()
    }
}

/// A content rule that stops every request to the network.
@MainActor
enum RemoteContent {
    static var blocked: WKContentRuleList {
        get async throws {
            if let list { return list }
            let rules: String = """
                [
                    {"trigger": {"url-filter": ".*"}, "action": {"type": "block"}},
                    {"trigger": {"url-filter": "^data:"}, "action": {"type": "ignore-previous-rules"}},
                    {"trigger": {"url-filter": "^about:"}, "action": {"type": "ignore-previous-rules"}}
                ]
                """
            guard let compiled: WKContentRuleList = try await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "block-remote-content", encodedContentRuleList: rules) else {
                throw URLError(.cannotLoadFromNetwork)
            }
            list = compiled
            return compiled
        }
    }

    private static var list: WKContentRuleList?
}

#if os(iOS)
extension MessageWebView: UIViewRepresentable {
    func makeUIView(context: Context) -> HeaderWebView {
        let view: HeaderWebView = HeaderWebView(webView: Coordinator.webView())
        view.webView.navigationDelegate = context.coordinator
        view.show(header)
        return view
    }

    func updateUIView(_ view: HeaderWebView, context: Context) {
        context.coordinator.openURL = openURL
        view.show(header.environment(\.self, context.environment))
        view.setNeedsLayout()
        context.coordinator.load(document, in: view.webView)
    }
}

/// A web view with a SwiftUI header in the space above its page.
final class HeaderWebView: UIView {
    let webView: WKWebView
    private let header: UIHostingController<AnyView> = UIHostingController(rootView: AnyView(EmptyView()))

    init(webView: WKWebView) {
        self.webView = webView
        super.init(frame: .zero)
        webView.isOpaque = false  // Avoids a white flash in dark mode
        webView.backgroundColor = .systemBackground
        header.view.backgroundColor = .systemBackground
        header.safeAreaRegions = []
        addSubview(webView)
        webView.scrollView.addSubview(header.view)
    }

    @available(*, unavailable) required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ content: some View) {
        header.rootView = AnyView(
            content
                .fixedSize(horizontal: false, vertical: true)
                // Parts of it load later, or change when they are tapped, and the page has to make room
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: { [weak self] _ in
                    self?.setNeedsLayout()
                })
    }

    // MARK: UIView
    override func layoutSubviews() {
        super.layoutSubviews()
        webView.frame = bounds
        let scrollView: UIScrollView = webView.scrollView
        let width: CGFloat = bounds.inset(by: safeAreaInsets).width
        let height: CGFloat = header.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height.rounded(.up)
        header.view.frame = CGRect(x: 0.0, y: -height, width: width, height: height)
        guard scrollView.contentInset.top != height else { return }
        let isAtTop: Bool = scrollView.contentOffset.y <= -scrollView.adjustedContentInset.top
        scrollView.contentInset.top = height
        if isAtTop {
            scrollView.contentOffset.y = -scrollView.adjustedContentInset.top
        }
    }
}
#elseif os(macOS)
extension MessageWebView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSStackView {
        let webView: WKWebView = Coordinator.webView()
        webView.navigationDelegate = context.coordinator
        let view: NSStackView = NSStackView(views: [NSHostingView(rootView: AnyView(header)), webView])
        view.orientation = .vertical
        return view
    }

    func updateNSView(_ view: NSStackView, context: Context) {
        context.coordinator.openURL = openURL
        (view.views.first as? NSHostingView<AnyView>)?.rootView = AnyView(header)
        guard let webView: WKWebView = view.views.last as? WKWebView else { return }
        context.coordinator.load(document, in: webView)
    }
}
#endif
