// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import Account
import Foundation
import Testing

struct ArchiveFoldersTests {
    //Expect: Name the folders as Thunderbird on a computer does, by the date where the reader is.
    @Test func path() {
        let date: Date = Date(timeIntervalSince1970: 1_798_776_000)  // 2027-01-01T04:00:00Z
        let newYork: TimeZone = TimeZone(identifier: "America/New_York")!
        #expect(ArchiveFolders.single.path(for: date, timeZone: newYork) == [])
        #expect(ArchiveFolders.yearly.path(for: date, timeZone: newYork) == ["2026"])
        #expect(ArchiveFolders.monthly.path(for: date, timeZone: newYork) == ["2026", "2026-12"])
        #expect(ArchiveFolders.monthly.path(for: date, timeZone: .gmt) == ["2027", "2027-01"])
    }

    //Expect: Go on with the kind of folders that are there, and ignore others.
    @Test func matching() {
        func folders(_ names: String...) -> ArchiveFolders {
            let mailboxes: [Mailbox] = (["Archives"] + names).map { Mailbox($0, pathSeparator: "/") }
            return ArchiveFolders(matching: mailboxes[0], in: mailboxes)
        }
        #expect(folders() == .single)
        #expect(folders("Archives/Taxes", "Other/2026", "2026/2026-12") == .single)
        #expect(folders("Archives/2025", "Archives/2026") == .yearly)
        #expect(folders("Archives/2025", "Archives/2025/2025-03") == .monthly)
    }

    //Expect: Find the folders by their parent.
    //Case: When they come from JMAP, where names have no path.
    @Test func matching_jmap() {
        let archive: Mailbox = Mailbox("Archives", role: .archive, id: "a")
        let year: Mailbox = Mailbox("2025", parentID: "a", id: "b")
        #expect(ArchiveFolders(matching: archive, in: [archive, year, Mailbox("2025-03", parentID: "b", id: "c")]) == .monthly)
        #expect(ArchiveFolders(matching: archive, in: [archive, year, Mailbox("2025-03", parentID: "x", id: "c")]) == .yearly)
    }

    //Expect: Know what is archived already.
    @Test func isArchive() {
        #expect(Mailbox("Archives", role: .archive).isArchive)
        #expect(Mailbox("Archives").isArchive)
        #expect(!Mailbox("Archives", parentID: "a").isArchive)
        #expect(Mailbox("Archives/2026/2026-12", pathSeparator: "/").isArchive)
        #expect(Mailbox("2026", parentID: "a").isArchive)
        #expect(!Mailbox("2026", pathSeparator: "/").isArchive)
        #expect(!Mailbox("Work/2026", pathSeparator: "/").isArchive)
        #expect(!Mailbox("Archives/Taxes", pathSeparator: "/").isArchive)
        #expect(!Mailbox("INBOX", role: .inbox).isArchive)
    }

    //Expect: Read an account that was saved before the setting existed.
    @Test func account_withoutSetting() throws {
        var object: [String: Any] = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(Account("me@example.com"))) as? [String: Any])
        object["archiveFolders"] = nil
        let account: Account = try JSONDecoder().decode(Account.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(account.archiveFolders == nil)
        #expect(account.name == "me@example.com")
    }
}
