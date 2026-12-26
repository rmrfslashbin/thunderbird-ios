// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import NewMail
import UserNotifications

/// Completes a notification about new mail before iOS shows it.
///
/// It arrives without saying what the mail is. This asks the mail server who wrote and about what, and how many emails
/// are unread. If that takes too long, the notification is shown as it came.
final class NotificationService: UNNotificationServiceExtension, @unchecked Sendable {
    private let lock: NSLock = NSLock()
    private var content: UNMutableNotificationContent?
    private var deliver: ((UNNotificationContent) -> Void)?

    // Only the first call has an effect
    private func finish(_ mail: NewMail?) {
        lock.lock()
        defer { lock.unlock() }
        guard let content, let deliver else { return }
        if let sender: String = mail?.sender {
            content.title = sender
            content.body = mail?.subject ?? String(localized: "no_subject")
        }
        if let unread: Int = mail?.unread {
            content.badge = unread as NSNumber
        }
        self.deliver = nil
        deliver(content)
    }

    // MARK: UNNotificationServiceExtension
    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        let link: MailLink? = MailLink(notification: request.content.userInfo)
        let content: UNMutableNotificationContent? = request.content.mutableCopy() as? UNMutableNotificationContent
        if let link { content?.threadIdentifier = link.accountID }
        if link?.messageID != nil { content?.categoryIdentifier = MailLink.messageCategory }
        guard let content, let settings: NotificationSettings = .saved else {
            contentHandler(request.content)
            return
        }
        lock.withLock {
            self.content = content
            deliver = contentHandler
        }
        Task {
            async let isCleared: Void = DeliveredMail.clear()  // iOS may stop the extension once this one is shown
            let mail: NewMail = await NewMail.read(link, settings)
            await isCleared
            finish(mail)
        }
    }

    override func serviceExtensionTimeWillExpire() {
        finish(nil)
    }
}
