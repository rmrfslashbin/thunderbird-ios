// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import SwiftUI

/// Shown until the first account is added.
struct WelcomeScreen: View {
    /// - Parameters:
    ///   - isAdding: Set when someone wants to add an account.
    ///   - isImporting: Set when someone wants to take accounts over from a computer.
    init(isAdding: Binding<Bool> = .constant(false), isImporting: Binding<Bool> = .constant(false)) {
        _isAdding = isAdding
        _isImporting = isImporting
    }

    @Binding private var isAdding: Bool
    @Binding private var isImporting: Bool
    @ScaledMetric(relativeTo: .largeTitle) private var logoSize: CGFloat = 96.0

    // MARK: View
    var body: some View {
        ScrollView {
            VStack(spacing: 16.0) {
                Image("Logo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: min(logoSize, 160.0))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("app_name")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("onboarding_welcome_text")
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .padding(32.0)
            .containerRelativeFrame(.vertical, alignment: .center)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 12.0) {
                Button {
                    isAdding = true
                } label: {
                    Text("add_account_header")
                        .frame(maxWidth: 360.0)
                }
                .prominentButton()
                #if os(iOS)
                Button {
                    isImporting = true
                } label: {
                    Label("import_title", systemImage: "qrcode.viewfinder")
                        .frame(maxWidth: 360.0)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                Text("import_footer")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360.0)
                #endif
            }
            .controlSize(.large)
            .padding()
        }
    }
}

#Preview("Welcome Screen") {
    WelcomeScreen()
}
