// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

#if os(iOS)
import Foundation

/// Apple's token for this device. iOS says nothing at all while it can't reach Apple, and hands over the token once it can.
@MainActor
final class PushToken {
    enum Failure: Error {
        /// Nothing came yet. It still can.
        case waiting
    }

    /// - Parameter request: Asks iOS for the token, which answers with ``receive(_:)``.
    init(request: @escaping () -> Void) {
        self.request = request
    }

    /// Called when a token comes after nobody waited for it any longer.
    var arrivedLate: (() -> Void)?
    private(set) var value: String?

    private let request: () -> Void
    private var error: Error?
    private var isLate: Bool = false

    /// Asks for the token, and waits a while for it.
    func get(within duration: Duration = .seconds(20)) async throws -> String {
        error = nil  // From an earlier attempt
        isLate = false
        request()
        let end: ContinuousClock.Instant = .now + duration
        while value == nil, error == nil, .now < end {
            try? await Task.sleep(for: .milliseconds(100))
        }
        if let value { return value }
        if let error { throw error }
        isLate = true
        throw Failure.waiting
    }

    func receive(_ result: Result<String, Error>) {
        switch result {
        case .success(let token):
            value = token
            guard isLate else { return }
            isLate = false
            arrivedLate?()
        case .failure(let error): self.error = error
        }
    }

    func reset() {
        value = nil
        error = nil
        isLate = false
    }
}
#endif
