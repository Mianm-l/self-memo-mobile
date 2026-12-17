import SwiftUI

// MARK: - 设置页通用组件

/// 设置行统一图标框：28pt 连续圆角方块 + 语义色 14% 浅底 + 14pt 图标
struct SettingsIconTile: View {
    let icon: String
    var tint: Color = AppTheme.brand

    var body: some View {
        Image(systemName: icon)
            .appFont(.system(size: 14, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 28, height: 28)
            .background(
                AppTheme.soft(tint),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
    }
}

/// 设置行右侧状态文案：统一 caption 字号、等宽数字、单行尾部截断
struct SettingsStatusText: View {
    let text: String
    var color: Color = .secondary

    var body: some View {
        Text(text)
            .appFont(.caption.monospacedDigit())
            .foregroundStyle(color)
            .lineLimit(1)
            .truncationMode(.tail)
            .multilineTextAlignment(.trailing)
            .minimumScaleFactor(0.85)
    }
}

/// 设置行：图标框 + 标题（+ 副标题）+ 右侧状态 + 箭头；所有入口共用同一行高与对齐
struct SettingsRow: View {
    let icon: String
    var tint: Color = AppTheme.brand
    let title: String
    var subtitle: String? = nil
    var status: String? = nil
    var statusColor: Color = .secondary
    var showsChevron: Bool = true

    var body: some View {
        HStack(spacing: 12) {
            SettingsIconTile(icon: icon, tint: tint)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .appFont(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if let status {
                SettingsStatusText(text: status, color: statusColor)
            }

            if showsChevron {
                Image(systemName: "chevron.right")
                    .appFont(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// 条件状态提示卡：克制的浅底内嵌块，用于「数据保存失败」「数据文件损坏留档」
struct SettingsNoticeCard: View {
    let icon: String
    let tint: Color
    let title: String
    let messages: [String]
    var footer: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: icon)
                    .appFont(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 26, height: 26)
                    .background(
                        AppTheme.soft(tint),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )

                Text(title)
                    .appFont(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)

                Spacer(minLength: 8)

                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .buttonStyle(AppTintedCapsuleButtonStyle(tint: tint))
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(messages.enumerated()), id: \.offset) { _, message in
                    Text(message)
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let footer {
                    Text(footer)
                        .appFont(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            AppTheme.cardBackground,
            in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
        )
    }
}

// MARK: - 弹窗三段式流程组件

/// 弹窗三段式步骤标题：序号圆标 + 标题 + 可选副标题（选范围/选项 → 进度或预览 → 结果反馈）
struct SheetStepHeader: View {
    let step: Int
    let title: String
    var subtitle: String? = nil
    var tint: Color = AppTheme.brand

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(step)")
                .appFont(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(tint)
                .frame(width: 18, height: 18)
                .background(AppTheme.soft(tint), in: Circle())

            Text(title)
                .appFont(.footnote.weight(.semibold))
                .foregroundStyle(.primary)

            if let subtitle {
                Text(subtitle)
                    .appFont(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .textCase(nil)
    }
}

/// 弹窗结果反馈块：成功薄荷绿 / 失败珊瑚红，统一浅底内嵌块
struct SheetResultBanner: View {
    let message: String
    var isError: Bool = false

    var body: some View {
        let tint = isError ? AppTheme.danger : AppTheme.success
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .appFont(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
            Text(message)
                .appFont(.footnote)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            AppTheme.soft(tint, opacity: 0.10),
            in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
        )
    }
}

extension View {
    /// Form 内卡片式行：去掉系统行内边距与底色，交给内容自己画圆角块
    func sheetCardRow() -> some View {
        self
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            .listRowBackground(Color.clear)
    }
}
