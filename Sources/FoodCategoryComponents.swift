import SwiftUI

/// 自适应换行的标签流式布局（避免多个标签胶囊在窄屏下被截断）
struct TagFlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 5

    private struct Placement {
        let origin: CGPoint
        let size: CGSize
    }

    private func computeLayout(maxWidth: CGFloat, subviews: Subviews) -> (size: CGSize, placements: [Placement]) {
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0
        var totalWidth: CGFloat = 0
        var placements: [Placement] = []
        placements.reserveCapacity(subviews.count)

        for subview in subviews {
            let measured = subview.sizeThatFits(.unspecified)
            let clampedWidth = maxWidth.isFinite ? Swift.min(measured.width, maxWidth) : measured.width
            if currentX > 0 && currentX + clampedWidth > maxWidth {
                currentX = 0
                currentY += lineHeight + lineSpacing
                lineHeight = 0
            }
            placements.append(
                Placement(
                    origin: CGPoint(x: currentX, y: currentY),
                    size: CGSize(width: clampedWidth, height: measured.height)
                )
            )
            totalWidth = Swift.max(totalWidth, currentX + clampedWidth)
            currentX += clampedWidth + spacing
            lineHeight = Swift.max(lineHeight, measured.height)
        }

        let finalWidth = maxWidth.isFinite ? Swift.min(maxWidth, totalWidth) : totalWidth
        return (CGSize(width: finalWidth, height: currentY + lineHeight), placements)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        computeLayout(maxWidth: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = computeLayout(maxWidth: bounds.width, subviews: subviews)
        for (subview, placement) in zip(subviews, layout.placements) {
            subview.place(
                at: CGPoint(x: bounds.minX + placement.origin.x, y: bounds.minY + placement.origin.y),
                proposal: ProposedViewSize(placement.size)
            )
        }
    }
}

/// 彩色分类标签胶囊（用于在进食项目选择弹窗、记录弹窗与项目库卡片中统一展示分类标签）
struct FoodCategoryBadge: View {
    let category: FoodCategory

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(category.color)
                .frame(width: 6, height: 6)
            Text(category.label)
                .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(category.color)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(category.color.opacity(0.14), in: Capsule())
    }
}

/// 通用小型属性胶囊（物种、计算口径、干物质折算等）
struct FoodTagPill: View {
    let text: String
    var foreground: Color = .secondary
    var background: Color = Color(uiColor: .tertiarySystemFill)

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(background, in: Capsule())
    }
}

/// 顶部筛选胶囊按钮
struct FoodFilterPill: View {
    let title: String
    let isSelected: Bool
    var accentColor: Color = Color(hex: "#2563EB")
    var dotColor: Color? = nil
    var isMuted: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6, height: 6)
                        .opacity(isMuted && !isSelected ? 0.5 : 1.0)
                }
                Text(title)
                    .font(.caption.weight(isSelected ? .semibold : .medium))
            }
            .foregroundStyle(
                isSelected
                    ? accentColor
                    : (isMuted ? Color.secondary.opacity(0.65) : Color.primary)
            )
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                isSelected ? accentColor.opacity(0.16) : Color(uiColor: .secondarySystemGroupedBackground),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    isSelected ? accentColor : Color(uiColor: .separator).opacity(0.3),
                    lineWidth: 1
                )
            )
        }
        .buttonStyle(.plain)
    }
}

/// 分类标签横向筛选条（供「选择进食项目」弹窗与「设定进食项目」管理页共用）
struct FoodCategoryFilterStrip: View {
    @Binding var selectedCategory: FoodCategory?
    let foods: [FoodItem]

    private var countsByCategory: [FoodCategory: Int] {
        Dictionary(grouping: foods, by: \.category).mapValues(\.count)
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                FoodFilterPill(
                    title: "全部分类 (\(foods.count))",
                    isSelected: selectedCategory == nil,
                    accentColor: Color(hex: "#2563EB")
                ) {
                    selectedCategory = nil
                }

                ForEach(FoodCategory.allCases) { category in
                    let count = countsByCategory[category, default: 0]
                    let isSelected = selectedCategory == category
                    let title = count > 0 ? "\(category.label) (\(count))" : category.label

                    FoodFilterPill(
                        title: title,
                        isSelected: isSelected,
                        accentColor: category.color,
                        dotColor: category.color,
                        isMuted: count == 0
                    ) {
                        selectedCategory = isSelected ? nil : category
                    }
                }
            }
        }
    }
}

/// 通用进食项目搜索框
struct FoodSearchBar: View {
    @Binding var text: String
    var placeholder: String = "搜索名称、分类或备注…"

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(placeholder, text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
    }
}
