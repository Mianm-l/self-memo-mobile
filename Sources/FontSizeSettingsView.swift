import SwiftUI
import UIKit

/// 「设置字体大小」页：参考微信的「预览气泡 + 底部滑块」布局。
/// - 上方聊天气泡按待选字号实时预览；
/// - 下方滑块刻度与 pt 标注由 `FontSizeConfig.tickValues` 动态推导（不写死档位），拖动按 `sliderStep` 吸附；
/// - 「自定义」可输入区间内任意 pt（不限于刻度）；
/// - 「完成」写入 `FontSizeStore` 并全局生效，「取消」放弃本次调整。
struct FontSizeSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = FontSizeStore.shared

    @State private var draftPt: Double
    @State private var showingCustomInput = false

    private let config = FontSizeConfig.default

    init() {
        _draftPt = State(initialValue: FontSizeStore.shared.sizePt)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                previewArea
                controlBar
            }
            .background(AppTheme.pageBackground.ignoresSafeArea())
            .navigationTitle("设置字体大小")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") {
                        dismiss()
                    }
                    .foregroundStyle(.primary)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        store.setSize(draftPt)
                        dismiss()
                    }
                    .buttonStyle(AppPrimaryPillButtonStyle(compact: true))
                }
            }
            .sheet(isPresented: $showingCustomInput) {
                CustomFontSizeSheet(config: config, currentPt: draftPt) { pt in
                    draftPt = pt
                }
            }
        }
        // 设置页自身控件保持固定字号，只有上方预览区按待选字号缩放
        .environment(\.appFontScale, 1)
    }

    // MARK: - 预览区

    private var previewArea: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 10) {
                    Spacer(minLength: 48)
                    Text("预览字体大小")
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(
                            AppTheme.brand,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .appFont(.body)
                    previewAvatar(icon: "person.fill", tint: AppTheme.brand)
                }

                previewBubble("拖动下面的滑块，可设置字体大小")
                previewBubble("设置后，会改变待办、进食、遛狗、病史、语音等页面的字体大小。如果在使用过程中存在问题或意见，可反馈给我们。")

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.appFontScale, config.scale(for: draftPt))
    }

    private func previewBubble(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            previewAvatar(icon: "pawprint.fill", tint: AppTheme.brand)
            Text(text)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    AppTheme.cardBackground,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(AppTheme.cardBorder, lineWidth: 0.5)
                )
                .appFont(.body)
            Spacer(minLength: 48)
        }
    }

    private func previewAvatar(icon: String, tint: Color) -> some View {
        Image(systemName: icon)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 36, height: 36)
            .background(
                AppTheme.soft(tint),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
    }

    // MARK: - 底部控制栏

    private var controlBar: some View {
        VStack(spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                Text("A")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                VStack(spacing: 1) {
                    Text(config.valueLabel(for: draftPt))
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(AppTheme.brand)
                    Text(config.rangeText)
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
                Text("A")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.primary)
            }

            FontSizeSlider(value: $draftPt, config: config)
                .padding(.top, 2)

            HStack(spacing: 8) {
                Text(config.isStandard(draftPt) ? "当前为标准字号" : "拖动滑块或自定义任意 pt")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button {
                    showingCustomInput = true
                } label: {
                    Label("自定义", systemImage: "square.and.pencil")
                }
                .buttonStyle(AppTintedCapsuleButtonStyle(tint: AppTheme.brand))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(AppTheme.cardBackground.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(AppTheme.cardBorder)
                .frame(height: 0.5)
        }
    }
}

// MARK: - 刻度滑块

/// 连续滑块：轨道 + 动态刻度与 pt 标注 + 白色圆形滑块；拖动按 `sliderStep` 吸附并触发轻触反馈。
private struct FontSizeSlider: View {
    @Binding var value: Double
    let config: FontSizeConfig

    @State private var lastTickIndex: Int?

    private let thumbSize: CGFloat = 28

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let inset = thumbSize / 2
            let usable = max(width - thumbSize, 1)
            let span = max(config.maximumPt - config.minimumPt, 0.001)
            let trackY = thumbSize / 2
            let labelY = height - 8

