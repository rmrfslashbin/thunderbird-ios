// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import BoltUI
import Core
import SwiftUI

/// A row in the email list: sender and date over the subject.
struct EmailCellView: View {
    let email: Email

    @Environment(FeatureFlags.self) private var flags: FeatureFlags

    private var date: String? {
        (email.received ?? email.sent).map {
            SmartDateFormatter().dateFormatter(date: $0, isSmartDate: !flags.flagForKey(key: Flag.fullDate.rawValue))
        }
    }

    // MARK: View
    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(verbatim: email.senderName)
                    .lineLimit(1)
                    .font(.headline)
                Spacer()
                if let date {
                    Text(verbatim: date)
                        .lineLimit(1)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            subject
                .lineLimit(1)
                .font(.subheadline)
        }
        .padding(.leading, 20)
        .accessibilityElement(children: .combine)
    }

    private var subject: Text {
        guard let subject: String = email.subject, !subject.isEmpty else {
            return Text("no_subject").foregroundStyle(.secondary)
        }
        return Text(verbatim: subject)
    }
}

/// Extends `Email` with text for display.
extension Email {
    /// Who the email is from: their name, or their address if they gave none.
    var senderName: String {
        let addresses: [EmailAddress] = (from.isEmpty ? sender : from).flatMap(\.addresses)
        guard let first: EmailAddress = addresses.first else { return "" }
        guard let label: String = first.label, !label.isEmpty else { return first.value }
        return label
    }
}

#Preview("Email Cell") {
    @Previewable @State var flags: FeatureFlags = FeatureFlags(distribution: .current)

    EmailCellView(email: Email(from: [EmailAddress("ann@example.com", label: "Ann Example")], sent: Date(), subject: "Quarterly plan"))
        .environment(flags)
        .padding()
}
