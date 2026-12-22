import SwiftUI

/// As tall as its content up to `maxHeight`, then it scrolls. Nothing is ever cut off.
struct FittingScrollView<Content: View>: View {
    let maxHeight: CGFloat
    var startsAtEnd = false
    @ViewBuilder let content: Content
    @State private var height: CGFloat = 0

    var body: some View {
        ScrollView {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
        }
        .frame(height: min(max(height, 20), maxHeight))
        .defaultScrollAnchor(startsAtEnd ? .bottom : .top, for: .initialOffset)
        .scrollBounceBehavior(.basedOnSize)
    }
}