            ZStack(alignment: .topLeading) {
                Capsule()
                    .fill(Color.primary.opacity(0.16))
                    .frame(width: usable, height: 2)
                    .position(x: width / 2, y: trackY)

                ForEach(config.tickValues, id: \.self) { tick in
                    let tickX = x(for: tick, inset: inset, usable: usable, span: span)
                    Rectangle()
                        .fill(Color.primary.opacity(0.28))
                        .frame(width: 1, height: 8)
                        .position(x: tickX, y: trackY)
                    Text(config.tickLabel(for: tick))
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color.secondary)
                        .position(x: tickX, y: labelY)
                }

                Circle()
                    .fill(Color(uiColor: .systemBackground))
                    .frame(width: thumbSize, height: thumbSize)
                    .overlay(
                        Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
                    .shadow(color: Color.black.opacity(0.18), radius: 4, x: 0, y: 2)
                    .position(x: x(for: value, inset: inset, usable: usable, span: span), y: trackY)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        updateValue(
                            atX: gesture.location.x,
                            inset: inset,
                            usable: usable,
                            span: span
                        )
                    }
            )
        }
        .frame(height: 52)
        .accessibilityElement()
        .accessibilityLabel("字体大小")
        .accessibilityValue(config.valueLabel(for: value))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                value = config.snap(value + config.sliderStep)
            case .decrement:
                value = config.snap(value - config.sliderStep)
            @unknown default:
                break
            }
        }
    }

    private func x(for pt: Double, inset: CGFloat, usable: CGFloat, span: Double) -> CGFloat {
        let fraction = (config.clamp(pt) - config.minimumPt) / span
        return inset + usable * CGFloat(fraction)
    }

    private func updateValue(atX locationX: CGFloat, inset: CGFloat, usable: CGFloat, span: Double) {
        let fraction = min(max((locationX - inset) / usable, 0), 1)
        let raw = config.minimumPt + Double(fraction) * span
        let snapped = config.snap(raw)
        guard snapped != value else { return }
        value = snapped
        let tickIndex = config.nearestTickIndex(to: snapped)
        if tickIndex != lastTickIndex {
            lastTickIndex = tickIndex
            UISelectionFeedbackGenerator().selectionChanged()
        }
    }
}

// MARK: - 自定义 pt 输入

private struct CustomFontSizeSheet: View {
    @Environment(\.dismiss) private var dismiss

    let config: FontSizeConfig
    let currentPt: Double
    let onApply: (Double) -> Void

    @State private var inputText: String
    @State private var errorText: String?
    @FocusState private var isFocused: Bool

    init(config: FontSizeConfig, currentPt: Double, onApply: @escaping (Double) -> Void) {
        self.config = config
        self.currentPt = currentPt
        self.onApply = onApply
        _inputText = State(initialValue: FontSizeConfig.format(currentPt))
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("字号（pt）")
                        .appFont(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        TextField(
                            "输入 \(FontSizeConfig.format(config.minimumPt))–\(FontSizeConfig.format(config.maximumPt))",
                            text: $inputText
                        )
                        .keyboardType(.decimalPad)
                        .focused($isFocused)
                        .appFont(.title3.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 12)
                        .frame(height: 48)
                        .background(
                            AppTheme.innerFill,
                            in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
                        )
                        Text("pt")
                            .appFont(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }

                if let errorText {
                    Text(errorText)
                        .appFont(.caption)
                        .foregroundStyle(AppTheme.danger)
                } else {
                    Text("可输入 \(config.rangeText) 之间的任意字号，支持 1 位小数；不限于刻度档位。")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    Text("预览")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                    Text("预览字体大小")
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            AppTheme.brand,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .appFont(.body)
                    Spacer(minLength: 0)
                }
                .padding(12)
                .background(
                    AppTheme.innerFill,
                    in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
                )
                .environment(\.appFontScale, config.scale(for: previewPt))

                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(AppTheme.pageBackground.ignoresSafeArea())
            .navigationTitle("自定义字号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("确定") {
                        apply()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                isFocused = true
            }
        }
        .presentationDetents([.medium])
    }

    /// 输入合法时按输入值实时预览，否则沿用当前字号
    private var previewPt: Double {
        config.parseCustomInput(inputText) ?? currentPt
    }

    private func apply() {
        guard let parsed = config.parseCustomInput(inputText) else {
            errorText = "请输入 \(config.rangeText) 之间的数字"
            return
        }
        onApply(parsed)
        dismiss()
    }
}
