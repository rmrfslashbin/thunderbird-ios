// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI

/// Recipients, one after another, and room to type the next. A comma, a space or return finishes an address.
struct AddressField: View {
    init(
        _ title: LocalizedStringKey, field: ComposeView.Field, addresses: Binding<[EmailAddress]>, typed: Binding<String?>,
        focus: FocusState<ComposeView.Field?>.Binding, book: AddressBook
    ) {
        self.title = title
        self.field = field
        self.focus = focus
        self.book = book
        _addresses = addresses
        _typed = typed
    }

    @Binding private var addresses: [EmailAddress]
    @Binding private var typed: String?
    private let title: LocalizedStringKey
    private let field: ComposeView.Field
    private let focus: FocusState<ComposeView.Field?>.Binding
    private let book: AddressBook

    private var isTyping: Bool { focus.wrappedValue == field && typed?.trimmingCharacters(in: .whitespaces).isEmpty == false }

    private var suggestions: [EmailAddress] { isTyping ? book.suggestions(for: typed ?? "", excluding: addresses) : [] }

    private func choose(_ address: EmailAddress) {
        addresses.append(address)
        typed = nil
    }

    private func add() {
        addresses += EmailAddress.list(typed ?? "")
        typed = nil
    }

    // Back to text, to correct it
    private func edit(_ index: Int) {
        let address: EmailAddress = addresses.remove(at: index)
        add()
        typed = "\(address)"
        focus.wrappedValue = field
    }

    private func addFinished(_ text: String) {
        let isFinished: Bool = text.contains("@") && text.last.map { ",;\n ".contains($0) } == true
        // "Ann Lee <ann@" can still go on after a space, but not after its closing bracket
        guard isFinished, text.last != " " || !text.contains("<") || text.contains(">"), EmailAddress.list(text).allSatisfy(\.canReceive) else { return }
        add()
    }

    // MARK: View
    var body: some View {
        VStack(alignment: .leading, spacing: 0.0) {
            entry
            ForEach(suggestions, id: \.value) { address in
                Button {
                    choose(address)
                } label: {
                    VStack(alignment: .leading) {
                        if let label: String = address.label, !label.isEmpty {
                            Text(verbatim: label)
                        }
                        Text(verbatim: address.value)
                            .font(address.label?.isEmpty == false ? .footnote : .body)
                            .foregroundStyle(address.label?.isEmpty == false ? .secondary : .primary)
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 44.0, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            if isTyping, book.canAskForContacts {
                Button("compose_use_contacts", systemImage: "person.crop.circle") {
                    Task { await book.askForContacts() }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
                .frame(minHeight: 44.0)
            }
        }
    }

    private var entry: some View {
        HStack(alignment: .top) {
            Text(title)
                .foregroundStyle(.secondary)
                .frame(minHeight: 44.0)
                .accessibilityHidden(true)
            WrappingLayout {
                ForEach(Array(addresses.enumerated()), id: \.offset) { index, address in
                    Button {
                        edit(index)
                    } label: {
                        AddressLabel(address: address)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("compose_edit_address")
                }
                TextField(
                    title,
                    text: Binding {
                        typed ?? ""
                    } set: {
                        typed = $0
                    }, prompt: Text(verbatim: "")
                )
                .focused(focus, equals: field)
                .accessibilityLabel(title)
                .autocorrectionDisabled()
                .textContentType(.emailAddress)
                #if os(iOS)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                #endif
                .submitLabel(.next)
                .onSubmit {
                    if typed?.contains("@") == false, let best: EmailAddress = suggestions.first {
                        choose(best)
                    } else {
                        add()
                    }
                    focus.wrappedValue = field == .to || field == .cc ? field : .subject
                }
                .onChange(of: typed) { addFinished(typed ?? "") }
                .onChange(of: focus.wrappedValue) { old, new in
                    if old == field, new != field { add() }
                }
                .frame(minHeight: 44.0)
            }
        }
    }
}

private struct AddressLabel: View {
    let address: EmailAddress

    // MARK: View
    var body: some View {
        HStack(spacing: 4.0) {
            if !address.canReceive {
                Image(systemName: "exclamationmark.triangle.fill")
                    .accessibilityLabel("compose_invalid_address")
            }
            Text(verbatim: address.label.flatMap { $0.isEmpty ? nil : $0 } ?? address.value)
                .lineLimit(1)
        }
        .foregroundStyle(address.canReceive ? AnyShapeStyle(.primary) : AnyShapeStyle(.red))
        .padding(.horizontal, 10.0)
        .padding(.vertical, 5.0)
        .background(.quaternary, in: .capsule)
        .frame(minHeight: 44.0)
        .contentShape(.rect)
    }
}

extension EmailAddress {
    /// Whether mail can be sent to the address.
    var canReceive: Bool { (try? envelopeAddress) != nil }

    /// The addresses in text such as `ann@example.com, "Lee, Bob" <bob@example.com>`.
    static func list(_ text: String) -> [Self] {
        var addresses: [Self] = []
        var piece: String = ""
        for character in text {
            // A comma before the address belongs to the name
            if ",;\n".contains(character), piece.contains("@") {
                addresses.append(Self(piece))
                piece = ""
            } else {
                piece.append(character)
            }
        }
        if !piece.trimmingCharacters(in: CharacterSet(charactersIn: ",; \n")).isEmpty {
            addresses.append(Self(piece))
        }
        return addresses.map { Self($0.value, label: $0.label?.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))) }
    }
}
