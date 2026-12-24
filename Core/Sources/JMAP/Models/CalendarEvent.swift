// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation

/// An event in a calendar, or in a file that came with an email. It has the parts of
/// [JSCalendar](https://www.rfc-editor.org/info/rfc8984) that an invitation needs.
public struct CalendarEvent: Decodable, Equatable, Sendable {
    /// Whether someone takes part.
    public enum Answer: String, CaseIterable, Sendable {
        case accepted, tentative, declined
    }

    public struct Participant: Decodable, Equatable, Sendable {
        public let name: String?
        public let calendarAddress: String?
        public let participationStatus: String?

        /// The email address, in lowercase.
        public var address: String? {
            guard let calendarAddress: String = calendarAddress?.lowercased(), calendarAddress.hasPrefix("mailto:") else { return nil }
            return String(calendarAddress.dropFirst(7))
        }
    }

    struct Location: Decodable, Equatable, Sendable {
        let name: String?
    }

    struct Ignored: Decodable, Equatable, Sendable {}

    /// What the server knows it by; `nil` if it's only in a file.
    public let id: String?
    public let uid: String
    public let title: String?
    public let sequence: Int?
    /// Why it was sent, such as `request` or `cancel`.
    public let method: String?
    let start: String?
    let duration: String?
    let timeZone: String?
    let showWithoutTime: Bool?
    let status: String?
    let organizerCalendarAddress: String?
    let locations: [String: Location]?
    public let participants: [String: Participant]?
    let recurrenceId: String?
    let recurrenceRule: Ignored?
    let recurrenceRules: [Ignored]?

    public var isCancelled: Bool { status == "cancelled" || method == "cancel" }
    /// Whether it has days, but no times.
    public var isAllDay: Bool { showWithoutTime == true }
    public var isRepeated: Bool { recurrenceRule != nil || recurrenceRules?.isEmpty == false }
    /// Whether it's only one of the times of an event that repeats.
    public var isOccurrence: Bool { recurrenceId != nil }

    public var location: String? {
        let names: [String] = (locations ?? [:]).sorted { $0.key < $1.key }.compactMap(\.value.name).filter { !$0.isEmpty }
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    /// Who invites.
    public var organizer: Participant? {
        guard let organizerCalendarAddress else { return nil }
        return participants?.values.first { $0.calendarAddress?.lowercased() == organizerCalendarAddress.lowercased() }
            ?? Participant(name: nil, calendarAddress: organizerCalendarAddress, participationStatus: nil)
    }

    private var calendar: Calendar {
        var calendar: Calendar = Calendar(identifier: .gregorian)
        // Without one, an event is at the same time of day wherever one is
        calendar.timeZone = isAllDay ? .current : timeZone.flatMap { TimeZone(identifier: $0) } ?? .current
        return calendar
    }

    public var startDate: Date? {
        guard let match = start?.wholeMatch(of: /(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)(?:\.\d+)?/)?.output else { return nil }
        return calendar.date(
            from: DateComponents(year: Int(match.1), month: Int(match.2), day: Int(match.3), hour: Int(match.4), minute: Int(match.5), second: Int(match.6)))
    }

    /// When it's over. For an event without times, this is the start of the day after it.
    public var endDate: Date? {
        guard let startDate else { return nil }
        guard let match = (duration ?? "").wholeMatch(of: /P(?:(\d+)W)?(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)(?:\.\d+)?S)?)?/)?.output else {
            return isAllDay ? calendar.date(byAdding: .day, value: 1, to: startDate) : startDate
        }
        func number(_ part: Substring?) -> Int { part.flatMap { Int($0) } ?? 0 }
        guard let days: Date = calendar.date(byAdding: .day, value: number(match.1) * 7 + number(match.2), to: startDate) else { return startDate }
        return days.addingTimeInterval(TimeInterval(number(match.3) * 3600 + number(match.4) * 60 + number(match.5)))
    }
}

/// An event from a file, with all that the file says about it.
public struct ParsedEvent: Sendable {
    public let event: CalendarEvent
    let source: Data
}

/// Any call of a `CalendarEvent` method, or of one that they need.
private struct CalendarMethod: Method {
    let method: String
    let accountID: String
    let arguments: [String: Any]

    // MARK: Method
    static let name: String = "CalendarEvent"
    let id: UUID = UUID()
    var using: [Capability.Key] { [.core, .mail, .calendars, .calendarsParse] }
    var object: [Any] { [method, arguments.merging(["accountId": accountID]) { $1 }, id.uuidString] }
}

/// Calendar events, as [JMAP for Calendars](https://datatracker.ietf.org/doc/draft-ietf-jmap-calendars/) describes them.
extension JMAPClient {
    private var calendarAccountID: String? {
        get async throws {
            let session: Session = try await currentSession
            guard session.capability(for: .calendarsParse) != nil else { return nil }
            return session.primaryAccounts[.calendars]
        }
    }

