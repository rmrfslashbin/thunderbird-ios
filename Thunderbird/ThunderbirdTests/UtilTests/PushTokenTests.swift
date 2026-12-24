// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

#if os(iOS)
import Foundation
import Testing
@testable import Thunderbird

@MainActor struct PushTokenTests {
    @MainActor private final class Count {
        var value: Int = 0
    }

    @Test func inTime() async throws {
        let late: Count = Count()
        var token: PushToken!
        token = PushToken { token.receive(.success("a")) }
        token.arrivedLate = { late.value += 1 }
        //Expect: The token, and nobody is told about it a second time
        #expect(try await token.get(within: .seconds(5)) == "a")
        token.receive(.success("a"))
        #expect(late.value == 0)
    }

    @Test func late() async throws {
        let late: Count = Count()
        let token: PushToken = PushToken {}
        token.arrivedLate = { late.value += 1 }
        //Expect: Still waiting, which is not the same as being offline
        await #expect(throws: PushToken.Failure.waiting) { try await token.get(within: .milliseconds(1)) }
        #expect(late.value == 0)
        //Expect: The setup goes on by itself, once
        token.receive(.success("a"))
        token.receive(.success("a"))
        #expect(late.value == 1)
        #expect(try await token.get(within: .milliseconds(1)) == "a")
    }

    @Test func turnedOffWhileWaiting() async {
        let late: Count = Count()
        let token: PushToken = PushToken {}
        token.arrivedLate = { late.value += 1 }
        _ = try? await token.get(within: .milliseconds(1))
        token.reset()
        token.receive(.success("a"))
        //Expect: Nothing is set up for someone who turned notifications off
        #expect(late.value == 0)
    }

    @Test func triesAgainAfterAnError() async throws {
        var answers: [Result<String, Error>] = [.success("a"), .failure(URLError(.badServerResponse))]
        var token: PushToken!
        token = PushToken { token.receive(answers.removeLast()) }
        await #expect(throws: URLError.self) { try await token.get(within: .seconds(5)) }
        //Expect: The error from before doesn't count any longer
        #expect(try await token.get(within: .seconds(5)) == "a")
    }
}
#endif
