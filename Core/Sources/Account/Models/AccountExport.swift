// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import EmailAddress
import Foundation

/// One of the QR codes that Thunderbird on a computer shows for "Export for Mobile".
///
/// The format: https://github.com/thunderbird/thunderbird-android/blob/main/feature/migration/qrcode/qr-code-format.md
public struct AccountExport: Equatable, Sendable {
    /// An account from the computer.
    public struct Item: Equatable, Sendable {
        public let account: Account
        /// Its password; `nil` if the export was made without passwords.
        public let password: String?
    }

    /// Which of the codes this is, from 1.
    public let part: Int
    /// How many codes there are.
    public let count: Int
    /// The accounts in this code, without those that can't be used here, such as POP3 accounts.
    public let accounts: [Item]

    /// - Parameter payload: The text in the QR code.
    /// - Returns: `nil` if it's something else, or a newer format.
    public init?(_ payload: String) {
        guard let root: [Any] = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [Any], root.count >= 4,
            root[0] as? Int == 1, let sequence: [Any] = root[1] as? [Any], sequence.count >= 2,
            let part: Int = sequence[0] as? Int, let count: Int = sequence[1] as? Int, (1...max(count, 1)).contains(part)
        else { return nil }
        self.part = part
        self.count = count
        accounts = stride(from: 2, to: root.count - 1, by: 2).compactMap { Item(incoming: root[$0], outgoing: root[$0 + 1]) }
    }
}

private extension AccountExport.Item {
    init?(incoming: Any, outgoing: Any) {
        guard let incoming: [Any] = incoming as? [Any], let server: Server = Server(.imap, incoming), let groups: [[Any]] = outgoing as? [[Any]] else { return nil }
        // More than one outgoing server is possible, but only one is used here
        let usable: [(server: Server, identities: [EmailAddress])] = groups.compactMap { group in
            guard let values: [Any] = group.first as? [Any], let server: Server = Server(.smtp, values) else { return nil }
            let identities: [EmailAddress] = group.dropFirst().compactMap { identity in
                guard let identity: [Any] = identity as? [Any], let address: String = identity.first as? String, address.isEmailAddress else { return nil }
                return EmailAddress(address, label: identity.dropFirst().first as? String)
            }
            return identities.isEmpty ? nil : (server, identities)
        }
        guard let first: (server: Server, identities: [EmailAddress]) = usable.first else { return nil }
        var identities: [EmailAddress] = usable.flatMap(\.identities)
        let sender: EmailAddress = identities[0]
        if let index: Int = identities.firstIndex(where: { $0.value.lowercased() == server.username.lowercased() }) {
            identities.insert(identities.remove(at: index), at: 0)  // An account signs in with its first address
        }
        let name: String = incoming.string(at: 6) ?? sender.value
        var account: Account = Account(name: name, identities: identities, servers: [server, first.server])
        account.set(sender, replacing: sender.value, isDefault: true)
        self.init(account: account, password: incoming.string(at: 7))
    }
}

private extension Server {
    /// Reads the protocol, name, port, security, authentication and user name, which are the same for both kinds of server.
    init?(_ serverProtocol: ServerProtocol, _ values: [Any]) {
        guard values.count >= 6, values[0] as? Int == 0, let hostname: String = values.string(at: 1), let port: Int = values[2] as? Int,
            (1...65535).contains(port), let security: Int = values[3] as? Int, let authentication: Int = values[4] as? Int
        else { return nil }
        let connectionSecurity: ConnectionSecurity
        switch security {
        case 0: connectionSecurity = .none
        case 2: connectionSecurity = .startTLS
        case 3: connectionSecurity = .tls
        default: return nil
        }
        let authenticationType: AuthenticationType
        switch authentication {
        case 1, 2: authenticationType = .password
        case 6: authenticationType = .oauth2
        default: return nil
        }
        self.init(
            serverProtocol, connectionSecurity: connectionSecurity, authenticationType: authenticationType, username: values.string(at: 5) ?? "",
            hostname: hostname, port: port)
    }
}

private extension [Any] {
    /// The text at an index; `nil` if there is none, or it's empty.
    func string(at index: Int) -> String? {
        guard indices.contains(index), let string: String = self[index] as? String, !string.isEmpty else { return nil }
        return string
    }
}

extension Account {
    /// Whether both are for the same mailbox, however each one connects to it.
    public func isSame(as other: Self) -> Bool {
        func names(_ account: Self) -> Set<String> {
            Set((account.servers.filter { $0.serverProtocol != .smtp }.map(\.username) + [account.emailAddress?.value ?? ""]).filter { $0.contains("@") }.map { $0.lowercased() })
        }
        return !names(self).isDisjoint(with: names(other))
    }

    /// Adds the addresses to send from that only the other account has, takes over names that are missing here, and uses the
    /// other's default. The servers and how to sign in stay as they are.
    public mutating func addIdentities(from other: Self) {
        for identity in other.identities {
            let current: EmailAddress? = self.identity(identity.value)
            guard current == nil || current?.label?.isEmpty != false else { continue }
            set(EmailAddress(current?.value ?? identity.value, label: identity.label), replacing: current?.value, isDefault: false)
        }
        if let sender: EmailAddress = other.sender.flatMap({ identity($0.value) }) {
            set(sender, replacing: sender.value, isDefault: true)
        }
    }
}
