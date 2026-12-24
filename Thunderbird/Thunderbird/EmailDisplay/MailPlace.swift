// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Account
import Foundation

/// Where a list's emails are: a mailbox of one account, or the inboxes of all.
struct MailPlace {
    let mailbox: Mailbox
    let accounts: [Account]

    init(_ mailbox: Mailbox, in accounts: [Account]) {
        self.mailbox = mailbox
        self.accounts = accounts
    }

    /// The account that an email belongs to.
    func account(of email: Email) -> Account? {
        guard let id: UUID = email.accountID else { return accounts.first }
        return accounts.first { $0.id == id }
    }

    /// The emails of each account, in the order of the accounts.
    func grouped(_ emails: [Email]) -> [(account: Account, emails: [Email])] {
        accounts.compactMap { account in
            let emails: [Email] = emails.filter { self.account(of: $0)?.id == account.id }
            return emails.isEmpty ? nil : (account, emails)
        }
    }

    /// The account that all of the emails belong to, if it's the same one.
    func commonAccount(of emails: [Email]) -> Account? {
        let groups: [(account: Account, emails: [Email])] = grouped(emails)
        return groups.count == 1 ? groups[0].account : nil
    }
}
