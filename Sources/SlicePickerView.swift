import PhotosUI
import SwiftUI
import UIKit
import WidgetKit

/// 透明背景配置:导入桌面空白页截图后,按组件尺寸与桌面固定网格定位精准裁剪并保存。
struct SlicePickerView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var photoItem: PhotosPickerItem?
    @State private var selectedImage: UIImage?
    @State private var isLoadingPhoto = false
    @State private var isBatchGenerating = false

    @State private var activeFamily: TransparentWidgetFamily = .medium
    @State private var activeSlot: TransparentWidgetSlot = .top
    @State private var iconMode: HomeScreenIconMode = .standard
    @State private var nudgePt: CGSize = .zero
    @State private var showWidgetOverlayPreview = true
    @State private var showCalibration = false

    @State private var containerWidth: CGFloat = 361
    @State private var deviceScreenPt: CGSize = TransparentBackgroundStore.screenPtSize
    @State private var deviceScale: CGFloat = 3.0

    @State private var config = TransparentBackgroundConfig()
    @State private var savedSlotsByFamily: [String: [TransparentWidgetSlot]] = [:]
    @State private var legacyFamilies: Set<String> = []
    @State private var message: String?
    @State private var messageIsError = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !TransparentBackgroundStore.isAppGroupAvailable {
                        Label(
                            "App Group 不可用，切片无法与小组件共享。使用免费 Apple ID 通过 AltStore 侧载时，系统通常会移除 App Group 权限。",
                            systemImage: "exclamationmark.triangle"
                        )
                        .appFont(.footnote)
                        .foregroundStyle(.orange)
                    }

                    guideSection
                    photoPickerSection

                    if isLoadingPhoto {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("正在加载桌面截图...")
                                .appFont(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let selectedImage, let layout = resolvedLayout(for: selectedImage) {
                        editorSection(image: selectedImage, layout: layout)
                    }

                    savedSection

                    if let message {
                        Text(message)
                            .appFont(.footnote)
                            .foregroundStyle(messageIsError ? Color.red : Color.green)
                    }
                }
                .padding()
                .padding(.bottom, 24)
            }
            .navigationTitle("透明背景")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                initializeState()
            }
            .onChange(of: photoItem) { _, newItem in
                guard let newItem else { return }
                loadPickedPhoto(newItem)
            }
        }
    }

    // MARK: - 引导与选图

    private var guideSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("使用方法")
                .appFont(.headline)
            Text(
                "1. 回到桌面长按空白处进入抖动编辑态，滑到最右侧空白页截一张全屏图\n" +
                "2. 选择「组件尺寸」和对应的「桌面定位」（如左上 / 中 / 下），无需手动拖框\n" +
                "3. 保存后长按桌面小组件 → 编辑 → 背景样式选「透明」（多组件时再选对应「透明定位」）"
            )
            .appFont(.footnote)
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
    }

    private var photoPickerSection: some View {
        PhotosPicker(selection: $photoItem, matching: .images) {
            Label(
                selectedImage == nil ? "从相册选择桌面空白页截图" : "更换桌面空白页截图",
                systemImage: "photo.on.rectangle.angled"
            )
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear {
                        if geo.size.width > 0 { containerWidth = geo.size.width }
                    }
                    .onChange(of: geo.size.width) { _, newWidth in
                        if newWidth > 0 { containerWidth = newWidth }
                    }
            }
        )
    }

    // MARK: - 尺寸与定位裁剪主区域

    @ViewBuilder
    private func editorSection(image: UIImage, layout: HomeScreenGridLayout) -> some View {
        let cropPx = layout.cropRectPx(
            familyKey: activeFamily.rawValue,
            slot: activeSlot,
            nudgePt: nudgePt
        )

        VStack(alignment: .leading, spacing: 14) {
            screenshotMetaBar(layout: layout)

            VStack(alignment: .leading, spacing: 8) {
                Text("1. 选择组件尺寸")
                    .appFont(.subheadline.weight(.semibold))
                familySelectorRow
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("2. 选择桌面定位")
                        .appFont(.subheadline.weight(.semibold))
                    Spacer()
                    HStack(spacing: 4) {
                        Text("模拟内容")
                            .appFont(.caption)
                            .foregroundStyle(.secondary)
                        Toggle("模拟内容", isOn: $showWidgetOverlayPreview)
                            .labelsHidden()
                            .scaleEffect(0.8)
                    }
                }
                slotSelectorGrid
            }

            screenshotPreview(image: image, layout: layout, activeCropPx: cropPx)

            actionButtons(image: image, layout: layout, activeCropPx: cropPx)

            calibrationSection(layout: layout, activeCropPx: cropPx)
        }
    }

    private func screenshotMetaBar(layout: HomeScreenGridLayout) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: layout.isExactPreset ? "checkmark.seal.fill" : "aspectratio")
                    .foregroundStyle(layout.isExactPreset ? .green : .blue)
                Text("截图 \(Int(layout.pixelWidth))×\(Int(layout.pixelHeight)) px")
                    .appFont(.caption.weight(.medium).monospacedDigit())
                Text("·")
                    .foregroundStyle(.secondary)
                Text(layout.usesLiveWidgetSize ? "已同步实机组件尺寸" : (layout.isExactPreset ? "精准机型网格" : "自适应比例网格"))
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }

            if layout.pixelWidth >= layout.pixelHeight {
                Label("检测到当前图片不是竖屏截图，请更换为竖屏桌面空白页截图", systemImage: "exclamationmark.triangle")
                    .appFont(.caption)
                    .foregroundStyle(.orange)
            }

            Picker("桌面图标模式", selection: $iconMode) {
                ForEach(HomeScreenIconMode.allCases) { mode in
                    Text(mode.shortLabel).tag(mode)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    private var familySelectorRow: some View {
        HStack(spacing: 8) {
            ForEach(TransparentWidgetFamily.allCases) { fam in
                let isSelected = activeFamily == fam
                let hasSaved = !(savedSlotsByFamily[fam.rawValue] ?? []).isEmpty
                Button {
                    selectFamily(fam)
                } label: {
                    VStack(spacing: 2) {
                        HStack(spacing: 4) {
                            Text(fam.label)
                                .appFont(.footnote.weight(.semibold))
                            if hasSaved {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 6, height: 6)
                            }
                        }
                        Text(fam.gridSpec)
                            .appFont(.caption2.monospacedDigit())
                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(
                        isSelected ? Color.accentColor.opacity(0.16) : Color(uiColor: .tertiarySystemFill),
                        in: RoundedRectangle(cornerRadius: 10)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 1.5)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private var slotSelectorGrid: some View {
        let savedSet = Set(savedSlotsByFamily[activeFamily.rawValue] ?? [])
        let defaultSlot = config.defaultSlots[activeFamily.rawValue]
            .flatMap(TransparentWidgetSlot.init(rawValue:))

        switch activeFamily {
        case .small:
            let rows: [[TransparentWidgetSlot]] = [
                [.topLeft, .topRight],
                [.middleLeft, .middleRight],
                [.bottomLeft, .bottomRight],
            ]
            VStack(spacing: 8) {
                ForEach(rows.indices, id: \.self) { rowIdx in
                    HStack(spacing: 8) {
                        ForEach(rows[rowIdx]) { slot in
                            slotButton(
                                slot: slot,
                                subtitle: nil,
                                isSelected: activeSlot == slot,
                                isSaved: savedSet.contains(slot),
                                isDefault: defaultSlot == slot
                            )
                        }
                    }
                }
            }
        case .medium:
            HStack(spacing: 8) {
                ForEach(activeFamily.slots) { slot in
                    slotButton(
                        slot: slot,
                        subtitle: mediumSubtitle(slot),
                        isSelected: activeSlot == slot,
                        isSaved: savedSet.contains(slot),
                        isDefault: defaultSlot == slot
                    )
                }
            }
        case .large:
            HStack(spacing: 8) {
                ForEach(activeFamily.slots) { slot in
                    slotButton(
                        slot: slot,
                        subtitle: slot == .top ? "第 1~2 行" : "第 2~3 行",
                        isSelected: activeSlot == slot,
                        isSaved: savedSet.contains(slot),
                        isDefault: defaultSlot == slot
                    )
                }
            }
        case .extraLargePortrait:
            HStack(spacing: 8) {
                ForEach(activeFamily.slots) { slot in
                    slotButton(
                        slot: slot,
                        subtitle: "覆盖第 1~3 行完整区域",
                        isSelected: activeSlot == slot,
                        isSaved: savedSet.contains(slot),
                        isDefault: defaultSlot == slot
                    )
                }
            }
        }
    }

    private func mediumSubtitle(_ slot: TransparentWidgetSlot) -> String {
        switch slot {
        case .top: return "第 1 行"
        case .middle: return "第 2 行"
        case .bottom: return "第 3 行"
        default: return ""
        }
    }

    private func slotButton(
        slot: TransparentWidgetSlot,
        subtitle: String?,
        isSelected: Bool,
        isSaved: Bool,
        isDefault: Bool
    ) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) {
                activeSlot = slot
            }
        } label: {
            VStack(spacing: 2) {
                HStack(spacing: 4) {
                    Text(slot.label)
                        .appFont(.footnote.weight(.semibold))
                    if isDefault {
                        Text("默认")
                            .appFont(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.green, in: Capsule())
                    } else if isSaved {
                        Image(systemName: "checkmark.circle.fill")
                            .appFont(.caption2)
                            .foregroundStyle(.green)
                    }
                }
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                isSelected ? Color.accentColor.opacity(0.16) : Color(uiColor: .tertiarySystemFill),
                in: RoundedRectangle(cornerRadius: 10)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 交互式屏幕网格预览

    private func screenshotPreview(
        image: UIImage,
        layout: HomeScreenGridLayout,
        activeCropPx: CGRect
    ) -> some View {
        let preview = previewSize(forPixelSize: CGSize(width: layout.pixelWidth, height: layout.pixelHeight))
        let scaleX = preview.width / layout.pixelWidth
        let scaleY = preview.height / layout.pixelHeight
        let cornerRadius = layout.cornerRadiusPx * scaleX

        let activeDisplayRect = scaledRect(activeCropPx, scaleX: scaleX, scaleY: scaleY)

        return HStack {
            Spacer(minLength: 0)
            ZStack(alignment: .topLeading) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: preview.width, height: preview.height)

                // 挖空遮罩：选中定位高亮显示，其余屏幕区域压暗
                CutoutScrimShape(
                    cutoutRect: activeDisplayRect,
                    cornerRadius: cornerRadius
                )
                .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
                .frame(width: preview.width, height: preview.height)
                .allowsHitTesting(false)

                // 非当前选中的同尺寸网格候选框（可直接点击截图内网格切换定位）
                ForEach(activeFamily.slots) { slot in
                    if slot != activeSlot {
                        let slotPx = layout.cropRectPx(
                            familyKey: activeFamily.rawValue,
                            slot: slot,
                            nudgePt: nudgePt
                        )
                        let rect = scaledRect(slotPx, scaleX: scaleX, scaleY: scaleY)
                        let tapRect = nonOverlappingTapRect(
                            slot: slot,
                            rect: rect,
                            activeRect: activeDisplayRect
                        )
                        Group {
                            RoundedRectangle(cornerRadius: cornerRadius)
                                .strokeBorder(
                                    Color.white.opacity(0.50),
                                    style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                                )
                                .frame(width: rect.width, height: rect.height)
                                .overlay {
                                    Text(slot.label)
                                        .appFont(.caption2.weight(.semibold))
                                        .foregroundStyle(Color.white.opacity(0.88))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.black.opacity(0.45), in: Capsule())
                                }
                                .offset(x: rect.minX, y: rect.minY)
                                .allowsHitTesting(false)

                            Color.clear
                                .frame(width: tapRect.width, height: tapRect.height)
                                .contentShape(Rectangle())
                                .offset(x: tapRect.minX, y: tapRect.minY)
                                .onTapGesture {
                                    withAnimation(.easeInOut(duration: 0.15)) {
                                        activeSlot = slot
                                    }
                                }
                        }
                    }
                }

                // 当前选中的定位高亮边框 + 模拟透明内容预览
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(Color.white, lineWidth: 2)
                    .shadow(color: Color.accentColor.opacity(0.6), radius: 4)
                    .frame(width: activeDisplayRect.width, height: activeDisplayRect.height)
                    .overlay {
                        if showWidgetOverlayPreview {
                            simulatedWidgetPreview(in: activeDisplayRect)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        Text("\(activeFamily.label) · \(activeSlot.label)")
                            .appFont(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.accentColor, in: Capsule())
                            .padding(6)
                    }
                    .offset(x: activeDisplayRect.minX, y: activeDisplayRect.minY)
                    .allowsHitTesting(false)
            }
            .frame(width: preview.width, height: preview.height)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
                    .strokeBorder(Color(uiColor: .separator), lineWidth: 0.5)
            )
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func simulatedWidgetPreview(in rect: CGRect) -> some View {
        let compact = rect.height < 95
        VStack(alignment: .leading, spacing: compact ? 4 : 6) {
            HStack(spacing: 4) {
                Circle()
                    .fill(AppTheme.brand)
                    .frame(width: 6, height: 6)
                Text("今日待办")
                    .appFont(.system(size: compact ? 9 : 11, weight: .bold))
                Spacer()
                Text("3")
                    .appFont(.system(size: compact ? 8.5 : 10, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(AppTheme.brand, in: Capsule())
            }
            HStack(spacing: 5) {
                Circle()
                    .strokeBorder(AppTheme.brand, lineWidth: 1.2)
                    .frame(width: 9, height: 9)
                Text("透明背景已对齐预览")
                    .appFont(.system(size: compact ? 9 : 10.5))
                    .lineLimit(1)
            }
            if !compact {
                HStack(spacing: 5) {
                    Circle()
                        .fill(AppTheme.success.opacity(0.2))
                        .overlay(
                            Circle().strokeBorder(AppTheme.success, lineWidth: 1.2)
                        )
                        .frame(width: 9, height: 9)
                    Text("壁纸边界自然衔接")
                        .appFont(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(compact ? 8 : 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private func scaledRect(_ pxRect: CGRect, scaleX: CGFloat, scaleY: CGFloat) -> CGRect {
        CGRect(
            x: pxRect.minX * scaleX,
            y: pxRect.minY * scaleY,
            width: pxRect.width * scaleX,
            height: pxRect.height * scaleY
        )
    }

    /// 大号组件上下两档共用中间行，裁掉与当前高亮重叠区域以便直接点击切换
    private func nonOverlappingTapRect(
        slot: TransparentWidgetSlot,
        rect: CGRect,
        activeRect: CGRect
    ) -> CGRect {
        guard activeFamily == .large else { return rect }
        if slot == .top, rect.minY < activeRect.minY {
            let h = max(24, activeRect.minY - rect.minY)
            return CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: h)
        }
        if slot == .bottom, rect.maxY > activeRect.maxY {
            let h = max(24, rect.maxY - activeRect.maxY)
            return CGRect(x: rect.minX, y: activeRect.maxY, width: rect.width, height: h)
        }
        return rect
    }

    // MARK: - 操作按钮与微调校准

    private func actionButtons(
        image: UIImage,
        layout: HomeScreenGridLayout,
        activeCropPx: CGRect
    ) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    saveCurrentSlot(image: image, cropRectPx: activeCropPx)
                } label: {
                    Label("保存此定位（\(activeFamily.label)·\(activeSlot.label)）", systemImage: "checkmark.circle.fill")
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isBatchGenerating)

                Button {
                    generateAllSlots(image: image, layout: layout)
                } label: {
                    if isBatchGenerating {
                        ProgressView()
                            .padding(.horizontal, 12)
                    } else {
                        Text("生成全部定位")
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
                .buttonStyle(.bordered)
                .disabled(isBatchGenerating)
            }

            Text("提示：「保存此定位」会设为该尺寸的默认透明位置；「生成全部定位」一次裁出全部 12 个位置，多组件可在桌面分别指定「透明定位」。")
                .appFont(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func calibrationSection(layout: HomeScreenGridLayout, activeCropPx: CGRect) -> some View {
        DisclosureGroup("位置微调校准（一般无需修改）", isExpanded: $showCalibration) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(
                        "裁切区域: X \(Int(activeCropPx.minX))  Y \(Int(activeCropPx.minY))  " +
                        "W \(Int(activeCropPx.width))  H \(Int(activeCropPx.height)) px"
                    )
                    .appFont(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    Spacer()
                }

                Text(
                    layout.usesLiveWidgetSize
                        ? "实机同步：已读取 WidgetKit 真实渲染尺寸"
                        : "实机同步：尚未读取到实机渲染尺寸（添加任意小组件到桌面后自动同步）"
                )
                .appFont(.caption2)
                .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Text("偏移: 水平 \(Int(nudgePt.width)) pt · 垂直 \(Int(nudgePt.height)) pt")
                        .appFont(.caption.monospacedDigit())
                    Spacer()
                    Button("归零") {
                        nudgePt = .zero
                    }
                    .appFont(.caption)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(nudgePt == .zero)
                }

                HStack(spacing: 10) {
                    nudgeButton(systemImage: "arrow.left", dx: -1, dy: 0)
                    nudgeButton(systemImage: "arrow.up", dx: 0, dy: -1)
                    nudgeButton(systemImage: "arrow.down", dx: 0, dy: 1)
                    nudgeButton(systemImage: "arrow.right", dx: 1, dy: 0)
                }
            }
            .padding(.top, 8)
        }
        .appFont(.subheadline)
        .padding(12)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
    }

    private func nudgeButton(systemImage: String, dx: CGFloat, dy: CGFloat) -> some View {
        Button {
            nudgePt = CGSize(
                width: min(max(-40, nudgePt.width + dx), 40),
                height: min(max(-40, nudgePt.height + dy), 40)
            )
        } label: {
            Image(systemName: systemImage)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .buttonStyle(.bordered)
    }

    // MARK: - 已保存的切片管理

    private var savedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("已保存的切片")
                    .appFont(.headline)
                Spacer()
                if hasAnySavedSlice {
                    Button("清空全部", role: .destructive) {
                        TransparentBackgroundStore.removeAllSlices()
                        refreshSavedState()
                        message = "已清空全部透明切片"
                        messageIsError = false
                    }
                    .appFont(.caption)
                }
            }

            if !hasAnySavedSlice {
                Text("暂无已保存的透明切片")
                    .appFont(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(TransparentWidgetFamily.allCases) { fam in
                    let slots = savedSlotsByFamily[fam.rawValue] ?? []
                    let hasLegacy = legacyFamilies.contains(fam.rawValue)
                    if !slots.isEmpty || hasLegacy {
                        savedFamilyCard(family: fam, slots: slots, hasLegacy: hasLegacy)
                    }
                }
            }
        }
    }

    private var hasAnySavedSlice: Bool {
        savedSlotsByFamily.values.contains { !$0.isEmpty } || !legacyFamilies.isEmpty
    }

    private func savedFamilyCard(
        family: TransparentWidgetFamily,
        slots: [TransparentWidgetSlot],
        hasLegacy: Bool
    ) -> some View {
        let currentDefault = TransparentBackgroundStore.defaultSlot(forFamilyKey: family.rawValue)

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(family.fullTitle) (\(family.gridSpec))")
                    .appFont(.subheadline.weight(.semibold))
                Spacer()
                Button("移除", role: .destructive) {
                    TransparentBackgroundStore.remove(familyRawValue: family.rawValue)
                    refreshSavedState()
                    message = "已移除 \(family.fullTitle) 的全部切片"
                    messageIsError = false
                }
                .appFont(.caption)
            }

            if !slots.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(slots) { slot in
                            let isDef = (slot == currentDefault)
                            Button {
                                TransparentBackgroundStore.setDefaultSlot(slot, forFamilyKey: family.rawValue)
                                activeFamily = family
                                activeSlot = slot
                                refreshSavedState()
                                message = "已设 \(family.fullTitle)·\(slot.label) 为「跟随 App 定位」默认背景"
                                messageIsError = false
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: isDef ? "checkmark.circle.fill" : "circle")
                                        .appFont(.caption)
                                        .foregroundStyle(isDef ? .green : .secondary)
                                    Text(slot.label)
                                        .appFont(.caption.weight(.medium))
                                    if isDef {
                                        Text("默认")
                                            .appFont(.system(size: 9.5, weight: .bold))
                                            .foregroundStyle(.green)
                                    }
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(
                                    isDef ? Color.green.opacity(0.14) : Color(uiColor: .tertiarySystemFill),
                                    in: Capsule()
                                )
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("删除此定位切片", role: .destructive) {
                                    TransparentBackgroundStore.remove(familyRawValue: family.rawValue, slot: slot)
                                    refreshSavedState()
                                    message = "已移除 \(family.fullTitle)·\(slot.label)"
                                    messageIsError = false
                                }
                            }
                        }
                    }
                }
            } else if hasLegacy {
                Text("旧版单切片（建议重新按定位生成以获得更精准对齐）")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
    }

    // MARK: - 几何与状态同步

    private func initializeState() {
        let bounds = UIScreen.main.bounds.size
        if bounds.width > 0, bounds.height > 0 {
            deviceScreenPt = bounds
        }
        if UIScreen.main.scale > 0 {
            deviceScale = UIScreen.main.scale
        }
        refreshSavedState()
        iconMode = config.iconMode
        nudgePt = config.nudgePt
        activeSlot = TransparentBackgroundStore.defaultSlot(forFamilyKey: activeFamily.rawValue)
        if selectedImage == nil, let cached = TransparentBackgroundStore.loadSourceWallpaper() {
            selectedImage = cached
        }
    }

    private func selectFamily(_ fam: TransparentWidgetFamily) {
        withAnimation(.easeInOut(duration: 0.15)) {
            activeFamily = fam
            let saved = savedSlotsByFamily[fam.rawValue] ?? []
            if let defRaw = config.defaultSlots[fam.rawValue],
               let defSlot = TransparentWidgetSlot(rawValue: defRaw) {
                activeSlot = defSlot.resolved(forFamilyKey: fam.rawValue)
            } else if let firstSaved = saved.first {
                activeSlot = firstSaved
            } else {
                activeSlot = fam.defaultSlot
            }
        }
    }

    private func resolvedLayout(for image: UIImage) -> HomeScreenGridLayout? {
        guard let cg = image.cgImage, cg.width > 0, cg.height > 0 else { return nil }
        let devPx = CGSize(
            width: round(deviceScreenPt.width * deviceScale),
            height: round(deviceScreenPt.height * deviceScale)
        )
        return HomeScreenLayoutMetrics.resolveLayout(
            pixelSize: CGSize(width: cg.width, height: cg.height),
            iconMode: iconMode,
            recordedDisplaySizes: config.cgRecordedSizes,
            currentDevicePixelSize: devPx,
            currentDeviceScale: deviceScale
        )
    }

    private func previewSize(forPixelSize px: CGSize) -> CGSize {
        guard px.width > 0, px.height > 0 else {
            return CGSize(width: containerWidth, height: containerWidth)
        }
        let maxW = max(1, containerWidth)
        let maxH = max(1, deviceScreenPt.height * 0.54)
        let aspect = px.width / px.height
        if maxW / aspect <= maxH {
            return CGSize(width: maxW, height: maxW / aspect)
        }
        return CGSize(width: maxH * aspect, height: maxH)
    }

    // MARK: - 加载与保存

    @MainActor
    private func loadPickedPhoto(_ item: PhotosPickerItem) {
        isLoadingPhoto = true
        message = nil
        Task { @MainActor in
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    isLoadingPhoto = false
                    photoItem = nil
                    message = "读取相册图片失败，请换一张截图重试"
                    messageIsError = true
                    return
                }
                let normalized: UIImage? = await Task.detached(priority: .userInitiated) {
                    guard let rawImage = UIImage(data: data),
                          let up = Self.normalizeUp(rawImage) else {
                        return nil
                    }
                    TransparentBackgroundStore.saveSourceWallpaper(up)
                    return up
                }.value

                guard let normalized else {
                    isLoadingPhoto = false
                    photoItem = nil
                    message = "读取相册图片失败，请换一张截图重试"
                    messageIsError = true
                    return
                }
                selectedImage = normalized
                if let cg = normalized.cgImage {
                    let devPx = CGSize(
                        width: round(deviceScreenPt.width * deviceScale),
                        height: round(deviceScreenPt.height * deviceScale)
                    )
                    iconMode = HomeScreenLayoutMetrics.suggestedIconMode(
                        pixelSize: CGSize(width: cg.width, height: cg.height),
                        recordedDisplaySizes: config.cgRecordedSizes,
                        currentDevicePixelSize: devPx,
                        currentDeviceScale: deviceScale,
                        fallback: iconMode
                    )
                }
                isLoadingPhoto = false
                photoItem = nil
            } catch {
                isLoadingPhoto = false
                photoItem = nil
                message = "读取图片失败：\(error.localizedDescription)"
                messageIsError = true
            }
        }
    }

    nonisolated private static func normalizeUp(_ image: UIImage) -> UIImage? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        if image.imageOrientation == .up, let cg = image.cgImage,
           CGFloat(cg.width) == image.size.width, CGFloat(cg.height) == image.size.height {
            return image
        }
        let targetPx = image.cgImage.map { CGSize(width: $0.width, height: $0.height) } ?? image.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let drawSize: CGSize
        switch image.imageOrientation {
        case .left, .leftMirrored, .right, .rightMirrored:
            drawSize = CGSize(width: targetPx.height, height: targetPx.width)
        default:
            drawSize = targetPx
        }
        let renderer = UIGraphicsImageRenderer(size: drawSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: drawSize))
        }
    }

    @MainActor
    private func saveCurrentSlot(image: UIImage, cropRectPx: CGRect) {
        guard let cropped = TransparentBackgroundStore.cropImage(image, rectPx: cropRectPx) else {
            message = "裁剪失败，请确认截图清晰有效"
            messageIsError = true
            return
        }
        do {
            try TransparentBackgroundStore.save(
                cropped,
                familyRawValue: activeFamily.rawValue,
                slot: activeSlot,
                setAsDefault: true,
                iconMode: iconMode,
                nudgePt: nudgePt
            )
            refreshSavedState()
            message = "已保存 \(activeFamily.fullTitle)·\(activeSlot.label)，小组件将自动刷新"
            messageIsError = false
        } catch {
            message = "保存失败：\(error.localizedDescription)"
            messageIsError = true
        }
    }

    @MainActor
    private func generateAllSlots(image: UIImage, layout: HomeScreenGridLayout) {
        isBatchGenerating = true
        message = nil
        let capturedFamily = activeFamily
        let capturedSlot = activeSlot
        let capturedIconMode = iconMode
        let capturedNudge = nudgePt
        let existingDefaults = config.defaultSlots

        Task { @MainActor in
            do {
                let count = try await Task.detached(priority: .userInitiated) {
                    var batch: [(familyRawValue: String, slot: TransparentWidgetSlot, image: UIImage)] = []
                    var defaults: [String: TransparentWidgetSlot] = [:]

                    for fam in TransparentWidgetFamily.allCases {
                        for slot in fam.slots {
                            let rect = layout.cropRectPx(
                                familyKey: fam.rawValue,
                                slot: slot,
                                nudgePt: capturedNudge
                            )
                            guard let cropped = TransparentBackgroundStore.cropImage(image, rectPx: rect) else {
                                throw TransparentBackgroundError.cropFailed
                            }
                            batch.append((familyRawValue: fam.rawValue, slot: slot, image: cropped))
                        }
                        if fam == capturedFamily {
                            defaults[fam.rawValue] = capturedSlot
                        } else if existingDefaults[fam.rawValue] == nil {
                            defaults[fam.rawValue] = fam.defaultSlot
                        }
                    }

                    try TransparentBackgroundStore.writeBatchFiles(
                        batch,
                        defaultSlots: defaults,
                        iconMode: capturedIconMode,
                        nudgePt: capturedNudge
                    )
                    return batch.count
                }.value

                WidgetCenter.shared.reloadAllTimelines()
                isBatchGenerating = false
                refreshSavedState()
                message = "已生成全部 \(count) 个定位切片，并设 \(capturedFamily.fullTitle)·\(capturedSlot.label) 为当前默认"
                messageIsError = false
            } catch {
                isBatchGenerating = false
                message = "批量生成失败：\(error.localizedDescription)"
                messageIsError = true
            }
        }
    }

    private func refreshSavedState() {
        config = TransparentBackgroundStore.loadConfig()
        var map: [String: [TransparentWidgetSlot]] = [:]
        var legacy = Set<String>()
        for fam in TransparentWidgetFamily.allCases {
            map[fam.rawValue] = TransparentBackgroundStore.savedSlots(forFamilyKey: fam.rawValue)
            if TransparentBackgroundStore.hasLegacySlice(forFamilyKey: fam.rawValue) {
                legacy.insert(fam.rawValue)
            }
        }
        savedSlotsByFamily = map
        legacyFamilies = legacy
    }
}

/// 居中挖空圆角矩形的遮罩图形（配合 eoFill 实现选区透亮、周围压暗）
private struct CutoutScrimShape: Shape {
    let cutoutRect: CGRect
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRect(rect)
        path.addRoundedRect(
            in: cutoutRect,
            cornerSize: CGSize(width: cornerRadius, height: cornerRadius)
        )
        return path
    }
}
