// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import Account
import Foundation
import Synchronization
import Testing

struct AccountConnectionTests {
    //Expect: Run operations one at a time and in order, whatever thread they come from.
    //Case: When many start together, and some fail.
    @Test func exclusively_runsOneOperationAtATime() async throws {
        let id: UUID = UUID()
        let running: Mutex<(now: Int, most: Int, done: Int)> = Mutex((0, 0, 0))
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<50 {
                group.addTask {
                    try? await AccountConnection.shared(id).exclusively {
                        running.withLock {
                            $0.now += 1
                            $0.most = max($0.most, $0.now)
                        }
                        try? await Task.sleep(for: .milliseconds(1))
                        running.withLock {
                            $0.now -= 1
                            $0.done += 1
                        }
                        if index.isMultiple(of: 7) { throw URLError(.unknown) }
                    }
                }
            }
        }
        running.withLock { #expect($0 == (0, 1, 50)) }
    }

    //Expect: Skip an operation that is no longer wanted, and go on to the next.
    //Case: When a task is cancelled while it waits.
    @Test func exclusively_skipsCancelledOperation() async throws {
        let connection: AccountConnection = AccountConnection()
        let ran: Mutex<[String]> = Mutex([])
        let first = Task { try await connection.exclusively { try? await Task.sleep(for: .milliseconds(100)) } }
        try await Task.sleep(for: .milliseconds(20))
        let second = Task { try await connection.exclusively { ran.withLock { $0.append("second") } } }
        second.cancel()
        let third = Task { try await connection.exclusively { ran.withLock { $0.append("third") } } }
        try await first.value
        try await third.value
        await #expect(throws: CancellationError.self) { try await second.value }
        ran.withLock { #expect($0 == ["third"]) }
    }

    //Expect: Start over with a new connection.
    //Case: When the account's settings changed.
    @Test func forget_replacesConnection() {
        let id: UUID = UUID()
        let connection: AccountConnection = .shared(id)
        #expect(AccountConnection.shared(id) === connection)
        AccountConnection.forget(id)
        #expect(AccountConnection.shared(id) !== connection)
    }
}
