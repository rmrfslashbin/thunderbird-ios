// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation

extension Date {
    /// The date and time in the device's time zone, as [RFC 3339](https://www.rfc-editor.org/rfc/rfc3339) writes them, such as
    /// `2026-12-23T19:48:12-05:00`.
    var timestamp: String { timestamp(in: .autoupdatingCurrent) }

    func timestamp(in timeZone: TimeZone) -> String {
        formatted(Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: timeZone))
    }

    /// The day in the device's time zone, such as `2026-12-23`.
    var day: String { formatted(Date.ISO8601FormatStyle(timeZone: .autoupdatingCurrent).year().month().day()) }

    /// The date and time as they are said, for VoiceOver.
    var spoken: String { formatted(date: .long, time: .shortened) }
}
