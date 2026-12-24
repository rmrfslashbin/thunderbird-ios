// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI

/// Reads the emails of a list one after the other, starting with the one that was opened.
///
/// Swiping toward the leading edge shows the next email. The opposite swipe stays the system's, and goes back to the list.
/// The buttons do the same for people who can't swipe, and also go to the previous email.
struct MessagePager: View {
    /// - Parameters:
    ///   - email: The email to start with.
    ///   - account: The account that the emails belong to.
    ///   - mailbox: The mailbox the emails are in.
    ///   - actions: Changes the emails, and holds the list.
    ///   - loadOlder: Adds emails to the end of the list.
    init(_ email: Email, account: Account?, mailbox: Mailbox?, actions: MailActions, loadOlder: @escaping () async -> Void) {
        self.account = account
        self.mailbox = mailbox
        self.actions = actions
        self.loadOlder = loadOlder
        self.email = email
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion: Bool
    @State private var email: Email
    @State private var edge: Edge = .trailing
    private let account: Account?
    private let mailbox: Mailbox?
    private let actions: MailActions
    private let loadOlder: () async -> Void

    // With the flags it has now
    private var current: Email {
        var email: Email = email
        if let flags: Set<Flag> = actions.flags(of: email) { email.flags = flags }
        return email
    }

    private var next: Email? { actions.email(1, after: email) }
    private var previous: Email? { actions.email(-1, after: email) }

    private func show(_ email: Email?, from edge: Edge) {
        guard let email else { return }
        self.edge = edge  // Before the animation, so the email that leaves knows where to go
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) {
            self.email = email
        }
    }

    // MARK: View
    var body: some View {
        ZStack {
            VStack {  // Without a container, the reader would be replaced without the transition
                ReadEmailView(email, account: account, mailbox: mailbox, actions: actions)
            }
            .id(email.id)
            .transition(.push(from: edge))
        }
        #if os(iOS)
        .gesture(
            SwipeForward {
                show(next, from: .trailing)
            })
        #endif
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("previous_email_button", systemImage: "chevron.up") {
                    show(previous, from: .leading)
                }
                .disabled(previous == nil)
                Button("next_email_button", systemImage: "chevron.down") {
                    show(next, from: .trailing)
                }
                .disabled(next == nil)
                if let account, let mailbox {
                    Menu("more_button", systemImage: "ellipsis") {
                        let buttons: MailActionButtons = MailActionButtons(actions: actions, emails: [current], mailbox: mailbox, account: account)
                        buttons.read
                        buttons.flag
                        buttons.junk
                    }
                    .disabled(actions.isGone(email))
                }
            }
        }
        .task(id: email.id) {
            guard next == nil, actions.loader.hasOlder else { return }
            // Not part of this task, which is canceled when another email is shown
            Task { await loadOlder() }
        }
    }
}

#if os(iOS)
/// A quick swipe toward the leading edge, anywhere except on something that can itself scroll that way.
private struct SwipeForward: UIGestureRecognizerRepresentable {
    let action: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        // MARK: UIGestureRecognizerDelegate
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view: UIView? = touch.view
            while let current: UIView = view {
                if let scrollView: UIScrollView = current as? UIScrollView, scrollView.canScrollForward { return false }
                view = current.superview
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true  // An email's own scroll view would otherwise keep every touch
        }
    }

    // MARK: UIGestureRecognizerRepresentable
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UISwipeGestureRecognizer {
        let recognizer: UISwipeGestureRecognizer = UISwipeGestureRecognizer()
        recognizer.direction = UIApplication.shared.userInterfaceLayoutDirection == .rightToLeft ? .right : .left
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UISwipeGestureRecognizer, context: Context) {
        action()
    }
}

extension UIScrollView {
    /// Whether there is more to see toward the trailing edge, such as in an email that was zoomed in.
    var canScrollForward: Bool {
        guard isScrollEnabled else { return false }
        if effectiveUserInterfaceLayoutDirection == .rightToLeft {
            return contentOffset.x > -adjustedContentInset.left + 1.0
        }
        return contentOffset.x + bounds.width < contentSize.width + adjustedContentInset.right - 1.0
    }
}
#endif
