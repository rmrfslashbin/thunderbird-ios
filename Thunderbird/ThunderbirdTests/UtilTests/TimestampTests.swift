// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation
import Testing
@testable import Thunderbird

struct TimestampTests {
    //Expect: Write the local time with its offset, in summer and in winter.
    @Test(arguments: [
        (1_798_073_292.9, "America/New_York", "2026-12-23T19:48:12-05:00"), (1_782_000_000.0, "America/New_York", "2026-06-20T20:00:00-04:00"),
        (1_798_073_292.0, "Asia/Kolkata", "2026-12-24T06:18:12+05:30")
    ]) func timestamp(_ seconds: Double, _ timeZone: String, _ expected: String) throws {
        #expect(Date(timeIntervalSince1970: seconds).timestamp(in: try #require(TimeZone(identifier: timeZone))) == expected)
    }
}
