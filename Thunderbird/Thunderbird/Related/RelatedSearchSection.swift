// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

#if os(iOS)
import AuthenticationServices
import Core
import SwiftUI

/// Whether the app may search Underveil. That is off until someone turns it on.
@MainActor
@Observable
final class RelatedSearchSetting {
    static let shared: RelatedSearchSetting = RelatedSearchSetting()

    private static let key: String = "searchesUnderveil"

    private(set) var isOn: Bool = UserDefaults.standard.bool(forKey: key) {
        didSet { UserDefaults.standard.set(isOn, forKey: Self.key) }
    }
    private(set) var isWorking: Bool = false
    /// Why the sign-in failed.
    private(set) var problem: String?

    /// Turns it on, and signs in if necessary.
    ///
    /// - Parameter again: Whether to sign in even though there is a sign-in, because it was refused.
    func turnOn(_ session: WebAuthenticationSession, again: Bool = false) async {
        isWorking = true
        defer { isWorking = false }
        problem = nil
        do {
            if again {
                try await NotificationSignIn.shared.signIn(session)
            } else {
                do {
                    _ = try await NotificationSignIn.shared.token()
                } catch NotificationSignIn.Failure.signedOut {
                    try await NotificationSignIn.shared.signIn(session)
                }
            }
            isOn = true
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            // Not now
        } catch {
            problem = error.message
        }
    }

    func turnOff() {
        isOn = false
        problem = nil
        if [.off, .denied].contains(NewMailNotifications.shared.status) { NotificationSignIn.shared.signOut() }
    }
}

/// The setting for ``RelatedSearch``.
struct RelatedSearchSection: View {
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession: WebAuthenticationSession
    @State private var setting: RelatedSearchSetting = .shared

    private func set(_ isOn: Bool) {
        guard isOn else { return setting.turnOff() }
        Task { await setting.turnOn(webAuthenticationSession) }
    }

    // MARK: View
    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { setting.isOn || setting.isWorking }, set: { set($0) })) {
                HStack {
                    Text("related_toggle")
                    if setting.isWorking {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(setting.isWorking)
        } footer: {
            if let problem: String = setting.problem {
                Text("related_sign_in_failed \(problem)")
            } else {
                Text("related_footer")
            }
        }
    }
}
#endif
