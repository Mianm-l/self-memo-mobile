import SwiftUI
import PhotosUI

/// 透明背景配置:从相册选一张桌面截图,拖动虚线框对齐组件位置,裁出对应区块保存。
struct SlicePickerView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var photoItem: PhotosPickerItem?
    @State private var selectedImage: UIImage?
    @State private var activeKey: String = "systemMedium"
    @State private var offset: CGSize = .zero
    @State private var dragStart: CGSize?
    @State private var message: String?
    @State private var messageIsError = false
    @State private var savedKeys: Set<String> = []

    private let options: [(key: String, label: String)] = [
        ("systemSmall", "小"),
        ("systemMedium", "中"),
        ("systemLarge", "大"),
        ("systemExtraLargePortrait", "特大竖版"),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !TransparentBackgroundStore.isAppGroupAvailable {
                        Label("App Group 不可用,切片无法与小组件共享。重新用 Sideloadly 覆盖安装一次通常可恢复。", systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("使用方法")
                            .font(.headline)
                        Text("1. 回到桌面,把目标页面上的组件先移除,截一张完整截图(从相册选)\n2. 选好组件规格,拖动虚线框对齐到组件将来摆放的位置\n3. 保存后重新添加该尺寸的小组件,选背景样式=透明")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Label("从相册选择桌面截图", systemImage: "photo.on.rectangle.angled")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)

                    if let selectedImage {
                        cropSection(image: selectedImage)
                    }

                    savedSection

                    if let message {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(messageIsError ? Color.red : Color.green)
                    }
                }
                .padding()
            }
            .navigationTitle("透明背景")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    // MARK: - 裁剪区

    @ViewBuilder
    private func cropSection(image: UIImage) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                ForEach(options, id: \.key) { option in
                    Button {
                        withAnimation { activeKey = option.key; offset = .zero }
                    } label: {
                        Text(option.label)
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                activeKey == option.key ? Color.accentColor.opacity(0.18) : Color(uiColor: .tertiarySystemFill),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(activeKey == option.key ? Color.accentColor : .clear, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            GeometryReader { geo in
                let displayW = geo.size.width
                let displayH = displayW * image.size.height / image.size.width
                let crop = cropDisplaySize(displayW: displayW, displayH: displayH)
                let maxOffset = CGSize(
                    width: max(0, displayW - crop.width),
                    height: max(0, displayH - crop.height))

                ZStack(alignment: .topLeading) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: displayW, height: displayH)

                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.white.opacity(0.10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(Color.white, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                        )
                        .frame(width: crop.width, height: crop.height)
                        .offset(offset)
                        .gesture(
                            DragGesture()
                                .onChanged { value in
                                    if dragStart == nil { dragStart = offset }
                                    let base = dragStart ?? .zero
                                    offset = clamped(
                                        CGSize(
                                            width: base.width + value.translation.width,
                                            height: base.height + value.translation.height),
                                        maxOffset: maxOffset)
                                }
                                .onEnded { _ in dragStart = nil }
                        )
                }
                .frame(width: displayW, height: displayH)
            }
            .frame(height: cropHeightConstraint(for: image))
            .clipped()

            HStack {
                Button("保存切片") {
                    saveSlice(image: image)
                }
                .buttonStyle(.borderedProminent)
                Spacer()
                Button("移除此尺寸") {
                    TransparentBackgroundStore.remove(familyRawValue: activeKey)
                    refreshSavedKeys()
                    message = "已移除 \(activeLabel) 的切片"
                    messageIsError = false
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var activeLabel: String {
        options.first { $0.key == activeKey }?.label ?? activeKey
    }

    private var savedSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("已保存的切片")
                .font(.headline)
            if savedKeys.isEmpty {
                Text("暂无")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(options, id: \.key) { option in
                    if savedKeys.contains(option.key) {
                        HStack {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Text("\(option.label)组件")
                            Spacer()
                        }
                        .font(.subheadline)
                    }
                }
            }
        }
    }

    // MARK: - 几何计算

    private func cropDisplaySize(displayW: CGFloat, displayH: CGFloat) -> CGSize {
        let pt = TransparentBackgroundStore.widgetPtSize(familyRawValue: activeKey)
        let w = pt.width / TransparentBackgroundStore.screenPtSize.width * displayW
        let h = pt.height / TransparentBackgroundStore.screenPtSize.height * displayH
        return CGSize(width: w, height: h)
    }

    private func cropHeightConstraint(for image: UIImage) -> CGFloat {
        // 展示区高度上限:屏幕高度的 62%,超出则由 .clipped() 裁掉,滚动查看
        UIScreen.main.bounds.height * 0.62
    }

    private func clamped(_ size: CGSize, maxOffset: CGSize) -> CGSize {
        CGSize(
            width: min(max(0, size.width), maxOffset.width),
            height: min(max(0, size.height), maxOffset.height))
    }

    // MARK: - 保存

    private func saveSlice(image: UIImage) {
        let displayW = UIScreen.main.bounds.width
        let displayH = displayW * image.size.height / image.size.width
        let crop = cropDisplaySize(displayW: displayW, displayH: displayH)
        let pxPerPt = image.size.width / displayW

        let rect = CGRect(
            x: offset.width * pxPerPt,
            y: offset.height * pxPerPt,
            width: crop.width * pxPerPt,
            height: crop.height * pxPerPt)

        guard rect.origin.x >= 0, rect.origin.y >= 0,
              let cg = image.cgImage?.cropping(to: rect) else {
            message = "裁剪失败,请重新对齐"
            messageIsError = true
            return
        }
        let cropped = UIImage(cgImage: cg, scale: image.scale, orientation: image.imageOrientation)
        do {
            try TransparentBackgroundStore.save(cropped, familyRawValue: activeKey)
            refreshSavedKeys()
            message = "已保存 \(activeLabel) 切片,小组件会在下次刷新时使用"
            messageIsError = false
        } catch {
            message = "保存失败:\(error.localizedDescription)"
            messageIsError = true
        }
    }

    private func refreshSavedKeys() {
        savedKeys = Set(TransparentBackgroundStore.savedFamilyKeys())
    }
}
