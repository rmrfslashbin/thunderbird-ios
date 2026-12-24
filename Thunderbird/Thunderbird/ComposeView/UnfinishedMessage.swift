// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import Foundation

/// Keeps the message that is being written on the device, in case the app is closed before it's sent or saved.
actor UnfinishedMessage {
    struct Saved: Codable, Identifiable {
        let message: OutgoingMessage
        /// Whether it was being sent. If so, it may have arrived.
        let isSending: Bool

        // MARK: Identifiable
        var id: UUID { message.id }
    }

    static let shared: UnfinishedMessage = UnfinishedMessage(.applicationSupportDirectory.appending(path: "Unfinished Message.json"))

    init(_ url: URL) {
        self.url = url
    }

    private let url: URL
    private var finished: Set<UUID> = []  // A save that comes late must not bring back a message that was sent

    func save(_ message: OutgoingMessage, isSending: Bool = false) {
        guard !finished.contains(message.id), let data: Data = try? JSONEncoder().encode(Saved(message: message, isSending: isSending)) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: url, options: .atomic)
        #endif
    }

    func remove(_ id: UUID) {
        finished.insert(id)
        try? FileManager.default.removeItem(at: url)
    }

    /// Keeps a message that came back after it was sent or removed.
    func reopen(_ message: OutgoingMessage) {
        finished.remove(message.id)
        save(message)
    }

    func load() -> Saved? {
        guard let data: Data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Saved.self, from: data)
    }
}
