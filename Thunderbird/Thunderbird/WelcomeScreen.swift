// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import SwiftUI

/// Shown until the first account is added.
struct WelcomeScreen: View {
    init(_ isPresented: Binding<Bool> = .constant(false)) {
        _isPresented = isPresented
    }

    @Binding private var isPresented: Bool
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
            Button {
                isPresented = true
            } label: {
                Text("add_account_header")
                    .frame(maxWidth: 360.0)
            }
            .prominentButton()
            .controlSize(.large)
            .padding()
        }
    }
}

#Preview("Welcome Screen") {
    WelcomeScreen()
}
