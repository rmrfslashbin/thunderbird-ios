// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

#if os(iOS)
import AuthenticationServices
import Core
import OSLog
import SwiftUI
import UserNotifications

/// Notifications about new mail, for those who want them.
///
/// iOS ends an app's connections soon after it was left, so a service that watches the mailbox tells Apple when there is
/// new mail, without saying what it is. The app's extension then asks the mail server who wrote.
@MainActor
@Observable
final class NewMailNotifications {
    static let shared: NewMailNotifications = NewMailNotifications()

    enum Status: Equatable {
        case off, working, on
        /// iOS doesn't let the app notify.
        case denied
        /// The sign-in has ended.
        case signedOut
        /// This sign-in isn't allowed to use notifications.
        case refused
        /// Apple hasn't given this device a token yet. The setup goes on by itself once it has.
        case waiting
        case failed(String)
    }

    /// The settings' keys in the user defaults.
    static let key: String = "notifiesNewMail"
    static let contentKey: String = "showsNotificationContent"

    private(set) var status: Status = UserDefaults.standard.bool(forKey: key) ? .on : .off
    /// The mail that a tapped notification or a link leads to, until it was opened.
    var link: MailLink?
    /// Goes up when an email was changed from its notification, so that the list can be read again.
    private(set) var changes: Int = 0

    @ObservationIgnored private let deviceToken: PushToken = PushToken { UIApplication.shared.registerForRemoteNotifications() }
    private static let service: URL = URL(string: "https://api.pbj.webby.sigler.io/api/v1/devices")!
    private static let registrationKey: String = "notificationRegistration"
    private let logger: Logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "notifications")

    private var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: Self.key) }
        set { UserDefaults.standard.set(newValue, forKey: Self.key) }
    }

    /// Turns notifications on, asking for everything they need.
    func turnOn(_ session: WebAuthenticationSession) async {
        if status == .refused { NotificationSignIn.shared.signOut() }  // Someone else may be allowed
        status = .working
        guard await Self.isAllowed() else {
            status = .denied
            return
        }
        do {
            if status(of: await Result { try await NotificationSignIn.shared.token() }) != nil {
                try await NotificationSignIn.shared.signIn(session)
            }
            isOn = true
            await register()
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            status = isOn ? .signedOut : .off
        } catch {
            status = .failed(error.message)
        }
    }

    /// Turns them off. This device stops accepting them even if the service can't be told now.
    func turnOff() async {
        isOn = false
        status = .off
        UIApplication.shared.unregisterForRemoteNotifications()
        NotificationSettings.delete()
        if let device: String = deviceToken.value, let token: String = try? await NotificationSignIn.shared.token() {
            _ = try? await send("DELETE", Self.service.appending(path: device), token: token)
        }
        guard !isOn else { return }  // Turned on again meanwhile
        UserDefaults.standard.removeObject(forKey: Self.registrationKey)
        deviceToken.reset()
        if !RelatedSearchSetting.shared.isOn { NotificationSignIn.shared.signOut() }
    }

    /// Follows up at each launch, because iOS may give the device another token. Once a day also keeps the sign-in alive.
    func resume() async {
        guard isOn else { return }
        guard await UNUserNotificationCenter.current().notificationSettings().alertSetting == .enabled else {
            status = .denied
            return
        }
        await register()
    }

    /// Tells the service which device to notify.
    func register() async {
        guard isOn else { return }  // A late token may come after they were turned off
        deviceToken.arrivedLate = { [weak self] in Task { await self?.register() } }
        let result: Result<Void, Error> = await Result {
            let device: String = try await deviceToken.get()
            guard isOn else { return }
            let defaults: UserDefaults = .standard
            let last: [String: Any] = defaults.dictionary(forKey: Self.registrationKey) ?? [:]
            if last["device"] as? String == device, let date: Date = last["date"] as? Date, date.timeIntervalSinceNow > -86_400.0, status == .on { return }
            let body: [String: String] = [
                "platform": "ios", "token": device, "bundle_id": Bundle.main.bundleIdentifier ?? "", "environment": Self.environment
            ]
            try await send("POST", Self.service, body: try JSONEncoder().encode(body), token: try await NotificationSignIn.shared.token())
            defaults.set(["device": device, "date": Date.now], forKey: Self.registrationKey)
        }
        guard isOn else { return }
        status = status(of: result) ?? .on
        if status != .on { logger.error("Registration failed: \(String(describing: result), privacy: .private)") }
    }

    func didRegister(_ token: Data) {
        deviceToken.receive(.success(token.map { String(format: "%02x", $0) }.joined()))
    }

    func didFailToRegister(_ error: Error) {
        deviceToken.receive(.failure(error))
    }

    /// Does what a notification's button says. If that fails, another notification tells why.
    func press(_ button: NotificationButton, on link: MailLink) async {
        await withBackgroundTime {
            let accounts: [Account] = AccountManager().allAccounts  // The app may have been started just for this
            do {
                try await button.perform(on: link, in: accounts)
                changes += 1
                let manager: UnifiedMailboxManager = UnifiedMailboxManager()
                manager.update(accounts: accounts)
                await manager.refreshMailboxes()
                UnreadBadge.show(manager.unreadInInboxes)
            } catch {
                let content: UNMutableNotificationContent = UNMutableNotificationContent()
                content.title = String(localized: "notification_button_failed")
                content.body = (AccountError(error) ?? error).message
                content.userInfo = ["deep_link": link.url.absoluteString]
                try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
            }
        }
    }

    private static var environment: String {
        #if DEBUG
        "sandbox"
        #else
        "production"
        #endif
    }

    // What is wrong, if anything
    private func status<T>(of result: Result<T, Error>) -> Status? {
        switch result {
        case .success: nil
        case .failure(NotificationSignIn.Failure.signedOut): .signedOut
        case .failure(PushToken.Failure.waiting): .waiting
        case .failure(let error as URLError) where error.code == .userAuthenticationRequired: .refused
        case .failure(let error): .failed(error.message)
        }
    }

    private func send(_ method: String, _ url: URL, body: Data? = nil, token: String) async throws {
        var request: URLRequest = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("UnderveilMail-ios/\(Bundle.main.version)", forHTTPHeaderField: "User-Agent")
        let (_, response): (Data, URLResponse) = try await URLSession.shared.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300: return
        case 401, 403: throw URLError(.userAuthenticationRequired)
        default: throw URLError(.badServerResponse)
        }
    }

    /// Asks for permission, if nobody has decided yet.
    static func isAllowed() async -> Bool {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
        return await UNUserNotificationCenter.current().notificationSettings().alertSetting == .enabled
    }
}

