// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Account
#if os(iOS)
import Contacts
#endif
import SwiftUI

/// The people to suggest when an address is typed: those in the accounts' mail, and in Contacts if that's allowed.
@MainActor
@Observable
final class AddressBook {
    init(_ people: [EmailAddress] = []) {
        self.people = people
    }

    /// Whether to offer to look in Contacts too.
    private(set) var canAskForContacts: Bool = false
    private var people: [EmailAddress] = []

    func load(_ accounts: [Account]) async {
        var people: [EmailAddress] = []
        for account in accounts {
            people += await MailCache.shared.correspondents(of: account)
        }
        self.people = people
        await loadContacts()
        // The best source is the mail that one sent, which may not have been opened here yet
        for account in accounts {
            guard let sent: Mailbox = await MailCache.shared.mailboxes(in: account.id).first(where: { $0.role == .sent }),
                await MailCache.shared.page(of: sent, in: account.id) == nil, let page: EmailPage = try? await account.page(of: sent)
            else { continue }
            await MailCache.shared.save(page, of: sent, in: account.id)
            self.people = await MailCache.shared.correspondents(of: account) + self.people
        }
    }

    func askForContacts() async {
        #if os(iOS)
        _ = try? await CNContactStore().requestAccess(for: .contacts)
        #endif
        await loadContacts()
    }

    /// The best matches for what was typed.
    func suggestions(for text: String, excluding used: [EmailAddress], limit: Int = 5) -> [EmailAddress] {
        let words: [Substring] = text.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return [] }
        var seen: Set<String> = Set(used.map { $0.value.lowercased() })
        var matches: [EmailAddress] = []
        for person in people where person.matches(words) && seen.insert(person.value.lowercased()).inserted {
            matches.append(person)
            if matches.count == limit { break }
        }
        return matches
    }

    private func loadContacts() async {
        #if os(iOS)
        let status: CNAuthorizationStatus = CNContactStore.authorizationStatus(for: .contacts)
        canAskForContacts = status == .notDetermined
        guard status == .authorized || status == .limited else { return }
        people += await Self.contacts()
        #endif
    }

    #if os(iOS)
    nonisolated private static func contacts() async -> [EmailAddress] {
        let keys: [CNKeyDescriptor] = [CNContactFormatter.descriptorForRequiredKeys(for: .fullName), CNContactEmailAddressesKey as CNKeyDescriptor]
        var addresses: [EmailAddress] = []
        try? CNContactStore().enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { contact, _ in
            let name: String? = CNContactFormatter.string(from: contact, style: .fullName)
            addresses += contact.emailAddresses.map { EmailAddress($0.value as String, label: name) }
        }
        return addresses
    }
    #endif
}

private extension EmailAddress {
    /// Whether each of the words starts a part of the name or the address.
    func matches(_ words: [Substring]) -> Bool {
        let parts: [Substring] = (label ?? "").split { !$0.isLetter && !$0.isNumber } + value.split { ".@-_+".contains($0) } + [value[...]]
        return words.allSatisfy { word in
            parts.contains { $0.range(of: word, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }
}
