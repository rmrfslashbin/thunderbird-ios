// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import SwiftUI

extension View {
    /// Fills a button with the accent color. The accent is light in dark mode, so the label is dark there, not white.
    func prominentButton() -> some View {
        buttonStyle(.borderedProminent)
            .foregroundStyle(.background)
    }
}
