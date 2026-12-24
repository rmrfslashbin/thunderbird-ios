// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import SwiftUI

/// Rows of views that each keep their own width, up to the width of the row. The last one, a text field, takes the rest of its
/// row, or a new row if little is left.
struct WrappingLayout: Layout {
    private let spacing: CGFloat = 6.0
    private let minimumLastWidth: CGFloat = 120.0

    private func frames(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        var frames: [CGRect] = []
        var x: CGFloat = 0.0
        var y: CGFloat = 0.0
        var rowHeight: CGFloat = 0.0
        for (index, subview) in subviews.enumerated() {
            let isLast: Bool = index == subviews.count - 1
            var size: CGSize = subview.sizeThatFits(ProposedViewSize(width: width < .infinity ? width : nil, height: nil))
            size.width = isLast ? min(minimumLastWidth, width) : min(size.width, width)
            if x > 0.0, x + size.width > width {
                x = 0.0
                y += rowHeight
                rowHeight = 0.0
            }
            if isLast, width < .infinity { size.width = width - x }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return frames
    }

    // MARK: Layout
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // Takes whatever width there is, and says so when a stack asks for the least and the most
        let width: CGFloat = max(proposal.width ?? minimumLastWidth, minimumLastWidth)
        return CGSize(width: width, height: frames(subviews, width: width).map(\.maxY).max() ?? 0.0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(subviews, width: bounds.width)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}
