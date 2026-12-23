// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Core
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// The files attached to an email. Tapping one opens it in Quick Look, which can also share or save it.
struct AttachmentsView: View {
    let attachments: [EmailAttachment]

    @ScaledMetric private var iconWidth: CGFloat = 28.0
    @State private var preview: URL?
    @State private var directory: URL = .temporaryDirectory.appending(path: "Attachments/\(UUID().uuidString)")
    @State private var hasFailed: Bool = false

    private func open(_ index: Int) {
        do {
            // One folder each, so two files with the same name don't replace each other
            let directory: URL = directory.appending(path: "\(index)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url: URL = directory.appending(path: attachments[index].safeFilename)
            #if os(iOS)
            try attachments[index].data.write(to: url, options: [.atomic, .completeFileProtection])
            #else
            try attachments[index].data.write(to: url, options: .atomic)
            #endif
            preview = url
        } catch {
            hasFailed = true
        }
    }

    // MARK: View
    var body: some View {
        VStack(spacing: 0.0) {
            ForEach(attachments.indices, id: \.self) { index in
                Divider()
                    .padding(.leading)
                Button {
                    open(index)
                } label: {
                    HStack(spacing: 12.0) {
                        Image(systemName: attachments[index].systemImage)
                            .foregroundStyle(.tint)
                            .imageScale(.large)
                            .frame(width: iconWidth)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading) {
                            Text(verbatim: attachments[index].displayName)
                                .lineLimit(2)
                                .truncationMode(.middle)
                            Text(Int64(attachments[index].data.count), format: .byteCount(style: .file))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8.0)
                    .frame(minHeight: 44.0)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .quickLookPreview($preview)
        .alert("attachment_failed", isPresented: $hasFailed) {}
        .onChange(of: preview) { _, preview in
            guard preview == nil else { return }
            try? FileManager.default.removeItem(at: directory)  // Closed; don't leave copies of the files behind
        }
    }
}

extension EmailAttachment {
    private var type: UTType? { UTType(mimeType: "\(contentType)".components(separatedBy: ";")[0]) }

    /// The file's name for display, or a general word if the sender gave none.
    var displayName: String {
        guard let filename, !filename.isEmpty else { return String(localized: "attachment_unnamed") }
        return filename
    }

    /// The name to save the file under. The sender chose ``filename``, so anything that could point to another folder is
    /// replaced, and a missing extension is added so that the right app opens it.
    var safeFilename: String {
        var name: String = displayName.replacing(/[\/\\:\x00-\x1F]/, with: "-")
        while name.hasPrefix(".") { name.removeFirst() }
        if name.count > 100 {
            name = "\(name.suffix(100))"  // Keeps the extension
        }
        if name.isEmpty {
            name = String(localized: "attachment_unnamed")
        }
        guard (name as NSString).pathExtension.isEmpty, let type: String = type?.preferredFilenameExtension else { return name }
        return "\(name).\(type)"
    }

    var systemImage: String {
        guard let type: UTType = type ?? UTType(filenameExtension: (displayName as NSString).pathExtension) else { return "doc" }
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .audio) { return "waveform" }
        if type.conforms(to: .audiovisualContent) { return "film" }
        if type.conforms(to: .archive) { return "doc.zipper" }
        if type.conforms(to: .calendarEvent) { return "calendar" }
        if type.conforms(to: .emailMessage) { return "envelope" }
        if type.conforms(to: .pdf) || type.conforms(to: .text) { return "doc.text" }
        return "doc"
    }
}
