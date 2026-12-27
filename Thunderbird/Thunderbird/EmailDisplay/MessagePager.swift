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
    ///   - place: Where the emails are.
    ///   - actions: Changes the emails, and holds the list.
    ///   - loadOlder: Adds emails to the end of the list.
    init(_ email: Email, place: MailPlace?, actions: MailActions, loadOlder: @escaping () async -> Void) {
        self.place = place
        self.actions = actions
        self.loadOlder = loadOlder
        self.email = email
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion: Bool
    @AppStorage(QuickActions.messageKey) private var quickActions: QuickActions = .message
    @State private var asked: QuickAction?
    @State private var isCustomizing: Bool = false
    @State private var email: Email
    @State private var edge: Edge = .trailing
    private let place: MailPlace?
    private let actions: MailActions
    private let loadOlder: () async -> Void

    // With the flags it has now
    private var current: Email {
        var email: Email = email
        if let flags: Set<Flag> = actions.flags(of: email) { email.flags = flags }
        return email
    }

    // Search results can be in different mailboxes
    private var here: MailPlace? { place?.holding([email]) }

    private var next: Email? { actions.email(1, after: email) }
    private var previous: Email? { actions.email(-1, after: email) }

    private func show(_ email: Email?, from edge: Edge) {
        guard let email else { return }
        self.edge = edge  // Before the animation, so the email that leaves knows where to go
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) {
            self.email = email
        }
    }

    private func isElsewhere(_ action: QuickAction) -> Bool { QuickAction.available.contains(action) && !quickActions.actions.contains(action) }

    // MARK: View
    var body: some View {
        ZStack {
            VStack {  // Without a container, the reader would be replaced without the transition
                ReadEmailView(email, place: here, actions: actions, asked: $asked)
            }
            .id(email.id)
            .transition(.push(from: edge))
        }
        .overlay(alignment: .bottom) { SendingBar() }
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
                if let place: MailPlace = here {
                    Menu("more_button", systemImage: "ellipsis") {
                        let buttons: MailActionButtons = MailActionButtons(actions: actions, emails: [current], place: place)
                        // Those that aren't below the email
                        ForEach([QuickAction.read, .flag, .archive, .move, .junk, .related, .trash].filter(isElsewhere)) { action in
                            buttons.button(action) { asked = $0 }
                        }
                        Divider()
                        Button("quick_actions_change", systemImage: "slider.horizontal.3") { isCustomizing = true }
                    }
                    .disabled(actions.isGone(email))
                }
            }
        }
        .sheet(isPresented: $isCustomizing) {
            NavigationStack {
                QuickActionsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("done_button") { isCustomizing = false }
                        }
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
