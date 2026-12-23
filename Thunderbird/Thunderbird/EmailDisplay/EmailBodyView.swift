// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import InfomaniakRichHTMLEditor
import SwiftUI
import Core

/// A scrolling rich-text view of an email's body, either read-only or editable for composing.
///
/// When `editable` is `true`, the view shows a `ComposeHeaderView` above the editor and a formatting toolbar above the
/// keyboard. Tapped links open through the environment's `openURL`.
///
/// The editor starts with the email's HTML, or empty if there is no email.
struct EmailBodyView: View {
    @Environment(\.openURL) private var openURL: OpenURLAction
    @State var html: String = ""
    @State private var selection = ""
    @State private var textAttributes = TextAttributes()
    @FocusState private var keyboardShown: Bool
    @State var email: Email?
    let editable: Bool

    /// Keyboard focus, which ignores changes when the view isn't `editable`.
    var focusBinding: Binding<Bool> {
        Binding(
            get: {
                return keyboardShown
            },
            set: { newValue in
                if editable {
                    keyboardShown = newValue
                }
            }
        )
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                if (editable) {
                    ComposeHeaderView(email: email)
                }
                RichHTMLEditor(html: $html, selection: $selection, editable: editable, textAttributes: textAttributes)
                    .handleLinkOpening(perform: { URL in
                        Task { @MainActor in
                            // This results in intermittent crashing when tapping on links, even when run on the main thread. There is significantly increased stability by using the `prefersInApp` option available in iOS 26 and later.
                            openURL(URL)
                        }
                        return true
                    })
                    .padding()
                    .focused($keyboardShown)
            }

            if editable {
                ComposeToolbar(textAttributes: textAttributes, keyboardShown: focusBinding, selection: $selection)
                    .frame(height: keyboardShown ? 44 : 0)
                    .animation(.easeIn(duration: 0.25), value: keyboardShown)
            }
        }
        .onAppear {
            html = email?.body?.html() ?? ""
        }
    }
}

#Preview {
    EmailBodyView(editable: false)
}
