import SwiftUI

extension ShapeStyle where Self == Color {
    /// Sets text apart from what is around it. Looks the same in lists, where `.quinary` turns darker.
    static var quietFill: Color { .primary.opacity(0.055) }
}

/// As tall as its content up to `maxHeight`, or up to the room there is, then it scrolls and says that there is more.
struct FittingScrollView<Content: View>: View {
    var maxHeight: CGFloat?
    var startsAtEnd = false
    /// Off while someone writes in it: what they write is kept in view, and the marker would cover it.
    var marksMore = true
    @ViewBuilder let content: Content
    @State private var height: CGFloat = 0
    @State private var hasMore = false

    var body: some View {
        let most = min(max(height, 20), maxHeight ?? .infinity)
        ScrollView {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
        }
        .defaultScrollAnchor(startsAtEnd ? .bottom : .top, for: .initialOffset)
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: Bool.self) { $0.contentSize.height - $0.visibleRect.maxY > 8 } action: { hasMore = $1 }
        .mask {
            VStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .black.opacity(0.1)], startPoint: .top, endPoint: .bottom).frame(height: hasMore && marksMore ? 36 : 0)
            }
        }
        .overlay(alignment: .bottom) {
            if hasMore, marksMore {
                Label("More below", systemImage: "chevron.down")
                    .font(.caption.weight(.medium))
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(.background, in: .capsule)
                    .overlay(Capsule().strokeBorder(.separator))
                    .padding(.bottom, 3)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: maxHeight == nil ? min(most, 60) : most, maxHeight: most)
    }
}

/// Offers its content no more than `height`, and is as high as the content then is.
struct AtMost: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(limited(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: limited(proposal))
    }

    private func limited(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: proposal.width, height: min(proposal.height ?? height, height))
    }
}

/// Whether someone is writing in a field of this view, for what makes room around it.
struct IsWriting: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}
