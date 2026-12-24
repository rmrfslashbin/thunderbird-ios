// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation
import IMAP
import JMAP
import Synchronization

/// An account's connection to its server, used by one operation at a time.
///
/// An operation can take several commands, such as `SELECT` and then `FETCH`. If two of them shared a connection at the same
/// time, one could fetch from the mailbox that the other selected, and show its emails under the wrong name.
final class AccountConnection: @unchecked Sendable {
    /// The connection of the account with this `id`.
    static func shared(_ id: UUID) -> AccountConnection {
        all.withLock { all in
            let connection: AccountConnection = all[id] ?? AccountConnection()
            all[id] = connection
            return connection
        }
    }

    /// Makes later operations use a new connection. An operation that is running finishes on the old one, which closes when
    /// nothing uses it anymore.
    static func forget(_ id: UUID) {
        all.withLock { $0[id] = nil }
    }

    /// The signed-in clients. Only for use inside ``exclusively(_:)``.
    var imap: IMAPClient?
    var jmap: JMAPClient?

    /// Runs `operation` after the ones that were asked for earlier.
    func exclusively<T>(_ operation: () async throws -> T) async throws -> T {
        await withCheckedContinuation { continuation in
            let isFree: Bool = queue.withLock { queue in
                guard queue.isBusy else {
                    queue.isBusy = true
                    return true
                }
                queue.waiting.append(continuation)
                return false
            }
            if isFree {
                continuation.resume()
            }
        }
        defer {
            let next: CheckedContinuation<Void, Never>? = queue.withLock { queue in
                guard !queue.waiting.isEmpty else {
                    queue.isBusy = false
                    return nil
                }
                return queue.waiting.removeFirst()  // Stays busy, for the next one
            }
            next?.resume()
        }
        try Task.checkCancellation()  // No longer wanted, for example because another mailbox was opened since
        return try await operation()
    }

    private struct Queue {
        var isBusy: Bool = false
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private static let all: Mutex<[UUID: AccountConnection]> = Mutex([:])
    private let queue: Mutex<Queue> = Mutex(Queue())
}
