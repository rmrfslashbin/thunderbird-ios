// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import Account
import Foundation
import Testing

struct AccountExportTests {
    private let payload: String = """
        [1,[1,2],[0,"imap.example.com",993,3,1,"me@example.com","Home","s3cret"],
        [[[0,"smtp.example.com",587,2,1,"me@example.com",""],["shop@example.com","My Shop"],["me@example.com","Me"]]],
        [1,"pop.example.com",995,3,1,"old@example.com","",""],[[[0,"smtp.example.com",465,3,1,"",""],["old@example.com","Old"]]]]
        """

    //Expect: Read the servers, addresses and password, and leave out an account that uses POP3.
    @Test func payload_isRead() throws {
        let export: AccountExport = try #require(AccountExport(payload))
        #expect(export.part == 1)
        #expect(export.count == 2)
        #expect(export.accounts.count == 1)
        let item: AccountExport.Item = try #require(export.accounts.first)
        #expect(item.password == "s3cret")
        #expect(item.account.name == "Home")
        #expect(item.account.identities == [EmailAddress("me@example.com", label: "Me"), EmailAddress("shop@example.com", label: "My Shop")])
        #expect(item.account.sender?.value == "shop@example.com")
        let (imap, smtp): (Server, Server) = (try #require(item.account.server(.imap)), try #require(item.account.server(.smtp)))
        #expect((imap.hostname, imap.port, imap.connectionSecurity, imap.username) == ("imap.example.com", 993, .tls, "me@example.com"))
        #expect((smtp.hostname, smtp.port, smtp.connectionSecurity) == ("smtp.example.com", 587, .startTLS))
    }

    //Expect: Take optional values that are missing or null, and ignore ones that a later version adds.
    @Test func payload_withoutOptionalValues() throws {
        let item: AccountExport.Item = try #require(
            AccountExport(
                "[1,[1,1,9],[0,\"imap.example.com\",993,3,6,\"me@example.com\",null],[[[0,\"smtp.example.com\",465,3,6,\"\"],[\"me@example.com\",\"\",true]]]]"
            )?.accounts.first)
        #expect(item.password == nil)
        #expect(item.account.name == "me@example.com")
        #expect(item.account.authenticationType == .oauth2)
        #expect(item.account.identities == ["me@example.com"])
    }

    //Expect: Refuse other codes, and formats from the future.
    @Test(arguments: ["", "https://example.com", "{}", "[1]", "[2,[1,1],[],[]]", "[1,[2,1],[],[]]", "[1,[0,0],[],[]]", "[1,[\"a\",1],[],[]]"]) func other(_ payload: String) {
        #expect(AccountExport(payload) == nil)
    }

    //Expect: Leave out accounts with values that aren't known, instead of guessing.
    @Test(arguments: ["993,1,1", "993,3,3", "0,3,1", "\"993\",3,1"]) func unknownValues(_ values: String) throws {
        let export: AccountExport? = AccountExport("[1,[1,1],[0,\"imap.example.com\",\(values),\"me@example.com\"],[[[0,\"smtp.example.com\",465,3,1,\"\"],[\"me@example.com\",\"\"]]]]")
        #expect(try #require(export).accounts.isEmpty)
    }

    //Expect: Add addresses to an account that connects in another way, and keep its servers and its own names.
    @Test func addIdentities() throws {
        let imported: Account = try #require(AccountExport(payload)?.accounts.first?.account)
        let jmap: Server = Server(.jmap, authenticationType: .password, username: "ME@example.com", hostname: "jmap.example.com")
        var account: Account = Account(name: "Mine", identities: ["me@example.com", EmailAddress("Shop@example.com", label: "Kept")], servers: [jmap])
        #expect(account.isSame(as: imported))
        #expect(!Account("shop@example.com").isSame(as: imported))
        account.addIdentities(from: imported)
        #expect(account.identities == [EmailAddress("me@example.com", label: "Me"), EmailAddress("Shop@example.com", label: "Kept")])
        #expect(account.sender?.value == "Shop@example.com")
        #expect(account.servers == [jmap])
        #expect(account.name == "Mine")
    }
}
