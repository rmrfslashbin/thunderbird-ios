// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import Account
import Foundation
import JMAP
import MIME
import Testing

struct InvitationTests {
    private static func event(_ changes: [String: Any] = [:], status: String = "needs-action") throws -> CalendarEvent {
        var object: [String: Any] = [
            "uid": "1@example.com", "title": "Tasting", "start": "2027-01-05T10:00:00", "duration": "PT1H30M", "timeZone": "America/New_York", "method": "request",
            "sequence": 1, "organizerCalendarAddress": "mailto:Bob@example.com", "locations": ["a": ["name": "Atlanta"]],
            "participants": [
                "x": ["name": "Bob", "calendarAddress": "mailto:bob@example.com"],
                "y": ["name": "Me", "calendarAddress": "mailto:Me@example.com", "participationStatus": status]
            ]
        ]
        object.merge(changes) { $1 }
        return try JSONDecoder().decode(CalendarEvent.self, from: JSONSerialization.data(withJSONObject: object))
    }

    //Expect: Offer only what makes sense.
    @Test func choice() throws {
        let me: [String] = ["me@example.com"]
        let event: CalendarEvent = try Self.event()
        #expect(Invitation.choice(event, stored: nil, addresses: me) == .answer(nil))
        #expect(Invitation.choice(event, stored: try Self.event(status: "accepted"), addresses: me) == .answer(.accepted))
        #expect(Invitation.choice(event, stored: try Self.event(["sequence": 2]), addresses: me) == .outdated)
        #expect(Invitation.choice(event, stored: try Self.event(["status": "cancelled"]), addresses: me) == .cancelled)
        #expect(Invitation.choice(try Self.event(["method": "cancel"]), stored: event, addresses: me) == .cancelled)
        #expect(Invitation.choice(try Self.event(["recurrenceId": "2027-01-05T10:00:00"]), stored: event, addresses: me) == .none)
        #expect(Invitation.choice(try Self.event(["method": "publish"]), stored: nil, addresses: me) == .add)
        #expect(Invitation.choice(try Self.event(["method": "publish"]), stored: event, addresses: me) == .added)
        #expect(Invitation.choice(event, stored: nil, addresses: ["bob@example.com"]) == .add)
        #expect(Invitation.choice(event, stored: nil, addresses: ["other@example.com"]) == .add)
    }

    //Expect: Read the time in the event's own time zone, also when the clocks change during it.
    @Test func dates() throws {
        let event: CalendarEvent = try Self.event()
        #expect(event.startDate == Date(timeIntervalSince1970: 1_799_161_200))
        #expect(event.endDate == Date(timeIntervalSince1970: 1_799_161_200 + 5400))
        let change: CalendarEvent = try Self.event(["start": "2027-03-13T12:00:00", "duration": "P1D"])
        #expect(try #require(change.endDate).timeIntervalSince(try #require(change.startDate)) == 23 * 3600)
        #expect(try Self.event(["start": "tomorrow"]).startDate == nil)
    }

    //Expect: Days without times start at midnight, wherever the device is.
    @Test func dates_allDay() throws {
        let event: CalendarEvent = try Self.event(["start": "2027-01-05T00:00:00", "duration": "P2D", "showWithoutTime": true, "timeZone": NSNull()])
        let calendar: Calendar = Calendar(identifier: .gregorian)
        #expect(calendar.dateComponents([.month, .day, .hour], from: try #require(event.startDate)) == DateComponents(month: 1, day: 5, hour: 0))
        #expect(calendar.dateComponents([.month, .day, .hour], from: try #require(event.endDate)) == DateComponents(month: 1, day: 7, hour: 0))
    }

    //Expect: List an event once, but never leave it out.
    @Test func files() throws {
        func files(_ last: String) throws -> [String?] {
            let source: String = "Content-Type: multipart/mixed; boundary=b\n\n--b\nContent-Type: text/calendar; method=REQUEST\n\nEVENT\n\(last)--b--\n"
            return try EmailBody(body: try MIME.Body(source)).files.map(\.filename)
        }
        #expect(try files("--b\nContent-Type: application/ics\nContent-Disposition: attachment; filename=invite.ics\n\nEVENT\n") == ["invite.ics"])
        #expect(try files("--b\nContent-Type: application/ics\nContent-Disposition: attachment; filename=invite.ics\n\nOTHER\n").count == 2)
        #expect(try files("").count == 1)
    }

    //Expect: Say who invites, and where.
    @Test func details() throws {
        let event: CalendarEvent = try Self.event()
        #expect(event.organizer?.name == "Bob")
        #expect(event.location == "Atlanta")
        #expect(!event.isRepeated)
        #expect(try Self.event(["recurrenceRule": ["frequency": "weekly"]]).isRepeated)
    }
}
