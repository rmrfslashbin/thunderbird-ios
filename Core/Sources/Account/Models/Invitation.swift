// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation

/// An event that came with an email.
public struct Invitation: Sendable {
    /// What can be done with it.
    public enum Choice: Equatable, Sendable {
        /// Say whether one takes part. It holds the answer that was given before.
        case answer(CalendarEvent.Answer?)
        /// Put it in the calendar. Nobody asks for an answer.
        case add
        /// It's in the calendar.
        case added
        /// Nothing, because it's cancelled.
        case cancelled
        /// Nothing, because it changed after the email was sent.
        case outdated
        /// Only look at it.
        case none
    }

    let parsed: ParsedEvent
    let stored: CalendarEvent?
    /// What can be done with it now.
    public let choice: Choice

    /// The event as the email describes it.
    public var event: CalendarEvent { parsed.event }

    /// - Parameters:
    ///   - stored: The event in the person's calendar.
    ///   - addresses: The person's own addresses.
    init(_ parsed: ParsedEvent, stored: CalendarEvent?, addresses: [String]) {
        self.parsed = parsed
        self.stored = stored
        choice = Self.choice(parsed.event, stored: stored, addresses: addresses)
    }

    static func choice(_ event: CalendarEvent, stored: CalendarEvent?, addresses: [String]) -> Choice {
        if event.isCancelled || stored?.isCancelled == true { return .cancelled }
        if let stored, (stored.sequence ?? 0) > (event.sequence ?? 0) { return .outdated }
        if event.isOccurrence { return .none }  // An answer would be for all of them
        guard event.method == "request" else { return stored == nil ? .add : .added }
        guard let participant: CalendarEvent.Participant = (stored ?? event).participant(addresses)?.value else { return stored == nil ? .add : .added }
        return .answer(participant.participationStatus.flatMap { CalendarEvent.Answer(rawValue: $0) })
    }
}

extension CalendarEvent {
    func participant(_ addresses: [String]) -> (key: String, value: Participant)? {
        let addresses: Set<String> = Set(addresses.map { $0.lowercased() })
        // One's own invitation has nobody to answer to
        guard let organizer: String = organizer?.address, !addresses.contains(organizer) else { return nil }
        return participants?.sorted { $0.key < $1.key }.first { $0.value.address.map { addresses.contains($0) } == true }
    }
}

/// Invitations. The mail server has to have the person's calendar too, and only JMAP can ask it.
extension Account {
    private var addresses: [String] { identities.map(\.value) }

    /// The event that came with an email.
    ///
    /// - Returns: `nil` if there is none, there are several, or the server has no calendars.
    public func invitation(in email: Email) async throws -> Invitation? {
        guard emailProtocol == .jmap, email.body?.attachments.contains(where: \.isCalendar) == true else { return nil }
        return try await withJMAP { client in
            let events: [ParsedEvent] = try await client.parsedEvents(inEmail: email.serverID)
            guard events.count == 1, let parsed: ParsedEvent = events.first, [nil, "publish", "request", "cancel"].contains(parsed.event.method) else {
                return nil
            }
            return Invitation(parsed, stored: try await client.event(uid: parsed.event.uid), addresses: self.addresses)
        }
    }

    /// Puts an event in the calendar.
    public func add(_ invitation: Invitation) async throws -> Invitation {
        try await withJMAP { client in
            if try await client.event(uid: invitation.event.uid) == nil { try await client.add(invitation.parsed) }
            return Invitation(invitation.parsed, stored: try await client.event(uid: invitation.event.uid), addresses: self.addresses)
        }
    }

    /// Answers an invitation. The answer is kept in the calendar, and the organizer is told.
    ///
    /// - Returns: The invitation as it is now. If it changed in the meantime, the answer isn't given.
    public func answer(_ answer: CalendarEvent.Answer, to invitation: Invitation) async throws -> Invitation {
        try await withJMAP { client in
            func current() async throws -> Invitation {
                Invitation(invitation.parsed, stored: try await client.event(uid: invitation.event.uid), addresses: self.addresses)
            }
            let now: Invitation = try await current()
            guard case .answer = now.choice else { return now }
            guard let key: String = (now.stored ?? now.event).participant(self.addresses)?.key else { throw AccountError.jmap(.set(.notFound)) }
            if let id: String = now.stored?.id {
                try await client.answer(answer, to: id, as: key)
            } else {
                try await client.add(now.parsed, answer: (answer, key))  // Not every server does that when the email comes
            }
            return try await current()
        }
    }
}

extension EmailAttachment {
    /// Whether it holds calendar events.
    public var isCalendar: Bool {
        ["text/calendar", "application/ics"].contains("\(contentType)".components(separatedBy: ";")[0].trimmingCharacters(in: .whitespaces).lowercased())
    }
}
