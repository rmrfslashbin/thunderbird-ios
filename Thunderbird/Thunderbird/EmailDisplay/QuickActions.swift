// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI

/// Something that can be done with an email in one tap or swipe.
enum QuickAction: String, CaseIterable, Identifiable {
    case archive, trash, move, junk, read, flag, related

    /// Those that this platform has.
    static var available: [Self] {
        #if os(iOS)
        allCases
        #else
        allCases.filter { $0 != .related }
        #endif
    }

    var title: LocalizedStringKey {
        switch self {
        case .archive: "archive_button"
        case .trash: "trash_button"
        case .move: "move_button"
        case .junk: "junk_button"
        case .read: "quick_action_read"
        case .flag: "flag_button"
        case .related: "related_button"
        }
    }

    var systemImage: String {
        switch self {
        case .archive: "archivebox"
        case .trash: "trash"
        case .move: "folder"
        case .junk: "xmark.bin"
        case .read: "envelope.open"
        case .flag: "flag"
        case .related: "text.magnifyingglass"
        }
    }

    /// Its color behind a swiped email.
    var tint: Color {
        switch self {
        case .archive, .related: .indigo
        case .trash: .red
        case .move: .teal
        case .junk: .brown
        case .read: .blue
        case .flag: .orange
        }
    }

    // MARK: Identifiable
    var id: String { rawValue }
}

/// The quick actions that someone chose for a place, in order. A slot can be empty.
struct QuickActions: Equatable, RawRepresentable {
    /// Below an open email.
    static let message: Self = Self([.archive, .trash, .move, available(.related)])
    /// When an email in the list is swiped away from its leading edge. A long swipe does the first.
    static let leading: Self = Self([.read, .flag])
    /// The same from the trailing edge.
    static let trailing: Self = Self([.archive, .trash])

    static let messageKey: String = "quickActionsMessage"
    static let leadingKey: String = "quickActionsLeading"
    static let trailingKey: String = "quickActionsTrailing"

    private static func available(_ action: QuickAction) -> QuickAction? { QuickAction.available.contains(action) ? action : nil }

    init(_ slots: [QuickAction?]) {
        self.slots = slots
    }

    private(set) var slots: [QuickAction?]

    var actions: [QuickAction] { slots.compactMap { $0 } }

    /// Puts an action into a slot. If another slot has it, the two change places, so that none is there twice.
    mutating func set(_ action: QuickAction?, at index: Int) {
        if let action, let other: Int = slots.firstIndex(of: action) { slots[other] = slots[index] }
        slots[index] = action
    }

    // MARK: RawRepresentable
    init?(rawValue: String) {
        slots = rawValue.split(separator: ",", omittingEmptySubsequences: false).map { QuickAction(rawValue: String($0)).flatMap(Self.available) }
    }

    var rawValue: String { slots.map { $0?.rawValue ?? "" }.joined(separator: ",") }
}

/// Chooses the ``QuickActions``.
struct QuickActionsView: View {
    @AppStorage(QuickActions.messageKey) private var message: QuickActions = .message
    @AppStorage(QuickActions.leadingKey) private var leading: QuickActions = .leading
    @AppStorage(QuickActions.trailingKey) private var trailing: QuickActions = .trailing

    private var isDefault: Bool { message == .message && leading == .leading && trailing == .trailing }

    @ViewBuilder private func pickers(_ actions: Binding<QuickActions>, _ choices: [QuickAction]) -> some View {
        ForEach(actions.wrappedValue.slots.indices, id: \.self) { index in
            Picker(selection: Binding(get: { actions.wrappedValue.slots[index] }, set: { actions.wrappedValue.set($0, at: index) })) {
                Text("quick_action_none").tag(QuickAction?.none)
                ForEach(choices) { Label($0.title, systemImage: $0.systemImage).tag(QuickAction?.some($0)) }
            } label: {
                Text("quick_action_slot \(index + 1)")
            }
        }
    }

    // MARK: View
    var body: some View {
        let swipes: [QuickAction] = QuickAction.available.filter { $0 != .related }
        Form {
            Section {
                pickers($message, QuickAction.available)
            } header: {
                Text("quick_actions_message")
            } footer: {
                Text("quick_actions_message_footer")
            }
            Section("quick_actions_leading") { pickers($leading, swipes) }
            Section {
                pickers($trailing, swipes)
            } header: {
                Text("quick_actions_trailing")
            } footer: {
                Text("quick_actions_swipe_footer")
            }
            Section {
                Button("quick_actions_reset") {
                    message = .message
                    leading = .leading
                    trailing = .trailing
                }
                .disabled(isDefault)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("quick_actions_title")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

#Preview("Quick Actions View") {
    NavigationStack { QuickActionsView() }
}
