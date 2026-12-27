// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import BoltUI
import Core
import SwiftUI

/// A row in the email list: sender, date, subject and a short preview, with marks for unread, flagged and attachments.
struct EmailCellView: View {
    let email: Email
    /// Room to leave at the end of the lines below the first.
    var inset: CGFloat = 0.0
    /// Where it was found, if that isn't clear.
    var folder: String?

    @ScaledMetric(relativeTo: .headline) private var dotSize: CGFloat = 10.0

    @Environment(\.backgroundProminence) private var prominence: BackgroundProminence
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize: DynamicTypeSize

    // Next to each other, or below each other when the text is very large
    private var senderAndDate: AnyLayout {
        dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
    }

    // MARK: View
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10.0) {
            Circle()
                .fill(email.isUnread ? AnyShapeStyle.mark(on: prominence) : AnyShapeStyle(.clear))
                .frame(width: dotSize, height: dotSize)
                .accessibilityLabel("unread_label")
                .accessibilityHidden(!email.isUnread)
            VStack(alignment: .leading, spacing: 2.0) {
                senderAndDate {
                    Text(verbatim: email.senderName)
                        .font(.body.weight(email.isUnread ? .semibold : .regular))
                        .lineLimit(1)
                    if !dynamicTypeSize.isAccessibilitySize {
                        Spacer(minLength: 0.0)
                    }
                    if let date: Date = email.received ?? email.sent {
                        Text(verbatim: date.timestamp)
                            .accessibilityLabel(date.spoken)
                            .font(.caption)
                            .monospacedDigit()
                            .minimumScaleFactor(0.6)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .layoutPriority(1.0)
                    }
                }
                HStack(alignment: .firstTextBaseline) {
                    subject
                        .font(.subheadline.weight(email.isUnread ? .semibold : .regular))
                        .lineLimit(1)
                    Spacer()
                    if email.hasAttachments {
                        Image(systemName: "paperclip")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("attachments_label")
                    }
                    if email.hasFlag(.flagged) {
                        Image(systemName: "flag.fill")
                            .foregroundStyle(.orange)
                            .accessibilityLabel("flagged_label")
                    }
                }
                .font(.footnote)
                .padding(.trailing, inset)
                if let preview: String = email.previewText {
                    Text(verbatim: preview)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(.trailing, inset)
                }
                if let folder {
                    HStack(spacing: 4.0) {
                        Image(systemName: "folder")
                            .accessibilityHidden(true)
                        Text(verbatim: folder)
                            .truncationMode(.head)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.top, 2.0)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var subject: Text {
        guard let subject: String = email.subject, !subject.isEmpty else {
            return Text("no_subject").foregroundStyle(.secondary)
        }
        return Text(verbatim: subject)
    }
}

extension AnyShapeStyle {
    /// The app's color, or that of the text on a selected row, which can have the app's color itself.
    static func mark(on prominence: BackgroundProminence) -> Self {
        prominence == .increased ? Self(.primary) : Self(.tint)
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

    var isUnread: Bool { !hasFlag(.seen) }

    /// The preview on one line, or `nil` if there is nothing to show.
    var previewText: String? {
        let words: [Substring] = (preview ?? "").split(whereSeparator: \.isWhitespace)
        return words.isEmpty ? nil : words.joined(separator: " ")
    }
}

#Preview("Email Cell") {
    EmailCellView(email: Email(from: [EmailAddress("ann@example.com", label: "Ann Example")], sent: Date(), subject: "Quarterly plan", flags: [.flagged], hasAttachments: true, preview: "The draft is attached. Comments by Friday, please."))
        .padding()
}
