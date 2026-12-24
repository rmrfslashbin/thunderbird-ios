// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Network
import Observation

/// Whether the device has a connection.
@MainActor
@Observable
final class Connection {
    static let shared: Connection = Connection()

    private(set) var isConnected: Bool = true
    /// Whether data costs nothing extra: not cellular, a personal hotspot or Low Data Mode.
    private(set) var isUnmetered: Bool = false

    private let monitor: NWPathMonitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { path in
            let isConnected: Bool = path.status == .satisfied
            let isUnmetered: Bool = isConnected && !path.isExpensive && !path.isConstrained
            Task { @MainActor in
                Connection.shared.isConnected = isConnected
                Connection.shared.isUnmetered = isUnmetered
            }
        }
        monitor.start(queue: .main)
    }
}
