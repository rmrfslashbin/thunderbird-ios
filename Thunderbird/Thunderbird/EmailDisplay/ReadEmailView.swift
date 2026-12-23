// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI
import WebKit

/// A full-screen reader for one email: its HTML body in a `WebView`, reloaded from its account when the view appears.
struct ReadEmailView: View {
    /// - Parameters:
    ///   - email: The email to show.
    ///   - account: The account the email was loaded from, to reload it from; `nil` to skip the reload.
    init(_ email: Email, account: Account?) {
        self.email = email
        self.account = account
    }

    @State private var email: Email
    private let account: Account?

    /// Reload the email from its account, keeping the current copy if the reload fails or there is no account.
    private func refresh() async {
        guard let account else { return }
        email = (try? await account.email(email)) ?? email
    }

    // MARK: View
    var body: some View {
        WebView(htmlString: email.body?.html() ?? "")
            .ignoresSafeArea()
            .task {
                await refresh()
            }
    }
}

#if os(macOS)
/// A web view that renders an HTML string, wrapping `WKWebView` for macOS.
///
/// The string reloads whenever the view updates, with no base URL.
struct WebView: NSViewRepresentable {
    let htmlString: String

    // MARK: NSViewRepresentable
    func updateNSView(_ view: WKWebView, context: Context) {
        view.loadHTMLString(htmlString, baseURL: nil)
    }

    func makeNSView(context: Context) -> WKWebView {
        WKWebView()
    }
}
#elseif os(iOS)
/// A web view that renders an HTML string, wrapping `WKWebView` for iOS.
///
/// The string reloads whenever the view updates, with no base URL.
struct WebView: UIViewRepresentable {
    let htmlString: String

    // MARK: UIViewRepresentable
    func updateUIView(_ view: WKWebView, context: Context) {
        view.loadHTMLString(htmlString, baseURL: nil)
    }

    func makeUIView(context: Context) -> WKWebView {
        WKWebView()
    }
}
#endif