extension NewMailNotifications {
    /// Keeps what the extension needs to know up to date.
    ///
    /// - Parameter unread: The unread emails in an account's inbox; `nil` if they weren't counted yet.
    func save(_ accounts: [Account], unread: (Account) -> Int?) {
        guard isOn else { return }
        let saved: [NotificationSettings.Account] = NotificationSettings.saved?.accounts ?? []
        let defaults: UserDefaults = .standard
        NotificationSettings(
            accounts: accounts.map { account in
                let user: String = account.emailAddress?.value ?? ""
                let server: Server? = account.server(.jmap)
                return NotificationSettings.Account(
                    user: user, host: server?.hostname, port: server?.port ?? 443,
                    unread: unread(account) ?? saved.first { $0.user == user }?.unread)
            },
            showsContent: defaults.object(forKey: Self.contentKey) as? Bool ?? true,
            showsBadge: defaults.bool(forKey: UnreadBadge.key)
        ).save()
    }
}

private extension Result where Failure == Error {
    @MainActor init(_ body: @MainActor () async throws -> Success) async {
        do {
            self = .success(try await body())
        } catch {
            self = .failure(error)
        }
    }
}

extension Bundle {
    /// The app's version and build number, such as "1.0 (9)".
    var version: String {
        "\(infoDictionary?["CFBundleShortVersionString"] ?? "") (\(infoDictionary?["CFBundleVersion"] ?? ""))"
    }
}

/// Receives what iOS tells only an app delegate.
final class AppDelegate: NSObject, UIApplicationDelegate, @preconcurrency UNUserNotificationCenterDelegate {
    // MARK: UIApplicationDelegate
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().setNotificationCategories([NotificationButton.category])
        Task { await NewMailNotifications.shared.resume() }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        NewMailNotifications.shared.didRegister(deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        NewMailNotifications.shared.didFailToRegister(error)
    }

    // MARK: UNUserNotificationCenterDelegate
    // Not the async forms: they answer on another thread, and UIKit then ends the app
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.badge, .banner, .list])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let link: MailLink? = MailLink(notification: response.notification.request.content.userInfo)
        guard let link, let button: NotificationButton = NotificationButton(rawValue: response.actionIdentifier) else {
            NewMailNotifications.shared.link = link
            completionHandler()
            return
        }
        Task {
            await NewMailNotifications.shared.press(button, on: link)
            completionHandler()  // iOS may stop the app after this
        }
    }
}

/// The settings for ``NewMailNotifications``.
struct NewMailNotificationsSection: View {
    @AppStorage(NewMailNotifications.contentKey) private var showsContent: Bool = true
    @Environment(\.openURL) private var openURL: OpenURLAction
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession: WebAuthenticationSession
    @State private var notifications: NewMailNotifications = .shared

    private func turnOn() {
        Task { await notifications.turnOn(webAuthenticationSession) }
    }

    private var isOn: Bool { ![.off, .denied].contains(notifications.status) }

    private var footer: Text {
        switch notifications.status {
        case .off, .working, .on: Text("notifications_footer")
        case .denied: Text("notifications_denied")
        case .signedOut: Text("notifications_signed_out")
        case .refused: Text("notifications_refused")
        case .waiting: Text("notifications_waiting")
        case .failed(let message): Text("notifications_failed \(message)")
        }
    }

    // MARK: View
    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { isOn }, set: { $0 ? turnOn() : { Task { await notifications.turnOff() } }() })) {
                HStack {
                    Text("notifications_toggle")
                    if notifications.status == .working {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(notifications.status == .working)
            switch notifications.status {
            case .off, .working: EmptyView()
            case .on:
                Toggle("notifications_content_toggle", isOn: $showsContent)
                NavigationLink("notifications_choice") { NotificationChoiceView() }
            case .denied:
                Button("badge_open_settings") {
                    if let url: URL = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            case .signedOut, .refused: Button("notifications_sign_in", action: turnOn)
            case .waiting, .failed: Button("retry_button", action: turnOn)
            }
        } footer: {
            footer
        }
    }
}
#endif
