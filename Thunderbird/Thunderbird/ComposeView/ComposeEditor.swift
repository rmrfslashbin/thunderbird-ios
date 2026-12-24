// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import SwiftUI

/// Connects the text, where the formatting is, with the bar that changes it.
@MainActor
@Observable
final class ComposeFormat {
    enum Change: Equatable {
        case link(URL?, name: String)
        case toggle(TextRun.Style)
    }

    /// The formatting of the selected text, or of what's typed next; `nil` if the system can't format text.
    fileprivate(set) var current: TextRun?
    /// What the bar asks the text to do.
    fileprivate var change: Change?
    /// Whether to ask for a link's address.
    fileprivate var isLinking: Bool = false
}

/// Where a message's text is written, with formatting if the system can.
struct ComposeEditor: View {
    /// - Parameters:
    ///   - message: The message to write.
    ///   - format: Shared with the ``ComposeFormatBar``.
    init(_ message: Binding<OutgoingMessage>, format: ComposeFormat) {
        _message = message
        self.format = format
    }

    @Binding private var message: OutgoingMessage
    @Bindable private var format: ComposeFormat
    @State private var address: String = ""

    private func setLink() {
        let name: String = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let url: URL = URL(string: name.contains(":") ? name : name.isEmailAddress ? "mailto:\(name)" : "https://\(name)") else { return }
        format.change = .link(url, name: name)
    }

    // MARK: View
    var body: some View {
        Group {
            if #available(iOS 26.0, macOS 26.0, *) {
                FormattedEditor(message: $message, format: format)
            } else {
                PlainEditor(text: $message.plainText)
            }
        }
        .alert("format_link", isPresented: $format.isLinking) {
            TextField("format_link_address", text: $address)
                #if os(iOS)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
            Button("cancel_button", role: .cancel) {}
            Button("format_link_add", action: setLink)
        }
        .onChange(of: format.isLinking) {
            if format.isLinking { address = "" }
        }
    }
}

/// The buttons that format the text.
struct ComposeFormatBar: View {
    init(_ format: ComposeFormat) {
        self.format = format
    }

    private let format: ComposeFormat

    private static let styles: [(style: TextRun.Style, title: LocalizedStringKey, image: String)] = [
        (.bold, "format_bold", "bold"), (.italic, "format_italic", "italic"), (.underline, "format_underline", "underline"),
        (.strikethrough, "format_strikethrough", "strikethrough")
    ]

    private func button(_ title: LocalizedStringKey, image: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: image)
                .frame(width: 44.0, height: 44.0)
                .foregroundStyle(isOn ? AnyShapeStyle(.background) : AnyShapeStyle(.tint))
                .background(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), in: .circle)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // MARK: View
    var body: some View {
        HStack(spacing: 4.0) {
            ForEach(Self.styles, id: \.style) { style, title, image in
                button(title, image: image, isOn: format.current?.style.contains(style) == true) { format.change = .toggle(style) }
            }
            button("format_link", image: "link", isOn: format.current?.link != nil) {
                if format.current?.link != nil {
                    format.change = .link(nil, name: "")
                } else {
                    format.isLinking = true
                }
            }
        }
        .padding(.horizontal, 4.0)
        .background(.regularMaterial, in: .capsule)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.vertical, 8.0)
    }
}

private struct PlainEditor: View {
    @Binding var text: String

    @State private var selection: TextSelection?

    // MARK: View
    var body: some View {
        TextEditor(text: $text, selection: $selection)
            .onAppear { selection = TextSelection(insertionPoint: text.startIndex) }  // Above the quoted text
    }
}

@available(iOS 26.0, macOS 26.0, *)
private struct FormattedEditor: View {
    init(message: Binding<OutgoingMessage>, format: ComposeFormat) {
        _message = message
        self.format = format
        let text: AttributedString = AttributedString(message.wrappedValue.runs)
        _text = State(initialValue: text)
        _selection = State(initialValue: AttributedTextSelection(insertionPoint: text.startIndex))  // Above the quoted text
    }

