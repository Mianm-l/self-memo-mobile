import PhotosUI
import SwiftUI
import UIKit

struct FoodPhotoQuickLogTarget: Identifiable {
    let id = UUID()
    let petID: UUID
    let mealSlot: MealSlot
    var autoStart: FoodScanAutoStart? = nil
}

private struct EditableRecognizedDraft: Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var category: FoodCategory
    var gramsText: String
    var kcalPer100gText: String
    var totalKcalText: String
    var proteinPctText: String
    var fatPctText: String
    var carbPctText: String
    var confidenceLabel: String
    var reason: String
    var isMacroExpanded: Bool = false

    init(from recognized: RecognizedFoodItem) {
        self.id = recognized.id
        self.name = recognized.name
        self.category = recognized.category
        self.gramsText = PetFeedingStore.formatGrams(recognized.grams)
        self.kcalPer100gText = PetFeedingStore.formatGrams(recognized.kcalPer100g)
        self.totalKcalText = PetFeedingStore.formatGrams(recognized.totalKcal)
        self.proteinPctText = PetFeedingStore.formatDecimal(recognized.proteinPct)
        self.fatPctText = PetFeedingStore.formatDecimal(recognized.fatPct)
        self.carbPctText = PetFeedingStore.formatDecimal(recognized.carbPct)
        self.confidenceLabel = recognized.confidenceLabel
        self.reason = recognized.reason
    }

    init(
        name: String = "",
        category: FoodCategory = .single,
        grams: Double = 30,
        kcalPer100g: Double = 130,
        proteinPct: Double = 18,
        fatPct: Double = 4,
        carbPct: Double = 2,
        confidenceLabel: String = "手动补充",
        reason: String = ""
    ) {
        self.name = name
        self.category = category
        self.gramsText = PetFeedingStore.formatGrams(grams)
        self.kcalPer100gText = PetFeedingStore.formatGrams(kcalPer100g)
        self.totalKcalText = PetFeedingStore.formatGrams(kcalPer100g * grams / 100.0)
        self.proteinPctText = PetFeedingStore.formatDecimal(proteinPct)
        self.fatPctText = PetFeedingStore.formatDecimal(fatPct)
        self.carbPctText = PetFeedingStore.formatDecimal(carbPct)
        self.confidenceLabel = confidenceLabel
        self.reason = reason
    }

    var parsedGrams: Double {
        Swift.max(0, Self.parseNumber(gramsText) ?? 0)
    }

    var parsedKcalPer100g: Double {
        Swift.max(0, Self.parseNumber(kcalPer100gText) ?? 0)
    }

    var parsedTotalKcal: Double {
        Swift.max(0, Self.parseNumber(totalKcalText) ?? (parsedKcalPer100g * parsedGrams / 100.0))
    }

    var parsedProteinPct: Double {
        Swift.max(0, Self.parseNumber(proteinPctText) ?? 0)
    }

    var parsedFatPct: Double {
        Swift.max(0, Self.parseNumber(fatPctText) ?? 0)
    }

    var parsedCarbPct: Double {
        Swift.max(0, Self.parseNumber(carbPctText) ?? 0)
    }

    func toOneTimeDraft(sharedNote: String) -> OneTimeFeedingDraft {
        let grams = parsedGrams
        let effectiveDensity: Double = {
            if parsedKcalPer100g > 0 {
                return parsedKcalPer100g
            }
            if grams > 0 && parsedTotalKcal > 0 {
                return parsedTotalKcal / grams * 100.0
            }
            return 0
        }()

        return OneTimeFeedingDraft(
            id: id,
            foodName: name.trimmingCharacters(in: .whitespacesAndNewlines),
            category: category,
            mode: .single,
            kcalPer100g: effectiveDensity,
            proteinPct: parsedProteinPct,
            fatPct: parsedFatPct,
            carbPct: parsedCarbPct,
            grams: grams,
            note: sharedNote
        )
    }

    static func parseNumber(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
    }
}

