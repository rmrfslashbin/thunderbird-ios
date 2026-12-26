// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

#if os(iOS)
import BackgroundTasks
#endif
import SwiftUI
import UserNotifications

/// The number of unread emails on the app's icon, for those who want it.
@MainActor
enum UnreadBadge {
    /// The setting's key in the user defaults.
    static let key: String = "showsUnreadBadge"

    private static var count: Int?

    /// - Parameter count: The number of unread emails; `nil` if it isn't known, which keeps the last one.
    static func show(_ count: Int?) {
        guard let count else { return }
        self.count = count
        update()
    }

    /// Follows a change of the setting.
    static func update() {
        let count: Int = UserDefaults.standard.bool(forKey: key) ? count ?? 0 : 0
        Task { try? await UNUserNotificationCenter.current().setBadgeCount(count) }
    }

    /// Asks for permission, if nobody has decided yet. iOS asks only once, so this includes notifications.
    static func isAllowed() async -> Bool {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
        return await UNUserNotificationCenter.current().notificationSettings().badgeSetting == .enabled
    }

    #if os(iOS)
    nonisolated static let refreshTask: String = "\(Bundle.main.bundleIdentifier ?? "").refresh"

    /// Asks iOS to let the app read the number again later, and clear notifications about mail that was read meanwhile.
    static func scheduleRefresh() {
        guard UserDefaults.standard.bool(forKey: key) || UserDefaults.standard.bool(forKey: NewMailNotifications.key) else { return }
        let request: BGAppRefreshTaskRequest = BGAppRefreshTaskRequest(identifier: refreshTask)
        request.earliestBeginDate = .now.addingTimeInterval(15.0 * 60.0)
        try? BGTaskScheduler.shared.submit(request)  // Fails if background refresh is off for the app
    }
    #endif
}

/// The setting for ``UnreadBadge``.
struct UnreadBadgeSection: View {
    @AppStorage(UnreadBadge.key) private var isOn: Bool = false
    @Environment(\.openURL) private var openURL: OpenURLAction
    @State private var isDenied: Bool = false

    private func set(_ isOn: Bool) {
        self.isOn = isOn
        isDenied = false
        UnreadBadge.update()
        guard isOn else { return }
        Task {
            if await UnreadBadge.isAllowed() {
                UnreadBadge.update()  // It had no effect before
            } else {
                self.isOn = false
                isDenied = true
            }
        }
    }

    // MARK: View
    var body: some View {
        Section {
            Toggle("badge_toggle", isOn: Binding(get: { isOn }, set: { set($0) }))
            #if os(iOS)
            if isDenied {
                Button("badge_open_settings") {
                    if let url: URL = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            }
            #endif
        } footer: {
            Text(isDenied ? "badge_denied" : "badge_footer")
        }
    }
}