    /// The events in the calendar files that came with an email. There are none if the server has no calendars.
    public func parsedEvents(inEmail id: String) async throws -> [ParsedEvent] {
        guard try await calendarAccountID != nil else { return [] }
        let accountID: String = try await currentSession.mailAccountID
        let emails: MethodGetResponse = try await perform([
            CalendarMethod(
                method: "Email/get", accountID: accountID,
                arguments: ["ids": [id], "properties": ["id", "attachments", "textBody"], "bodyProperties": ["blobId", "type"]])
        ])
        let parts: [EmailParts.Part] = try emails.decode([EmailParts].self).flatMap { ($0.textBody ?? []) + ($0.attachments ?? []) }
        // Most invitations have the same event twice, for apps that only look for one of the two
        guard let blobID: String = ["text/calendar", "application/ics"].lazy.compactMap({ type in parts.first { $0.type?.lowercased() == type }?.blobId }).first else {
            return []
        }
        let response: MethodParseResponse = try await perform([
            CalendarMethod(method: "CalendarEvent/parse", accountID: accountID, arguments: ["blobIds": [blobID]])
        ])
        let events: [Any] = response.parsed[blobID] as? [Any] ?? []
        return try events.map { event in
            let source: Data = try JSONSerialization.data(withJSONObject: event)
            return ParsedEvent(event: try JSONDecoder().decode(CalendarEvent.self, from: source), source: source)
        }
    }

    private struct EmailParts: Decodable {
        struct Part: Decodable {
            let blobId, type: String?
        }

        let attachments, textBody: [Part]?
    }

    /// The event in one of the person's calendars.
    public func event(uid: String) async throws -> CalendarEvent? {
        guard let accountID: String = try await calendarAccountID else { return nil }
        let query: CalendarMethod = CalendarMethod(method: "CalendarEvent/query", accountID: accountID, arguments: ["filter": ["uid": uid]])
        let response: MethodGetResponse = try await perform([
            query,
            CalendarMethod(
                method: "CalendarEvent/get", accountID: accountID,
                arguments: ["#ids": ["resultOf": query.id.uuidString, "name": query.method, "path": "/ids"]])
        ])
        return try response.decode([CalendarEvent].self).first { !$0.isOccurrence }
    }

    /// Adds an event to the person's usual calendar.
    ///
    /// - Parameter answer: Whether a participant takes part. The server tells the organizer; without it, nobody is told.
    ///   It has to be given here, as Stalwart doesn't tell the organizer about an answer to an event that was added before.
    public func add(_ event: ParsedEvent, answer: (value: CalendarEvent.Answer, participantID: String)? = nil) async throws {
        guard let accountID: String = try await calendarAccountID else { throw JMAPError.set(.forbidden) }
        let response: MethodGetResponse = try await perform([CalendarMethod(method: "Calendar/get", accountID: accountID, arguments: [:])])
        let calendars: [PersonalCalendar] = try response.decode([PersonalCalendar].self)
        guard let calendar: PersonalCalendar = calendars.first(where: { $0.isDefault == true }) ?? calendars.first,
            var object: [String: Any] = try JSONSerialization.jsonObject(with: event.source) as? [String: Any]
        else { throw JMAPError.set(.notFound) }
        for name in ["id", "baseEventId", "isDraft", "isOrigin", "method", "iCalendar", "calendarIds"] { object[name] = nil }
        object = object.filter { !($0.value is NSNull) }
        object["calendarIds"] = [calendar.id: true]
        if let answer {
            guard var participants: [String: Any] = object["participants"] as? [String: Any], var participant: [String: Any] = participants[answer.participantID] as? [String: Any]
            else { throw JMAPError.set(.notFound) }
            participant["participationStatus"] = answer.value.rawValue
            participants[answer.participantID] = participant
            object["participants"] = participants
        }
        _ = try await set([
            CalendarMethod(method: "CalendarEvent/set", accountID: accountID, arguments: ["create": ["event": object], "sendSchedulingMessages": answer != nil])
        ])
    }

    private struct PersonalCalendar: Decodable {
        let id: String
        let isDefault: Bool?
    }

    /// Sets whether a participant takes part. The server tells the organizer.
    public func answer(_ answer: CalendarEvent.Answer, to id: String, as participantID: String) async throws {
        guard let accountID: String = try await calendarAccountID else { throw JMAPError.set(.forbidden) }
        let key: String = participantID.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1")
        _ = try await set([
            CalendarMethod(
                method: "CalendarEvent/set", accountID: accountID,
                arguments: ["update": [id: ["participants/\(key)/participationStatus": answer.rawValue]], "sendSchedulingMessages": true])
        ])
    }
}