    @Binding private var message: OutgoingMessage
    @Environment(\.fontResolutionContext) private var context: Font.Context
    @State private var text: AttributedString
    @State private var selection: AttributedTextSelection
    private let format: ComposeFormat

    private func perform(_ change: ComposeFormat.Change) {
        switch change {
        case .toggle(let style):
            let isOn: Bool = format.current?.style.contains(style) == true
            text.transformAttributes(in: &selection) { attributes in
                var styles: TextRun.Style = attributes.style(in: context)
                if isOn { styles.remove(style) } else { styles.insert(style) }
                attributes.set(styles)
            }
        case .link(let url, let name):
            if let url, case .insertionPoint = selection.indices(in: text) {
                var name: AttributedString = AttributedString(name)
                name.link = url
                text.replaceSelection(&selection, with: name)
            } else {
                text.transformAttributes(in: &selection) { $0.link = url }
            }
        }
        update()
    }

    private func update() {
        let attributes: AttributeContainer = selection.typingAttributes(in: text)
        let current: TextRun = TextRun("", style: attributes.style(in: context), link: attributes.link)
        if format.current != current { format.current = current }
    }

    // MARK: View
    var body: some View {
        TextEditor(text: $text, selection: $selection)
            .attributedTextFormattingDefinition(MailFormatting())
            .onChange(of: text) { message.runs = text.textRuns(in: context) }
            .onChange(of: selection, initial: true) { update() }
            .onChange(of: format.change) {
                guard let change: ComposeFormat.Change = format.change else { return }
                format.change = nil
                perform(change)
            }
    }
}

/// The formatting that messages can have. Colors and the like are left out of what's pasted.
@available(iOS 26.0, macOS 26.0, *)
private struct MailFormatting: AttributedTextFormattingDefinition {
    struct Attributes: AttributeScope {
        let font: AttributeScopes.SwiftUIAttributes.FontAttribute
        let underlineStyle: AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute
        let strikethroughStyle: AttributeScopes.SwiftUIAttributes.StrikethroughStyleAttribute
        let link: AttributeScopes.FoundationAttributes.LinkAttribute
    }

    // MARK: AttributedTextFormattingDefinition
    typealias Scope = Attributes

    var body: some AttributedTextFormattingDefinition<Attributes> {
        AttributedTextFormatting.EmptyDefinition()
    }
}

@available(iOS 26.0, macOS 26.0, *)
private extension AttributeContainer {
    func style(in context: Font.Context) -> TextRun.Style {
        var style: TextRun.Style = []
        if let font: Font.Resolved = self[AttributeScopes.SwiftUIAttributes.FontAttribute.self]?.resolve(in: context) {
            if font.isBold { style.insert(.bold) }
            if font.isItalic { style.insert(.italic) }
        }
        if self[AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute.self] != nil { style.insert(.underline) }
        if self[AttributeScopes.SwiftUIAttributes.StrikethroughStyleAttribute.self] != nil { style.insert(.strikethrough) }
        return style
    }

    mutating func set(_ style: TextRun.Style) {
        let isPlain: Bool = style.isDisjoint(with: [.bold, .italic])
        self[AttributeScopes.SwiftUIAttributes.FontAttribute.self] = isPlain ? nil : .body.bold(style.contains(.bold)).italic(style.contains(.italic))
        self[AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute.self] = style.contains(.underline) ? .single : nil
        self[AttributeScopes.SwiftUIAttributes.StrikethroughStyleAttribute.self] = style.contains(.strikethrough) ? .single : nil
    }
}

@available(iOS 26.0, macOS 26.0, *)
private extension AttributedString {
    init(_ runs: [TextRun]) {
        self = runs.reduce(into: AttributedString()) { text, run in
            var attributes: AttributeContainer = AttributeContainer()
            attributes.set(run.style)
            attributes.link = run.link
            text += AttributedString(run.text, attributes: attributes)
        }
    }

    func textRuns(in context: Font.Context) -> [TextRun] {
        runs.map { TextRun(String(characters[$0.range]), style: $0.attributes.style(in: context), link: $0.link) }.merged
    }
}