/// 拍照 / 识图估算食物类型、克重与大卡，单次记入进食记录（不加入进食项目库）
struct FoodPhotoQuickLogSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PetFeedingStore
    @ObservedObject private var visionStore = FoodVisionSettingsStore.shared

    let target: FoodPhotoQuickLogTarget
    var onLogged: (() -> Void)? = nil

    @State private var selectedPetID: UUID = UUID()
    @State private var mealSlot: MealSlot = .breakfast
    @State private var capturedImage: UIImage?
    @State private var userHint: String = ""
    @State private var sharedNote: String = ""
    @State private var draftItems: [EditableRecognizedDraft] = []
    @State private var recognitionResult: FoodPhotoRecognitionResult?
    @State private var isRecognizing = false
    @State private var cameraMessage: String?

    @State private var showingCameraPicker = false
    @State private var showingPhotoPicker = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showingVisionSettings = false
    @State private var showingImagePreview = false
    @State private var showingRawOCRText = false
    @State private var didInit = false
    @State private var didTriggerAutoStart = false

    @FocusState private var isKeyboardActive: Bool

    private static let cobaltBlue = AppTheme.brand
    private static let mintGreen = AppTheme.success
    private static let amberOrange = AppTheme.warning
    private static let quickGramsList: [Double] = [10, 15, 20, 30, 50, 80, 100]

    private var activePet: PetProfile? {
        store.pets.first(where: { $0.id == selectedPetID }) ?? store.activePet
    }

    private var validDrafts: [OneTimeFeedingDraft] {
        draftItems
            .map { $0.toOneTimeDraft(sharedNote: sharedNote) }
            .filter { !$0.foodName.isEmpty && $0.grams > 0 }
    }

    private var totalMetrics: (grams: Double, kcal: Double, proteinG: Double, fatG: Double, carbG: Double) {
        draftItems.reduce((0, 0, 0, 0, 0)) { acc, item in
            let g = item.parsedGrams
            let k = item.parsedTotalKcal
            let p = item.parsedProteinPct * g / 100.0
            let f = item.parsedFatPct * g / 100.0
            let c = item.parsedCarbPct * g / 100.0
            return (acc.0 + g, acc.1 + k, acc.2 + p, acc.3 + f, acc.4 + c)
        }
    }

    private var canSubmit: Bool {
        !isRecognizing && !validDrafts.isEmpty && validDrafts.count == draftItems.count
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if store.pets.count > 1 {
                        petSelectorSection
                    }

                    mealSlotSection
                    photoCaptureSection

                    if isRecognizing {
                        recognizingCard
                    } else if let result = recognitionResult {
                        recognitionStatusBanner(result)
                    }

                    if !draftItems.isEmpty {
                        recognizedItemsSection
                        noteInputSection
                        totalPreviewCard
                        submitButton
                    }
                }
                .padding()
            }
            .background(AppTheme.pageBackground)
            .navigationTitle("拍照识食记单次")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        Button {
                            showingVisionSettings = true
                        } label: {
                            Image(systemName: visionStore.isConfiguredAndEnabled ? "sparkles" : "gearshape")
                                .foregroundStyle(visionStore.isConfiguredAndEnabled ? Self.mintGreen : .primary)
                        }
                        .accessibilityLabel("视觉识图模型设置")

                        if !draftItems.isEmpty {
                            Button("记入") {
                                commitOneTimeLogs()
                            }
                            .fontWeight(.semibold)
                            .disabled(!canSubmit)
                        }
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { isKeyboardActive = false }
                }
            }
            .onAppear {
                initializeIfNeeded()
            }
            .fullScreenCover(isPresented: $showingCameraPicker) {
                CameraImagePicker { image in
                    cameraMessage = nil
                    Task {
                        // 拍照原图可能有几十 MB 像素，按识别和预览需要的尺寸降采样后再用
                        let prepared = await Task.detached(priority: .userInitiated) {
                            PetMedicalStore.downsampledImageForStorage(image, maxDimension: 3200)
                        }.value
                        capturedImage = prepared
                        await runRecognition(on: prepared, preferOnline: true)
                    }
                }
                .ignoresSafeArea()
            }
            .photosPicker(isPresented: $showingPhotoPicker, selection: $selectedPhotoItem, matching: .images)
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    // 按需要的尺寸直接解码，不先把整张原图读进内存；解码放后台
                    if let data = try? await newItem.loadTransferable(type: Data.self) {
                        let image = await Task.detached(priority: .userInitiated) {
                            PetMedicalStore.downsampledImage(from: data, maxDimension: 3200)
                        }.value
                        if let image {
                            capturedImage = image
                            cameraMessage = nil
                            await runRecognition(on: image, preferOnline: true)
                        } else {
                            cameraMessage = "读取相册图片失败，请换一张重试"
                        }
                    } else {
                        cameraMessage = "读取相册图片失败，请换一张重试"
                    }
                    selectedPhotoItem = nil
                }
            }
            .sheet(isPresented: $showingVisionSettings) {
                FoodVisionSettingsSheet {
                    if let image = capturedImage {
                        Task { await runRecognition(on: image, preferOnline: true) }
                    }
                }
            }
            .sheet(isPresented: $showingImagePreview) {
                if let image = capturedImage {
                    imagePreviewSheet(image)
                }
            }
            .sheet(isPresented: $showingRawOCRText) {
                rawOCRTextSheet
            }
        }
    }

    // MARK: - Top Selectors

    private var petSelectorSection: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.pets) { pet in
                    let isSelected = pet.id == selectedPetID
                    Button {
                        selectedPetID = pet.id
                    } label: {
                        Text("\(pet.species.emoji) \(pet.name)")
                            .appFont(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                isSelected ? Self.cobaltBlue.opacity(0.16) : AppTheme.cardBackground,
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(isSelected ? Self.cobaltBlue : Color.clear, lineWidth: 1.2)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var mealSlotSection: some View {
        HStack(spacing: 8) {
            ForEach(MealSlot.allCases) { slot in
                let isSelected = mealSlot == slot
                Button {
                    mealSlot = slot
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(slot.color)
                            .frame(width: 7, height: 7)
                        Text(slot.label)
                            .appFont(.caption.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(
                        isSelected ? Self.cobaltBlue.opacity(0.16) : AppTheme.cardBackground,
                        in: RoundedRectangle(cornerRadius: 10)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(isSelected ? Self.cobaltBlue : Color.clear, lineWidth: 1.2)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Photo Capture Section

    private var photoCaptureSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(visionStore.isConfiguredAndEnabled ? Self.mintGreen : Self.cobaltBlue)
                        .frame(width: 7, height: 7)
                    Text(visionStore.statusSummaryText)
                        .appFont(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button(visionStore.hasAPIKey ? "模型设置" : "配置大模型 →") {
                    showingVisionSettings = true
                }
                .appFont(.caption.weight(.semibold))
                .foregroundStyle(Self.cobaltBlue)
            }

            if let image = capturedImage {
                HStack(spacing: 12) {
                    Button {
                        showingImagePreview = true
                    } label: {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 82, height: 82)
                            .clipShape(RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
                                    .strokeBorder(Color(uiColor: .separator).opacity(0.4), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Button {
                                launchCamera()
                            } label: {
                                Label("重拍", systemImage: "camera.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isRecognizing)

                            Button {
                                showingPhotoPicker = true
                            } label: {
                                Label("换图", systemImage: "photo.on.rectangle")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isRecognizing)
                        }

                        HStack(spacing: 6) {
                            TextField("补充提示（如：半块鸡胸、碗12cm）", text: $userHint)
                                .appFont(.caption)
                                .textFieldStyle(.roundedBorder)
                                .focused($isKeyboardActive)

                            Button("重识") {
                                isKeyboardActive = false
                                Task { await runRecognition(on: image, preferOnline: true) }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .appFont(.caption.weight(.semibold))
                            .disabled(isRecognizing)
                        }
                    }
                }
            } else {
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        Button {
                            launchCamera()
                        } label: {
                            Label("拍照识食", systemImage: "camera.fill")
                                .appFont(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isRecognizing)

                        Button {
                            showingPhotoPicker = true
                        } label: {
                            Label("相册选图", systemImage: "photo.on.rectangle")
                                .appFont(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                        }
                        .buttonStyle(.bordered)
                        .disabled(isRecognizing)
                    }

                    Text("拍下食物（可连同电子秤或包装一起拍），自动识别品类、估算克重并计算大卡；仅本次单次记入，不加进「进食项目」库。")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)

                    if draftItems.isEmpty {
                        Button("不拍照，直接手动录一条单次食物") {
                            draftItems = [EditableRecognizedDraft()]
                        }
                        .appFont(.caption.weight(.semibold))
                        .foregroundStyle(Self.cobaltBlue)
                    }
                }
            }

            if let cameraMessage {
                Label(cameraMessage, systemImage: "exclamationmark.triangle.fill")
                    .appFont(.caption)
                    .foregroundStyle(Self.amberOrange)
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    // MARK: - Recognition Status

    private var recognizingCard: some View {
        HStack(spacing: 12) {
            ProgressView()
            VStack(alignment: .leading, spacing: 2) {
                Text(visionStore.isConfiguredAndEnabled ? "正在调用视觉大模型识别食物与估重…" : "正在本地离线识别食物与秤面克重…")
                    .appFont(.subheadline.weight(.semibold))
                Text("完成后可直接微调克重、热量或拆分多份食物")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    @ViewBuilder
    private func recognitionStatusBanner(_ result: FoodPhotoRecognitionResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: result.engine.isOnline ? "sparkles" : "iphone")
                    .appFont(.caption.weight(.bold))
                    .foregroundStyle(result.engine.isOnline ? Self.mintGreen : Self.cobaltBlue)
                Text(result.engine.badgeTitle)
                    .appFont(.caption.weight(.bold))
                    .foregroundStyle(result.engine.isOnline ? Self.mintGreen : Self.cobaltBlue)

                if let scale = result.detectedScaleGrams {
                    Text("读取克重 \(PetFeedingStore.formatGrams(scale))g")
                        .appFont(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Self.mintGreen)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Self.mintGreen.opacity(0.14), in: Capsule())
                }

                Spacer()

                if !result.rawOCRText.isEmpty {
                    Button("识别文字") {
                        showingRawOCRText = true
                    }
                    .appFont(.caption2.weight(.semibold))
                }
            }

            Text(result.summaryText)
                .appFont(.caption)
                .foregroundStyle(.secondary)

            if let fallback = result.fallbackReason {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "wifi.exclamationmark")
                        .appFont(.caption)
                        .foregroundStyle(Self.amberOrange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("在线识图失败，已自动降级纯本地识别：\(fallback)")
                            .appFont(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 12) {
                            if let image = capturedImage {
                                Button("重试在线") {
                                    Task { await runRecognition(on: image, preferOnline: true) }
                                }
                                .appFont(.caption.weight(.semibold))
                            }
                            Button("检查模型设置") {
                                showingVisionSettings = true
                            }
                            .appFont(.caption.weight(.semibold))
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Self.amberOrange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            } else if !result.engine.isOnline && !visionStore.isConfiguredAndEnabled {
                HStack {
                    Text("需要看图直接估重或拆分多菜？可配置视觉大模型 API")
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("去配置") {
                        showingVisionSettings = true
                    }
                    .appFont(.caption2.weight(.semibold))
                    .foregroundStyle(Self.cobaltBlue)
                }
            }

            if let warning = result.petSafetyWarning {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(warning)
                        .appFont(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(12)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
    }

    // MARK: - Recognized Items Editor

    private var recognizedItemsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("识别食物清单（可微调/拆分）")
                    .appFont(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        draftItems.append(EditableRecognizedDraft())
                    }
                } label: {
                    Label("拆分/加一项", systemImage: "plus.circle.fill")
                        .appFont(.caption.weight(.semibold))
                }
            }

            ForEach(Array(draftItems.enumerated()), id: \.element.id) { index, item in
                draftItemCard(item, index: index)
            }
        }
    }

    private func draftItemCard(_ item: EditableRecognizedDraft, index: Int) -> some View {
        let candidates = recognitionResult?.alternativeCandidates ?? FoodCalorieReferenceCatalog.quickSuggestionEntries()

        return VStack(alignment: .leading, spacing: 10) {
            // 顶部标题、分类选择器与删除按钮
            HStack(spacing: 8) {
                Text(draftItems.count > 1 ? "食物 \(index + 1)" : "识别食物")
                    .appFont(.caption.weight(.bold))
                    .foregroundStyle(.secondary)

                Text(item.confidenceLabel)
                    .appFont(.caption2.weight(.medium))
                    .foregroundStyle(Self.cobaltBlue)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Self.cobaltBlue.opacity(0.12), in: Capsule())

                Spacer()

                Menu {
                    ForEach(FoodCategory.allCases) { cat in
                        Button {
                            updateItem(id: item.id) { $0.category = cat }
                        } label: {
                            if item.category == cat {
                                Label(cat.label, systemImage: "checkmark")
                            } else {
                                Text(cat.label)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        FoodCategoryBadge(category: item.category)
                        Image(systemName: "chevron.down")
                            .appFont(.system(size: 8, weight: .bold))
                            .foregroundStyle(item.category.color)
                    }
                }

                if draftItems.count > 1 {
                    Button(role: .destructive) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            draftItems.removeAll { $0.id == item.id }
                        }
                    } label: {
                        Image(systemName: "trash")
                            .appFont(.caption)
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                }
            }

            // 食物名称输入框
            TextField("输入食物名称（如：水煮鸡胸肉）", text: Binding(
                get: { item.name },
                set: { newVal in
                    updateItem(id: item.id) { $0.name = newVal }
                }
            ))
            .appFont(.subheadline.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
            .focused($isKeyboardActive)

            if !item.reason.isEmpty {
                Text(item.reason)
                    .appFont(.caption2)
                    .foregroundStyle(.secondary)
            }

            // 克重与本次大卡联动编辑
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("克重 (g)")
                        .appFont(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 6) {
                        Button {
                            adjustGrams(id: item.id, delta: -5)
                        } label: {
                            Text("-5")
                                .appFont(.caption.weight(.bold).monospacedDigit())
                                .frame(width: 30, height: 32)
                                .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)

                        TextField("0", text: Binding(
                            get: { item.gramsText },
                            set: { updateGrams(id: item.id, text: $0) }
                        ))
                        .keyboardType(.decimalPad)
                        .appFont(.headline.weight(.bold).monospacedDigit())
                        .multilineTextAlignment(.center)
                        .focused($isKeyboardActive)

                        Text("g")
                            .appFont(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        Button {
                            adjustGrams(id: item.id, delta: 5)
                        } label: {
                            Text("+5")
                                .appFont(.caption.weight(.bold).monospacedDigit())
                                .frame(width: 30, height: 32)
                                .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("本份热量 (kcal)")
                        .appFont(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 4) {
                        TextField("0", text: Binding(
                            get: { item.totalKcalText },
                            set: { updateTotalKcal(id: item.id, text: $0) }
                        ))
                        .keyboardType(.decimalPad)
                        .appFont(.headline.weight(.bold).monospacedDigit())
                        .foregroundStyle(Self.cobaltBlue)
                        .multilineTextAlignment(.trailing)
                        .focused($isKeyboardActive)

                        Text("kcal")
                            .appFont(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 10)
                    .background(Self.cobaltBlue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }
                .frame(width: 126)
            }

            // 快捷克重按钮
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Self.quickGramsList, id: \.self) { g in
                        let selected = abs(item.parsedGrams - g) < 0.05
                        Button {
                            setGrams(id: item.id, grams: g)
                            isKeyboardActive = false
                        } label: {
                            Text("\(Int(g))g")
                                .appFont(.caption2.weight(.semibold).monospacedDigit())
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(
                                    selected ? Self.cobaltBlue.opacity(0.16) : Color(uiColor: .tertiarySystemFill),
                                    in: Capsule()
                                )
                                .foregroundStyle(selected ? Self.cobaltBlue : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // 密度与三大营养素行（支持展开微调每100g指标）
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("每100g: \(Int(item.parsedKcalPer100g.rounded())) kcal · 蛋白 \(PetFeedingStore.formatDecimal(item.parsedProteinPct))g · 脂肪 \(PetFeedingStore.formatDecimal(item.parsedFatPct))g · 碳水 \(PetFeedingStore.formatDecimal(item.parsedCarbPct))g")
                        .appFont(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button(item.isMacroExpanded ? "收起" : "调密度/营养") {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            updateItem(id: item.id) { $0.isMacroExpanded.toggle() }
                        }
                    }
                    .appFont(.caption2.weight(.semibold))
                    .foregroundStyle(Self.cobaltBlue)
                }

                if item.isMacroExpanded {
                    HStack(spacing: 8) {
                        compactDecimalField(
                            title: "kcal/100g",
                            text: Binding(
                                get: { item.kcalPer100gText },
                                set: { updateDensity(id: item.id, text: $0) }
                            )
                        )
                        compactDecimalField(
                            title: "蛋白%",
                            text: Binding(
                                get: { item.proteinPctText },
                                set: { val in updateItem(id: item.id) { $0.proteinPctText = val } }
                            )
                        )
                        compactDecimalField(
                            title: "脂肪%",
                            text: Binding(
                                get: { item.fatPctText },
                                set: { val in updateItem(id: item.id) { $0.fatPctText = val } }
                            )
                        )
                        compactDecimalField(
                            title: "碳水%",
                            text: Binding(
                                get: { item.carbPctText },
                                set: { val in updateItem(id: item.id) { $0.carbPctText = val } }
                            )
                        )
                    }
                }
            }

            // 本地模式或低置信时展示常见食物一键替换
            if item.confidenceLabel != "高" && !candidates.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("快速替换常见食物（仅用于本次计算）")
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(candidates) { cand in
                                Button {
                                    applyCandidate(cand, to: item.id)
                                    isKeyboardActive = false
                                } label: {
                                    Text("\(cand.name) · \(Int(cand.kcalPer100g))")
                                        .appFont(.caption2.weight(.medium))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 5)
                                        .background(
                                            item.name == cand.name ? Self.mintGreen.opacity(0.16) : Color(uiColor: .tertiarySystemGroupedBackground),
                                            in: Capsule()
                                        )
                                        .overlay(
                                            Capsule().strokeBorder(item.name == cand.name ? Self.mintGreen : .clear, lineWidth: 1)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private func compactDecimalField(title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .appFont(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            TextField("0", text: text)
                .keyboardType(.decimalPad)
                .appFont(.caption.weight(.semibold).monospacedDigit())
                .multilineTextAlignment(.center)
                .padding(.vertical, 6)
                .padding(.horizontal, 4)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
                .focused($isKeyboardActive)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Note & Summary Preview

    private var noteInputSection: some View {
        HStack {
            Text("备注")
                .appFont(.subheadline)
                .foregroundStyle(.secondary)
            TextField("可选（如：拍照单次记入 / 临时加餐）", text: $sharedNote)
                .appFont(.subheadline)
                .multilineTextAlignment(.trailing)
                .focused($isKeyboardActive)
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
    }

    private var totalPreviewCard: some View {
        let m = totalMetrics
        let pet = activePet
        let petName = pet?.name ?? ""
        let targetKcal = pet?.dailyTargetKcal ?? 0
        let baselineKcal = store.summary(for: selectedPetID, on: store.selectedDate).totalKcal
        let projectedTotal = baselineKcal + m.kcal

        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(petName.isEmpty ? "本次单次进食合计" : "本次单次进食合计 (\(petName))")
                    .appFont(.caption.weight(.semibold))
                Spacer()
                Text("\(PetFeedingStore.formatDecimal(m.kcal)) kcal")
                    .appFont(.title3.weight(.bold).monospacedDigit())
                    .foregroundStyle(Self.cobaltBlue)
            }

            HStack {
                Text("共 \(draftItems.count) 项 · \(PetFeedingStore.formatGrams(m.grams))g")
                Spacer()
                Text("蛋白 \(PetFeedingStore.formatDecimal(m.proteinG))g · 脂肪 \(PetFeedingStore.formatDecimal(m.fatG))g · 碳水 \(PetFeedingStore.formatDecimal(m.carbG))g")
            }
            .appFont(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

            if targetKcal > 0 {
                let ratio = projectedTotal / targetKcal
                let statusText: String = {
                    if ratio >= 0.90 && ratio <= 1.10 {
                        return "刚好达标"
                    }
                    if ratio > 1.10 {
                        return "超出 \(Int((projectedTotal - targetKcal).rounded())) kcal"
                    }
                    return "还差 \(Int(Swift.max(0, targetKcal - projectedTotal).rounded())) kcal"
                }()
                let statusColor: Color = {
                    if ratio >= 0.90 && ratio <= 1.10 { return Self.mintGreen }
                    if ratio > 1.10 { return Self.amberOrange }
                    return .secondary
                }()

                Divider()
                HStack {
                    Text("记入后当日 \(Int(projectedTotal.rounded())) / \(Int(targetKcal.rounded())) kcal")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(statusText)
                        .fontWeight(.semibold)
                        .foregroundStyle(statusColor)
                }
                .appFont(.caption.monospacedDigit())
            }

            Label("仅本次单次记入进食记录，不会添加到「进食项目」库", systemImage: "checkmark.shield")
                .appFont(.caption2.weight(.semibold))
                .foregroundStyle(Self.mintGreen)
                .padding(.top, 2)
        }
        .padding(14)
        .background(Self.cobaltBlue.opacity(0.10), in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
                .strokeBorder(Self.cobaltBlue.opacity(0.28), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var submitButton: some View {
        let petName = activePet?.name ?? ""
        let kcalInt = Int(totalMetrics.kcal.rounded())
        VStack(spacing: 6) {
            Button {
                commitOneTimeLogs()
            } label: {
                Text("单次记入 \(petName) 的\(mealSlot.label)（\(kcalInt) kcal）")
                    .appFont(.subheadline.weight(.bold).monospacedDigit())
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!canSubmit)

            if !canSubmit && !isRecognizing && !draftItems.isEmpty {
                Text("请确保每项食物都已填写名称且克重大于 0g")
                    .appFont(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Supporting Sheets

    private func imagePreviewSheet(_ image: UIImage) -> some View {
        NavigationStack {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
                .navigationTitle("食物照片预览")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { showingImagePreview = false }
                    }
                }
        }
    }

    private var rawOCRTextSheet: some View {
        NavigationStack {
            ScrollView {
                Text(recognitionResult?.rawOCRText ?? "暂无识别文本")
                    .appFont(.footnote.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding()
            }
            .navigationTitle("图中文字识别结果")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showingRawOCRText = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - Actions & Sync Helpers

    private func initializeIfNeeded() {
        guard !didInit else { return }
        didInit = true
        selectedPetID = target.petID
        mealSlot = target.mealSlot

        if let auto = target.autoStart, !didTriggerAutoStart {
            didTriggerAutoStart = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                if auto == .camera {
                    launchCamera()
                } else {
                    showingPhotoPicker = true
                }
            }
        }
    }

    private func launchCamera() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            cameraMessage = "当前设备无法调用相机，请使用右侧「相册选图」"
            return
        }
        cameraMessage = nil
        showingCameraPicker = true
    }

    @MainActor
    private func runRecognition(on image: UIImage, preferOnline: Bool) async {
        isRecognizing = true
        defer { isRecognizing = false }

        let result = await FoodPhotoRecognizer.recognize(
            image: image,
            pet: activePet,
            existingFoods: store.foods,
            userHint: userHint,
            settings: visionStore.settings,
            apiKey: visionStore.apiKey,
            preferOnline: preferOnline
        )

        recognitionResult = result
        draftItems = result.items.map { EditableRecognizedDraft(from: $0) }
    }

    private func updateItem(id: UUID, transform: (inout EditableRecognizedDraft) -> Void) {
        guard let idx = draftItems.firstIndex(where: { $0.id == id }) else { return }
        transform(&draftItems[idx])
    }

    private func updateGrams(id: UUID, text: String) {
        updateItem(id: id) { item in
            item.gramsText = text
            let g = Swift.max(0, EditableRecognizedDraft.parseNumber(text) ?? 0)
            let d = item.parsedKcalPer100g
            item.totalKcalText = PetFeedingStore.formatGrams(d * g / 100.0)
        }
    }

    private func adjustGrams(id: UUID, delta: Double) {
        guard let idx = draftItems.firstIndex(where: { $0.id == id }) else { return }
        let next = Swift.max(1, draftItems[idx].parsedGrams + delta)
        setGrams(id: id, grams: next)
    }

    private func setGrams(id: UUID, grams: Double) {
        updateItem(id: id) { item in
            let safeG = Swift.max(0.5, grams)
            item.gramsText = PetFeedingStore.formatGrams(safeG)
            item.totalKcalText = PetFeedingStore.formatGrams(item.parsedKcalPer100g * safeG / 100.0)
        }
    }

    private func updateDensity(id: UUID, text: String) {
        updateItem(id: id) { item in
            item.kcalPer100gText = text
            let d = Swift.max(0, EditableRecognizedDraft.parseNumber(text) ?? 0)
            item.totalKcalText = PetFeedingStore.formatGrams(d * item.parsedGrams / 100.0)
        }
    }

    private func updateTotalKcal(id: UUID, text: String) {
        updateItem(id: id) { item in
            item.totalKcalText = text
            let total = Swift.max(0, EditableRecognizedDraft.parseNumber(text) ?? 0)
            let g = item.parsedGrams
            if g > 0 {
                let density = total / g * 100.0
                item.kcalPer100gText = PetFeedingStore.formatGrams(density)
            }
        }
    }

    private func applyCandidate(_ candidate: FoodCalorieReferenceEntry, to id: UUID) {
        updateItem(id: id) { item in
            item.name = candidate.name
            item.category = candidate.category
            item.kcalPer100gText = PetFeedingStore.formatGrams(candidate.kcalPer100g)
            item.proteinPctText = PetFeedingStore.formatDecimal(candidate.proteinPct)
            item.fatPctText = PetFeedingStore.formatDecimal(candidate.fatPct)
            item.carbPctText = PetFeedingStore.formatDecimal(candidate.carbPct)
            let grams = item.parsedGrams > 0 ? item.parsedGrams : candidate.defaultServingGrams
            item.gramsText = PetFeedingStore.formatGrams(grams)
            item.totalKcalText = PetFeedingStore.formatGrams(candidate.kcalPer100g * grams / 100.0)
            item.confidenceLabel = "已选模板"
            if let warn = candidate.safetyWarning {
                item.reason = warn
            }
        }
    }

    private func commitOneTimeLogs() {
        let drafts = validDrafts
        guard !drafts.isEmpty else { return }
        store.addOneTimeLogEntries(
            petID: selectedPetID,
            date: store.selectedDate,
            mealSlot: mealSlot,
            items: drafts
        )
        dismiss()
        onLogged?()
    }
}
