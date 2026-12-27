// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Testing
@testable import Thunderbird

struct QuickActionsTests {
    //Expect: What was chosen comes back, with its empty slots.
    @Test func rawValue() {
        let chosen: QuickActions = QuickActions([.flag, nil, .move, nil])
        #expect(chosen.rawValue == "flag,,move,")
        #expect(QuickActions(rawValue: chosen.rawValue) == chosen)
        #expect(chosen.actions == [.flag, .move])
        // From a later version, which has more actions
        #expect(QuickActions(rawValue: "snooze,trash")?.slots == [nil, .trash])
    }

    //Expect: Never the same action twice.
    @Test func set() {
        var chosen: QuickActions = QuickActions([.archive, .trash])
        chosen.set(.trash, at: 0)
        #expect(chosen.slots == [.trash, .archive])
        chosen.set(.junk, at: 1)
        #expect(chosen.slots == [.trash, .junk])
        chosen.set(nil, at: 0)
        #expect(chosen.slots == [nil, .junk])
        chosen.set(.junk, at: 0)
        #expect(chosen.slots == [.junk, nil])
        chosen.set(.junk, at: 0)
        #expect(chosen.slots == [.junk, nil])
    }
}
