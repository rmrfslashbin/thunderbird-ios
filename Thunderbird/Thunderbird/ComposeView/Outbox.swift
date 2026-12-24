// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI
import UserNotifications

/// Holds a message for a moment before it's sent, so that sending can be undone.
///
/// It's sent early when the app is left or another message follows. A message that couldn't be sent, or whose sending was
/// undone, comes back to be written on. Until it was sent it's also kept on the device, in case the app is closed.
@MainActor
@Observable
final class Outbox {
    /// A message to go on writing.
    struct Returned: Identifiable {
        let message: OutgoingMessage
        /// Why it's back; `nil` if nothing went wrong.
        var problem: Error?

        // MARK: Identifiable
        var id: UUID { message.id }
    }

    /// The setting for how many seconds a message is held. None if it's zero.
    static let delayKey: String = "undoSendDelay"
    static let defaultDelay: Int = 10

    private struct Pending {
        let message: OutgoingMessage
        let store: UnfinishedMessage
        let send: @Sendable () async throws -> Error?
    }

    /// - Parameter folder: Where to keep messages until they were sent.
    init(_ folder: URL = .applicationSupportDirectory.appending(path: "Outgoing")) {
        self.folder = folder
    }

    private(set) var returned: [Returned] = []
    /// What went wrong with the copy of a message that was sent.
    var copyError: Error?
    /// Goes up when a message was sent, which can add one to a list.
    private(set) var changes: Int = 0

    private let folder: URL
    private var pending: Pending?
    private var timer: Task<Void, Never>?
    private var sending: Int = 0

    /// Whether sending can still be undone.
    var isWaiting: Bool { pending != nil }
    var isBusy: Bool { pending != nil || sending > 0 }

    func send(_ message: OutgoingMessage, after delay: Duration, _ send: @escaping @Sendable () async throws -> Error?) async {
        commitNow()
        let store: UnfinishedMessage = store(message.id)
        pending = Pending(message: message, store: store, send: send)
        timer = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            commitNow()
        }
        await store.save(message)
    }

    func undo() {
        timer?.cancel()
        guard let pending else { return }
        self.pending = nil
        returned.append(Returned(message: pending.message))
    }

    /// Sends a message that was still waiting.
    @discardableResult func commitNow() -> Task<Void, Never>? {
        timer?.cancel()
        guard let pending else { return nil }
        self.pending = nil
        sending += 1
        return Task {
            await withBackgroundTime {
                await pending.store.save(pending.message, isSending: true)
                do {
                    copyError = try await pending.send()
                    await pending.store.remove(pending.message.id)
                    changes += 1
                } catch {
                    let error: Error = AccountError(error) ?? error
                    returned.append(Returned(message: pending.message, problem: error))
                    await Self.notify(error)
                }
            }
            sending -= 1
        }
    }

    /// Brings back messages from when the app was closed.
    func restore(_ messages: [UnfinishedMessage.Saved]) {
        for saved in messages where !returned.contains(where: { $0.id == saved.id }) {
            returned.append(Returned(message: saved.message, problem: saved.isSending ? SMTPError.deliveryUnknown : nil))
        }
    }

    /// The messages that were waiting or being sent when the app was closed.
    func saved() -> [UnfinishedMessage.Saved] {
        guard !isBusy, let urls: [URL] = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        return urls.compactMap { url in
            (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(UnfinishedMessage.Saved.self, from: $0) }
        }
    }

    /// Hands over the next message that came back. It's then kept as the one being written.
    func takeReturned(keepingIn unfinished: UnfinishedMessage = .shared) async -> Returned? {
        guard !returned.isEmpty else { return nil }
        let next: Returned = returned.removeFirst()
        await unfinished.reopen(next.message)
        await store(next.id).remove(next.id)
        return next
    }

    private func store(_ id: UUID) -> UnfinishedMessage {
        UnfinishedMessage(folder.appending(path: "\(id).json"))
    }

    // Someone who left the app thinks that the message was sent
    private static func notify(_ error: Error) async {
        #if os(iOS)
        guard UIApplication.shared.applicationState == .background else { return }
        let content: UNMutableNotificationContent = UNMutableNotificationContent()
        content.title = String(localized: "undo_send_failed")
        content.body = error.message
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        #endif
    }
}

/// Says that a message is being sent, and offers to undo it while that's possible.
struct SendingBar: View {
    @Environment(Outbox.self) private var outbox: Outbox?

    // MARK: View
    var body: some View {
        ZStack { bar }
            .animation(.default, value: outbox?.isBusy)
    }

    @ViewBuilder private var bar: some View {
        if let outbox, outbox.isBusy {
            HStack(spacing: 16.0) {
                Text("undo_send_sending")
                    .lineLimit(1)
                    .frame(minHeight: 44.0)
                if outbox.isWaiting {
                    Button("undo_button") {
                        outbox.undo()
                    }
                    .fontWeight(.semibold)
                    .frame(minHeight: 44.0)
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 20.0)
            .background(.regularMaterial, in: .capsule)
            .shadow(color: .black.opacity(0.15), radius: 8.0, y: 2.0)
            .padding(.bottom, 8.0)
            .transition(.opacity)
            .onAppear {
                AccessibilityNotification.Announcement(String(localized: "undo_send_sending")).post()
            }
        }
    }
}

/// The setting for ``Outbox``.
struct UndoSendSection: View {
    @AppStorage(Outbox.delayKey) private var delay: Int = Outbox.defaultDelay

    // MARK: View
    var body: some View {
        Section {
            Picker("undo_send_setting", selection: $delay) {
                Text("undo_send_off").tag(0)
                ForEach([5, 10, 20, 30], id: \.self) { seconds in
                    Text(Duration.seconds(seconds), format: .units(allowed: [.seconds], width: .wide)).tag(seconds)
                }
            }
        } footer: {
            Text("undo_send_footer")
        }
    }
}
