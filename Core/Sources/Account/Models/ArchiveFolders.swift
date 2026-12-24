// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation

/// Where archived emails go: the same choices as in Thunderbird on a computer, with the same folder names.
public enum ArchiveFolders: String, CaseIterable, Codable, Identifiable, Sendable {
    /// All in the archive mailbox itself.
    case single
    /// In a folder for each year, such as "Archives/2026".
    case yearly
    /// In a folder for each month, such as "Archives/2026/2026-12".
    case monthly

    // MARK: Identifiable
    public var id: String { rawValue }

    /// The folders inside the archive mailbox that an email from this date belongs in, outermost first.
    func path(for date: Date, timeZone: TimeZone = .current) -> [String] {
        var calendar: Calendar = Calendar(identifier: .gregorian)  // Whatever calendar the device shows
        calendar.timeZone = timeZone
        let components: DateComponents = calendar.dateComponents([.year, .month], from: date)
        let year: String = String(format: "%04d", components.year ?? 0)
        switch self {
        case .single: return []
        case .yearly: return [year]
        case .monthly: return [year, String(format: "%@-%02d", year, components.month ?? 0)]
        }
    }

    /// The choice that the folders in an archive mailbox were made with.
    init(matching archive: Mailbox, in mailboxes: [Mailbox]) {
        let years: [Mailbox] = mailboxes.children(of: archive).filter { $0.lastName.wholeMatch(of: /\d{4}/) != nil }
        if years.contains(where: { year in mailboxes.children(of: year).contains { $0.lastName.wholeMatch(of: /\d{4}-\d{2}/) != nil } }) {
            self = .monthly
        } else {
            self = years.isEmpty ? .single : .yearly
        }
    }
}

extension Mailbox {
    /// The name without those of the mailboxes that hold it.
    var lastName: String {
        guard let pathSeparator, let last: Substring = name.split(separator: pathSeparator).last else { return name }
        return String(last)
    }

    /// The folder's own name, as people see it.
    public var ownName: String { lastName }

    /// Whether emails in it are archived already: it's the archive, or a folder in it for a year or a month.
    public var isArchive: Bool {
        if role == .archive { return true }
        if role == nil, parentID == nil, ["archive", "archives"].contains(name.lowercased()) { return true }  // Not every server marks it
        guard parentID != nil || lastName != name && name.lowercased().contains("archive") else { return false }
        return lastName.wholeMatch(of: /\d{4}(-\d{2})?/) != nil
    }

    /// Whether both are the same mailbox on the server.
    func isSame(as other: Self) -> Bool { name == other.name && parentID == other.parentID }
}

extension [Mailbox] {
    /// The mailboxes directly inside another.
    func children(of parent: Mailbox) -> [Mailbox] {
        filter { mailbox in
            if let parentID: String = mailbox.parentID { return parentID == parent.id }
            guard let separator: Character = mailbox.pathSeparator else { return false }
            return mailbox.name == "\(parent.name)\(separator)\(mailbox.lastName)"
        }
    }
}
