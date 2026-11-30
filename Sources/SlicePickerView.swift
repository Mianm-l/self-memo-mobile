import SwiftUI
import PhotosUI

/// 透明背景配置:从相册选一张桌面截图,拖动虚线框对齐组件位置,裁出对应区块保存。
struct SlicePickerView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var photoItem: PhotosPickerItem?
    @State private var selectedImage: UIImage?
    @State private var isLoadingPhoto = false
    @State private var activeKey: String = "systemMedium"
    @State private var offset: CGSize = .zero
    @State private var dragStart: CGSize?
    @State private var containerWidth: CGFloat = max(1, UIScreen.main.bounds.width - 32)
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
                        Label("App Group 不可用，切片无法与小组件共享。使用免费 Apple ID 通过 AltStore 侧载时，系统通常会移除 App Group 权限。", systemImage: "exclamationmark.triangle")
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
                        Label(selectedImage == nil ? "从相册选择桌面截图" : "重新选择桌面截图", systemImage: "photo.on.rectangle.angled")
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

                    if isLoadingPhoto {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("正在加载截图...")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }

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
            .onAppear {
                refreshSavedKeys()
            }
            .onChange(of: photoItem) { _, newItem in
                guard let newItem else { return }
                loadPickedPhoto(newItem)
            }
        }
    }

    // MARK: - 裁剪区

    @ViewBuilder
    private func cropSection(image: UIImage) -> some View {
        let preview = previewSize(for: image)
        let crop = cropDisplaySize(for: preview)
        let maxOffset = CGSize(
            width: max(0, preview.width - crop.width),
            height: max(0, preview.height - crop.height))

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                ForEach(options, id: \.key) { option in
                    Button {
                        withAnimation {
                            activeKey = option.key
                            offset = .zero
                            dragStart = nil
                        }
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

            HStack {
                Spacer(minLength: 0)
                ZStack(alignment: .topLeading) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: preview.width, height: preview.height)

                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.white.opacity(0.10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(Color.white, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                        )
                        .frame(width: crop.width, height: crop.height)
                        .contentShape(Rectangle())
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
                .frame(width: preview.width, height: preview.height)
                Spacer(minLength: 0)
            }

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

    private var currentScreenPtSize: CGSize {
        let bounds = UIScreen.main.bounds.size
        if bounds.width > 0, bounds.height > 0 {
            return bounds
        }
        return TransparentBackgroundStore.screenPtSize
    }

    private func previewSize(for image: UIImage) -> CGSize {
        guard image.size.width > 0, image.size.height > 0 else {
            return CGSize(width: containerWidth, height: containerWidth)
        }
        let maxW = max(1, containerWidth)
        let maxH = max(1, currentScreenPtSize.height * 0.56)
        let aspect = image.size.width / image.size.height
        if maxW / aspect <= maxH {
            return CGSize(width: maxW, height: maxW / aspect)
        }
        return CGSize(width: maxH * aspect, height: maxH)
    }

    private func cropDisplaySize(for preview: CGSize) -> CGSize {
        let pt = TransparentBackgroundStore.widgetPtSize(familyRawValue: activeKey)
        let screen = currentScreenPtSize
        let w = min(preview.width, pt.width / screen.width * preview.width)
        let h = min(preview.height, pt.height / screen.height * preview.height)
        return CGSize(width: w, height: h)
    }

    private func clamped(_ size: CGSize, maxOffset: CGSize) -> CGSize {
        CGSize(
            width: min(max(0, size.width), maxOffset.width),
            height: min(max(0, size.height), maxOffset.height))
    }

    // MARK: - 加载与保存

    private func loadPickedPhoto(_ item: PhotosPickerItem) {
        isLoadingPhoto = true
        message = nil
        Task {
            do {
                guard let data = try await item.loadTransferable(type: Data.self),
                      let rawImage = UIImage(data: data),
                      let normalized = normalizeUp(rawImage) else {
                    await MainActor.run {
                        isLoadingPhoto = false
                        photoItem = nil
                        message = "读取相册图片失败，请换一张截图重试"
                        messageIsError = true
                    }
                    return
                }
                await MainActor.run {
                    selectedImage = normalized
                    offset = .zero
                    dragStart = nil
                    isLoadingPhoto = false
                    photoItem = nil
                }
            } catch {
                await MainActor.run {
                    isLoadingPhoto = false
                    photoItem = nil
                    message = "读取图片失败：\(error.localizedDescription)"
                    messageIsError = true
                }
            }
        }
    }

    private func normalizeUp(_ image: UIImage) -> UIImage? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        if image.imageOrientation == .up, image.cgImage != nil {
            return image
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }

    private func saveSlice(image: UIImage) {
        guard let cg = image.cgImage, cg.width > 0, cg.height > 0 else {
            message = "裁剪失败，请重新选择截图"
            messageIsError = true
            return
        }
        let preview = previewSize(for: image)
        let crop = cropDisplaySize(for: preview)
        let scaleX = CGFloat(cg.width) / preview.width
        let scaleY = CGFloat(cg.height) / preview.height

        let maxW = CGFloat(cg.width)
        let maxH = CGFloat(cg.height)
        let cropW = min(max(1, round(crop.width * scaleX)), maxW)
        let cropH = min(max(1, round(crop.height * scaleY)), maxH)
        let cropX = min(max(0, floor(offset.width * scaleX)), maxW - cropW)
        let cropY = min(max(0, floor(offset.height * scaleY)), maxH - cropH)

        let rect = CGRect(x: cropX, y: cropY, width: cropW, height: cropH)
        guard let croppedCG = cg.cropping(to: rect) else {
            message = "裁剪失败，请重新对齐"
            messageIsError = true
            return
        }
        let cropped = UIImage(cgImage: croppedCG, scale: image.scale, orientation: .up)
        do {
            try TransparentBackgroundStore.save(cropped, familyRawValue: activeKey)
            refreshSavedKeys()
            message = "已保存 \(activeLabel) 切片，小组件会在下次刷新时使用"
            messageIsError = false
        } catch {
            message = "保存失败：\(error.localizedDescription)"
            messageIsError = true
        }
    }

    private func refreshSavedKeys() {
        savedKeys = Set(TransparentBackgroundStore.savedFamilyKeys())
    }
}
