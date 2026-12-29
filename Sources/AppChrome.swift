import SwiftUI

// MARK: - 全局设置弹窗入口环境值（供 5 个页签右上角 ⚙️ 按钮统一唤起设置）

private struct OpenAppSettingsKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

private struct HasSettingsAlertKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    var openAppSettings: () -> Void {
        get { self[OpenAppSettingsKey.self] }
        set { self[OpenAppSettingsKey.self] = newValue }
    }

    var hasSettingsAlert: Bool {
        get { self[HasSettingsAlertKey.self] }
        set { self[HasSettingsAlertKey.self] = newValue }
    }
}

// MARK: - 统一紧凑玻璃页头（保留 iOS 26 原生 Liquid Glass 胶囊，标题采用素纸手记衬线混排）

/// 全站统一紧凑页头：左侧 25pt 衬线粗体标题 + 可选状态胶囊，右侧 Liquid Glass 工具胶囊（页内工具 + ⚙️ 设置）。
struct AppPageHeader<TrailingTools: View>: View {
    @Environment(\.openAppSettings) private var openAppSettings
    @Environment(\.hasSettingsAlert) private var hasSettingsAlert

    let title: String
    var statusText: String? = nil
    var statusColor: Color = AppTheme.brand
    var showStatusDot: Bool = true
    var showsDividerBeforeSettings: Bool = true
    @ViewBuilder var trailingTools: () -> TrailingTools

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Text(title)
                    .tracking(-0.3)
                    .appFont(.system(size: 25, weight: .bold).design(.serif))
                    .lineLimit(1)

                if let statusText, !statusText.isEmpty {
                    AppHeaderStatusPill(
                        text: statusText,
                        color: statusColor,
                        showDot: showStatusDot
                    )
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 6)

            glassToolbar
        }
        .padding(.top, 4)
    }

    private var glassToolbar: some View {
        HStack(spacing: 2) {
            trailingTools()

            if showsDividerBeforeSettings {
                Rectangle()
                    .fill(Color.primary.opacity(0.12))
                    .frame(width: 1, height: 14)
                    .padding(.horizontal, 2)
            }

            Button {
                openAppSettings()
            } label: {
                ZStack(alignment: .topTrailing) {
                    AppHeaderIcon(systemName: "gearshape")
                    if hasSettingsAlert {
                        Circle()
                            .fill(AppTheme.danger)
                            .frame(width: 7, height: 7)
                            .offset(x: -4, y: 4)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("设置与备份")
        }
        .padding(.horizontal, 6)
        .frame(height: 36)
        .appGlassCapsule()
    }
}

extension AppPageHeader where TrailingTools == EmptyView {
    init(
        title: String,
        statusText: String? = nil,
        statusColor: Color = AppTheme.brand,
        showStatusDot: Bool = true
    ) {
        self.title = title
        self.statusText = statusText
        self.statusColor = statusColor
        self.showStatusDot = showStatusDot
        self.showsDividerBeforeSettings = false
        self.trailingTools = { EmptyView() }
    }
}

/// 页头状态小胶囊（圆点 + 单行状态文案）
struct AppHeaderStatusPill: View {
    let text: String
    var color: Color = AppTheme.brand
    var showDot: Bool = true

    var body: some View {
        HStack(spacing: 5) {
            if showDot {
                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
            }
            Text(text)
                .appFont(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(AppTheme.soft(color, opacity: 0.13), in: Capsule())
    }
}

/// 顶栏玻璃胶囊内的统一图标热区
struct AppHeaderIcon: View {
    let systemName: String
    var tint: Color = AppTheme.brand

    var body: some View {
        Image(systemName: systemName)
            .appFont(.system(size: 15, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 30, height: 28)
            .contentShape(Capsule())
    }
}

/// 顶栏玻璃胶囊内竖分割线
struct AppHeaderToolDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.12))
            .frame(width: 1, height: 14)
            .padding(.horizontal, 2)
    }
}

// MARK: - 统一玻璃材质胶囊修饰器

extension View {
    @ViewBuilder
    func appGlassCapsule() -> some View {
        if #available(iOS 26.0, *) {
            self
                .glassEffect(.regular, in: Capsule())
        } else {
            self
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule().strokeBorder(AppTheme.cardBorder, lineWidth: 0.6)
                )
                .shadow(color: AppTheme.cardShadow, radius: 8, x: 0, y: 2)
        }
    }
}

// MARK: - 统一 36pt 胶囊搜索框（病史 & 语音备忘共用）

struct AppSearchBar: View {
    @Binding var text: String
    let placeholder: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .appFont(.subheadline)
                .foregroundStyle(.secondary)

            TextField(placeholder, text: $text)
                .appFont(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .appFont(.subheadline)
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 13)
        .frame(height: 36)
        .background(AppTheme.cardBackground, in: Capsule())
        .overlay(Capsule().strokeBorder(AppTheme.cardBorder, lineWidth: 0.6))
        .shadow(color: AppTheme.cardShadow, radius: 6, x: 0, y: 2)
    }
}

// MARK: - 轻量无框行内日期切换条（进食 & 遛狗共用，去除厚重白卡套娃）

struct AppInlineDateBar: View {
    let title: String
    let badge: String?
    let isToday: Bool
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onTapDate: () -> Void
    let onSelectToday: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onPrevious) {
                Image(systemName: "chevron.left")
                    .appFont(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("前一天")

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                Button(action: onTapDate) {
                    HStack(spacing: 6) {
                        Text(title)
                            .appFont(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        if let badge, isToday {
                            Text(badge)
                                .appFont(.caption2.weight(.bold))
                                .foregroundStyle(AppTheme.brand)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(AppTheme.soft(AppTheme.brand, opacity: 0.13), in: Capsule())
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)

                if !isToday {
                    Button("回今天", action: onSelectToday)
                        .appFont(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.brand)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(AppTheme.soft(AppTheme.brand, opacity: 0.12), in: Capsule())
                        .buttonStyle(.plain)
                }
            }

            Spacer(minLength: 4)

            Button(action: onNext) {
                Image(systemName: "chevron.right")
                    .appFont(.footnote.weight(.semibold))
                    .foregroundStyle(isToday ? Color.secondary.opacity(0.28) : Color.secondary)
                    .frame(width: 34, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isToday)
            .accessibilityLabel("后一天")
        }
        .frame(height: 32)
    }
}
