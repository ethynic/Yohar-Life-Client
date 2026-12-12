import SwiftUI

extension TaskTagColor {
    var tint: Color {
        switch self {
        case .orange: .orange
        case .red: .red
        case .blue: .blue
        case .green: .green
        case .purple: .purple
        case .pink: .pink
        }
    }

    var label: LocalizedStringKey {
        switch self {
        case .orange: "橙色"
        case .red: "红色"
        case .blue: "蓝色"
        case .green: "绿色"
        case .purple: "紫色"
        case .pink: "粉色"
        }
    }
}

struct TaskTagChip: View {
    let tag: TaskTag
    var selected = false
    var font: Font = .caption

    var body: some View {
        HStack(spacing: 5) {
            if selected {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(tag.color.tint)
            } else {
                Circle()
                    .fill(tag.color.tint)
                    .frame(width: 6, height: 6)
            }
            Text(verbatim: tag.name)
                .lineLimit(1)
        }
        .font(font)
        .padding(.vertical, 4)
        .padding(.horizontal, 7)
        .background(tag.color.tint.opacity(selected ? 0.21 : 0.12), in: Capsule())
        .accessibilityLabel(Text(verbatim: tag.name))
    }
}

struct TaskTagWrap: Layout {
    private let spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let positions = arrange(subviews, width: bounds.width).positions
        for (view, frame) in zip(subviews, positions) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, positions: [CGRect]) {
        var positions: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for view in subviews {
            let ideal = view.sizeThatFits(.unspecified)
            let size = ideal.width > width ? view.sizeThatFits(ProposedViewSize(width: width, height: nil)) : ideal
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            positions.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: usedWidth, height: y + rowHeight), positions)
    }
}
