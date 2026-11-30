import PhotosUI
import SwiftUI
import UIKit

enum FoodLibraryFilter: String, CaseIterable, Identifiable {
    case all
    case cat
    case dog
    case single

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "全部"
        case .cat: return "🐱 猫用/通用"
        case .dog: return "🐶 狗用/通用"
        case .single: return "🥩 单一原料"
        }
    }
}

enum FoodScanAutoStart: String {
    case camera
    case photoLibrary
}

enum FoodEditorTarget: Identifiable {
    case create(defaultSpecies: PetSpecies?, autoScan: FoodScanAutoStart?)
    case edit(FoodItem)

    var id: String {
        switch self {
        case .create(let sp, let scan):
            return "create-\(sp?.rawValue ?? "any")-\(scan?.rawValue ?? "manual")"
        case .edit(let item):
            return item.id.uuidString
        }
    }
}

/// 设定进食项目库：统一管理配方粮（按粗蛋白/粗脂肪比例）与水煮/蒸制单一原料
struct FoodLibraryView: View {
    @ObservedObject var store: PetFeedingStore
    @State private var filter: FoodLibraryFilter = .all
    @State private var editorTarget: FoodEditorTarget?
    @State private var pendingDeleteFood: FoodItem?

    private var filteredFoods: [FoodItem] {
        store.foods.filter { item in
            switch filter {
            case .all: return true
            case .cat: return item.suitableFor == .cat || item.suitableFor == .both
            case .dog: return item.suitableFor == .dog || item.suitableFor == .both
            case .single: return item.mode == .single
            }
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                filterStrip

                if filteredFoods.isEmpty {
                    ContentUnavailableView {
                        Label("暂无匹配的进食项目", systemImage: "tray")
                    } description: {
                        Text("点击右上角「+ 新建」添加猫粮、狗粮或单一原料")
                    } actions: {
                        Button("拍照识别包装") {
                            editorTarget = .create(defaultSpecies: store.activePet?.species, autoScan: .camera)
                        }
                        .buttonStyle(.borderedProminent)

                        Button("手动新建项目") {
                            editorTarget = .create(defaultSpecies: store.activePet?.species, autoScan: nil)
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.top, 24)
                } else {
                    ForEach(filteredFoods) { item in
                        foodCard(item)
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("设定进食项目")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    editorTarget = .create(defaultSpecies: store.activePet?.species, autoScan: .camera)
                } label: {
                    Label("拍照识别", systemImage: "camera.viewfinder")
                }

                Button {
                    editorTarget = .create(defaultSpecies: store.activePet?.species, autoScan: nil)
                } label: {
                    Label("新建", systemImage: "plus")
                }
            }
        }
        .sheet(item: $editorTarget) { target in
            FoodEditorSheet(store: store, target: target)
        }
        .alert("删除进食项目？", isPresented: Binding(
            get: { pendingDeleteFood != nil },
            set: { if !$0 { pendingDeleteFood = nil } }
        )) {
            Button("删除", role: .destructive) {
                if let item = pendingDeleteFood {
                    store.deleteFood(id: item.id)
                }
                pendingDeleteFood = nil
            }
            Button("取消", role: .cancel) {
                pendingDeleteFood = nil
            }
        } message: {
            Text("删除「\(pendingDeleteFood?.name ?? "")」不会影响过去已经记录的每日热量数据。")
        }
    }

    private var filterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(FoodLibraryFilter.allCases) { option in
                    let isSelected = filter == option
                    Button {
                        filter = option
                    } label: {
                        Text(option == .all ? "\(option.label) (\(store.foods.count))" : option.label)
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                isSelected ? Color(hex: "#2563EB").opacity(0.16) : Color(uiColor: .secondarySystemGroupedBackground),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(isSelected ? Color(hex: "#2563EB") : Color(uiColor: .separator).opacity(0.3), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func foodCard(_ item: FoodItem) -> some View {
        let nut = item.nutrition
        let formulaBadge = item.mode == .single ? "单一原料直算" : item.formulaType.shortBadge
        let macroText: String = {
            if item.mode == .single {
                let base = "每100g: 蛋白 \(PetFeedingStore.formatDecimal(nut.proteinPct))g · 脂肪 \(PetFeedingStore.formatDecimal(nut.fatPct))g"
                return item.note.isEmpty ? base : "\(base) · \(item.note)"
            }
            if item.isDryMatterBasis {
                return "干物质 蛋白 \(PetFeedingStore.formatDecimal(item.proteinPct))% · 脂肪 \(PetFeedingStore.formatDecimal(item.fatPct))% · 水分 \(PetFeedingStore.formatDecimal(item.moisturePct))%"
            }
            return "粗蛋白 \(PetFeedingStore.formatDecimal(item.proteinPct))% · 粗脂肪 \(PetFeedingStore.formatDecimal(item.fatPct))% · NFE \(PetFeedingStore.formatDecimal(nut.nfePct))%"
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(item.category.color)
                            .frame(width: 9, height: 9)
                        Text(item.name)
                            .font(.subheadline.weight(.bold))
                            .lineLimit(1)
                    }

                    HStack(spacing: 6) {
                        Text("\(item.suitableFor.emoji) \(item.suitableFor.label)")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())

                        Text(formulaBadge)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())

                        if item.mode == .ratio && item.isDryMatterBasis {
                            Text("干物质折算")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(Color(hex: "#10B981"))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color(hex: "#10B981").opacity(0.14), in: Capsule())
                        }
                    }

                    Text(macroText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(Int(nut.kcalPer100g.rounded())) kcal")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(Color(hex: "#2563EB"))
                    Text("每 100g")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            HStack {
                if item.servingGrams > 0 {
                    let label = item.servingLabel.isEmpty ? "1份" : item.servingLabel
                    let kcal = nut.kcalPer100g * item.servingGrams / 100.0
                    Text("常用：\(label) (\(PetFeedingStore.formatGrams(item.servingGrams))g = \(Int(kcal.rounded())) kcal)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text(item.category.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(spacing: 8) {
                    Button("删除", role: .destructive) {
                        pendingDeleteFood = item
                    }
                    .buttonStyle(.bordered)

                    Button("编辑") {
                        editorTarget = .edit(item)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .font(.caption.weight(.semibold))
                .controlSize(.small)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}

/// 新建 / 编辑进食项目弹窗（支持粗蛋白/粗脂肪比例自动换算 & 水煮/蒸制单一原料模板）
struct FoodEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PetFeedingStore
    let target: FoodEditorTarget
    var onSaved: ((FoodItem) -> Void)? = nil

    @State private var name: String = ""
    @State private var suitableFor: FoodSuitability = .cat
    @State private var category: FoodCategory = .dry
    @State private var mode: FoodCalculationMode = .ratio
    @State private var formulaType: RatioFormulaType = .modifiedAtwater
    @State private var isDryMatterBasis: Bool = false

    @State private var proteinText: String = "40.0"
    @State private var fatText: String = "20.0"
    @State private var fiberText: String = "3.0"
    @State private var ashText: String = "8.0"
    @State private var moistureText: String = "10.0"
    @State private var manualKcalText: String = "380"

    @State private var directKcalText: String = "133"
    @State private var directCarbText: String = "0"

    @State private var servingLabel: String = ""
    @State private var servingGramsText: String = ""
    @State private var note: String = ""

    @State private var showingCameraPicker = false
    @State private var showingPhotoPicker = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isRecognizingOCR = false
    @State private var ocrMessage: String?
    @State private var ocrMessageIsError = false
    @State private var ocrRawText: String = ""
    @State private var showingRawTextSheet = false
    @State private var didTriggerAutoScan = false

    @FocusState private var isKeyboardActive: Bool

    private var existingItem: FoodItem? {
        if case .edit(let item) = target { return item }
        return nil
    }

    private var previewItem: FoodItem {
        FoodItem(
            id: existingItem?.id ?? UUID(),
            name: name,
            suitableFor: suitableFor,
            category: category,
            mode: mode,
            formulaType: formulaType,
            isDryMatterBasis: isDryMatterBasis,
            proteinPct: parseNumber(proteinText) ?? 0,
            fatPct: parseNumber(fatText) ?? 0,
            fiberPct: parseNumber(fiberText) ?? 0,
            ashPct: parseNumber(ashText) ?? 0,
            moisturePct: parseNumber(moistureText) ?? 0,
            manualKcalPer100g: parseNumber(manualKcalText) ?? 0,
            directKcalPer100g: parseNumber(directKcalText) ?? 0,
            directCarbPct: parseNumber(directCarbText) ?? 0,
            servingLabel: servingLabel.trimmingCharacters(in: .whitespacesAndNewlines),
            servingGrams: parseNumber(servingGramsText) ?? 0,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private var isValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                scanSection
                basicSection
                calculationModeSection

                if mode == .ratio {
                    ratioInputSection
                } else {
                    singleIngredientSection
                }

                servingAndNoteSection
                livePreviewSection
            }
            .navigationTitle(existingItem == nil ? "新建进食项目" : "编辑进食项目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        saveAndClose()
                    }
                    .fontWeight(.semibold)
                    .disabled(!isValid)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { isKeyboardActive = false }
                }
            }
            .onAppear {
                loadInitialState()
            }
            .fullScreenCover(isPresented: $showingCameraPicker) {
                CameraImagePicker { captured in
                    Task { await runOCR(on: captured) }
                }
                .ignoresSafeArea()
            }
            .photosPicker(isPresented: $showingPhotoPicker, selection: $selectedPhotoItem, matching: .images)
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        await runOCR(on: image)
                    } else {
                        ocrMessage = "读取相册图片失败，请换一张重试"
                        ocrMessageIsError = true
                    }
                    selectedPhotoItem = nil
                }
            }
            .sheet(isPresented: $showingRawTextSheet) {
                rawOCRTextSheet
            }
        }
    }

    private var scanSection: some View {
        Section {
            HStack(spacing: 10) {
                Button {
                    launchCamera()
                } label: {
                    Label("拍照识别成分", systemImage: "camera.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isRecognizingOCR)

                Button {
                    showingPhotoPicker = true
                } label: {
                    Label("相册识图", systemImage: "photo.on.rectangle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isRecognizingOCR)
            }
            .font(.subheadline.weight(.semibold))
            .controlSize(.regular)

            if isRecognizingOCR {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在本地离线识别营养成分表…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if let ocrMessage {
                VStack(alignment: .leading, spacing: 6) {
                    Label(
                        ocrMessage,
                        systemImage: ocrMessageIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
                    )
                    .font(.footnote)
                    .foregroundStyle(ocrMessageIsError ? Color.red : Color(hex: "#10B981"))

                    if !ocrRawText.isEmpty {
                        Button("查看识别原文") {
                            showingRawTextSheet = true
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.borderless)
                    }
                }
            }
        } header: {
            Text("拍照 / 识图自动填表")
        } footer: {
            Text("支持直接拍摄包装袋「产品成分分析保证值」（支持横拍与干物质计标注），纯本地离线识别并自动填入。")
        }
    }

    private var basicSection: some View {
        Section("基本信息") {
            HStack {
                Text("项目名称")
                Spacer()
                TextField("如：渴望鸡肉猫粮 / 水煮巴沙鱼", text: $name)
                    .multilineTextAlignment(.trailing)
                    .focused($isKeyboardActive)
            }

            Picker("适用宠物", selection: $suitableFor) {
                ForEach(FoodSuitability.allCases) { item in
                    Text("\(item.emoji) \(item.label)").tag(item)
                }
            }
            .pickerStyle(.segmented)

            Picker("分类标签", selection: $category) {
                ForEach(FoodCategory.allCases) { item in
                    Text(item.label).tag(item)
                }
            }
        }
    }

    private var calculationModeSection: some View {
        Section {
            Picker("计算方式", selection: $mode) {
                ForEach(FoodCalculationMode.allCases) { item in
                    Text(item.label).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: mode) { _, newMode in
                if newMode == .single {
                    category = .single
                    if existingItem == nil && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        applyTemplate(SingleIngredientTemplate.presets[0])
                    }
                } else if category == .single {
                    category = .dry
                }
            }
        } header: {
            Text("热量计算方式")
        }
    }

    private var ratioInputSection: some View {
        let nut = previewItem.nutrition

        return Section {
            Picker("推算口径", selection: $formulaType) {
                ForEach(RatioFormulaType.allCases) { item in
                    Text(item.label).tag(item)
                }
            }

            Toggle("包装按「以干物质计」标注", isOn: $isDryMatterBasis)

            percentRow(title: isDryMatterBasis ? "粗蛋白 (% 干物质)" : "粗蛋白 (%)", text: $proteinText)
            percentRow(title: isDryMatterBasis ? "粗脂肪 (% 干物质)" : "粗脂肪 (%)", text: $fatText)
            percentRow(title: isDryMatterBasis ? "粗纤维 (% 干物质)" : "粗纤维 (%)", text: $fiberText)
            percentRow(title: isDryMatterBasis ? "粗灰分 (% 干物质)" : "粗灰分 (%)", text: $ashText)
            percentRow(title: "水分 (% 实测)", text: $moistureText)

            if formulaType == .manualME {
                percentRow(title: "包装实标 kcal/100g", text: $manualKcalText)
            } else {
                HStack {
                    Text(isDryMatterBasis ? "折算后实喂碳水 (NFE)" : "自动推导碳水 (NFE)")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(PetFeedingStore.formatDecimal(nut.nfePct))%")
                        .font(.body.weight(.semibold).monospacedDigit())
                }
            }
        } header: {
            Text("营养成分保证值 (%)")
        } footer: {
            if isDryMatterBasis {
                Text("已开启干物质折算：系统会按 (100 - 水分%) 将干物质蛋白/脂肪换算成实际每 100g 湿重含量，用于精准算热量与营养汇总。")
            } else {
                Text("对照包装袋「产品成分分析保证值」填写。若未标注粗灰分，干粮可估填 7~9%，罐头可估填 1.5~3%。")
            }
        }
    }

    private var singleIngredientSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(SingleIngredientTemplate.presets) { template in
                        Button {
                            applyTemplate(template)
                        } label: {
                            Text("\(template.name) · \(Int(template.kcalPer100g))")
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    name == template.name ? Color(hex: "#10B981").opacity(0.18) : Color(uiColor: .tertiarySystemFill),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().strokeBorder(name == template.name ? Color(hex: "#10B981") : .clear, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }

            percentRow(title: "每 100g 热量 (kcal)", text: $directKcalText)
            percentRow(title: "蛋白 (g/100g，可选)", text: $proteinText)
            percentRow(title: "脂肪 (g/100g，可选)", text: $fatText)
            percentRow(title: "碳水 (g/100g，可选)", text: $directCarbText)
        } header: {
            Text("水煮/蒸制单一原料模板与热量")
        } footer: {
            Text("点击上方常见水煮/蒸制原料模板可一键填入每 100g 参考热量与蛋白脂肪，并可按实际食材情况微调。")
        }
    }

    private var servingAndNoteSection: some View {
        Section("常用份量与备注（可选）") {
            HStack {
                Text("常用一份名称")
                Spacer()
                TextField("如：1量勺 / 1块 / 半罐", text: $servingLabel)
                    .multilineTextAlignment(.trailing)
                    .focused($isKeyboardActive)
            }
            HStack {
                Text("对应克重")
                Spacer()
                TextField("0", text: $servingGramsText)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .focused($isKeyboardActive)
                    .frame(width: 80)
                Text("g")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("备注")
                Spacer()
                TextField("如：熟重称量 / 拌温水", text: $note)
                    .multilineTextAlignment(.trailing)
                    .focused($isKeyboardActive)
            }
        }
    }

    private var livePreviewSection: some View {
        let nut = previewItem.nutrition

        return Section("实时换算结果") {
            if mode == .ratio && nut.hasPercentOverflow {
                Label(
                    isDryMatterBasis
                        ? "干物质四项占比之和为 \(PetFeedingStore.formatDecimal(nut.pctSum))%，已超过 100%，请核对包装数值。"
                        : "五项占比之和为 \(PetFeedingStore.formatDecimal(nut.pctSum))%，已超过 100%。如果包装按「干物质计」，请打开上方折算开关。",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.footnote)
                .foregroundStyle(.red)
            }

            HStack {
                Text("热量密度（实喂每100g）")
                Spacer()
                Text("\(PetFeedingStore.formatDecimal(nut.kcalPer100g)) kcal / 100g")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(Color(hex: "#2563EB"))
            }

            if mode == .ratio {
                if isDryMatterBasis {
                    Text("折算湿重每100g含：蛋白 \(PetFeedingStore.formatDecimal(nut.proteinPct))g · 脂肪 \(PetFeedingStore.formatDecimal(nut.fatPct))g · 碳水 \(PetFeedingStore.formatDecimal(nut.carbPct))g")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text("每千克 \(Int((nut.kcalPer100g * 10).rounded())) kcal · 干物质基础蛋白 \(PetFeedingStore.formatDecimal(nut.dmbProteinPct))% · 脂肪 \(PetFeedingStore.formatDecimal(nut.dmbFatPct))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("进食 10g = \(PetFeedingStore.formatDecimal(nut.kcalPer100g * 0.1)) kcal · 50g = \(PetFeedingStore.formatDecimal(nut.kcalPer100g * 0.5)) kcal · 100g = \(PetFeedingStore.formatDecimal(nut.kcalPer100g)) kcal")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var rawOCRTextSheet: some View {
        NavigationStack {
            ScrollView {
                Text(ocrRawText.isEmpty ? "暂无识别文本" : ocrRawText)
                    .font(.footnote.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding()
            }
            .navigationTitle("OCR 识别原文")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showingRawTextSheet = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func percentRow(title: String, text: Binding<String>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("0", text: text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .focused($isKeyboardActive)
                .frame(width: 90)
        }
    }

    private func applyTemplate(_ template: SingleIngredientTemplate) {
        name = template.name
        suitableFor = template.suitableFor
        category = .single
        mode = .single
        isDryMatterBasis = false
        directKcalText = PetFeedingStore.formatGrams(template.kcalPer100g)
        proteinText = PetFeedingStore.formatDecimal(template.proteinPct)
        fatText = PetFeedingStore.formatDecimal(template.fatPct)
        directCarbText = PetFeedingStore.formatDecimal(template.carbPct)
        servingLabel = template.servingLabel
        servingGramsText = PetFeedingStore.formatGrams(template.servingGrams)
        note = template.note
    }

    private func loadInitialState() {
        if let item = existingItem {
            name = item.name
            suitableFor = item.suitableFor
            category = item.category
            mode = item.mode
            formulaType = item.formulaType
            isDryMatterBasis = item.isDryMatterBasis
            proteinText = PetFeedingStore.formatDecimal(item.proteinPct)
            fatText = PetFeedingStore.formatDecimal(item.fatPct)
            fiberText = PetFeedingStore.formatDecimal(item.fiberPct)
            ashText = PetFeedingStore.formatDecimal(item.ashPct)
            moistureText = PetFeedingStore.formatDecimal(item.moisturePct)
            manualKcalText = PetFeedingStore.formatGrams(item.manualKcalPer100g)
            directKcalText = PetFeedingStore.formatGrams(item.directKcalPer100g)
            directCarbText = PetFeedingStore.formatDecimal(item.directCarbPct)
            servingLabel = item.servingLabel
            servingGramsText = item.servingGrams > 0 ? PetFeedingStore.formatGrams(item.servingGrams) : ""
            note = item.note
        } else if case .create(let defaultSpecies, let autoScan) = target {
            if let defaultSpecies {
                suitableFor = defaultSpecies == .dog ? .dog : .cat
            } else {
                suitableFor = .both
            }
            category = .dry
            mode = .ratio
            isDryMatterBasis = false

            if let autoScan, !didTriggerAutoScan {
                didTriggerAutoScan = true
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    if autoScan == .camera {
                        launchCamera()
                    } else {
                        showingPhotoPicker = true
                    }
                }
            }
        }
    }

    private func launchCamera() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            ocrMessage = "当前设备无法调用相机，请使用右侧「相册识图」"
            ocrMessageIsError = true
            return
        }
        showingCameraPicker = true
    }

    @MainActor
    private func runOCR(on image: UIImage) async {
        isRecognizingOCR = true
        ocrMessage = nil
        ocrMessageIsError = false
        defer { isRecognizingOCR = false }

        do {
            let result = try await NutritionLabelOCR.recognize(image: image)
            applyOCRResult(result)
        } catch {
            ocrMessage = "识别失败：\(error.localizedDescription)"
            ocrMessageIsError = true
        }
    }

    private func applyOCRResult(_ result: NutritionOCRResult) {
        ocrRawText = result.rawText

        guard result.hasAnyMatch else {
            ocrMessage = "未能识别出明确的蛋白/脂肪等成分数字，可点下方查看原文或靠近清晰重拍"
            ocrMessageIsError = true
            return
        }

        mode = .ratio
        var matchedLabels: [String] = []

        if let p = result.proteinPct {
            proteinText = PetFeedingStore.formatDecimal(p)
            matchedLabels.append("粗蛋白")
        }
        if let f = result.fatPct {
            fatText = PetFeedingStore.formatDecimal(f)
            matchedLabels.append("粗脂肪")
        }
        if let fib = result.fiberPct {
            fiberText = PetFeedingStore.formatDecimal(fib)
            matchedLabels.append("粗纤维")
        }
        if let ash = result.ashPct {
            ashText = PetFeedingStore.formatDecimal(ash)
            matchedLabels.append("粗灰分")
        }
        if let moi = result.moisturePct {
            moistureText = PetFeedingStore.formatDecimal(moi)
            matchedLabels.append("水分")
        }
        if let kcal = result.kcalPer100g {
            manualKcalText = PetFeedingStore.formatGrams(kcal)
            matchedLabels.append("包装代谢能")
        }

        isDryMatterBasis = result.isDryMatterBasis

        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let suggestedName = result.suggestedName {
            name = suggestedName
        }
        if existingItem == nil {
            if let suggestedSuitability = result.suggestedSuitability {
                suitableFor = suggestedSuitability
            }
            if let suggestedCategory = result.suggestedCategory {
                category = suggestedCategory
            }
        }

        let summaryList = matchedLabels.joined(separator: "、")
        let dmbHint = result.isDryMatterBasis ? "（检测到按干物质计，已自动开启折算）" : ""
        ocrMessage = "已识别 \(summaryList)\(dmbHint)，请核对后保存"
        ocrMessageIsError = false
    }

    private func saveAndClose() {
        let item = previewItem
        store.saveFood(item)
        onSaved?(item)
        dismiss()
    }

    private func parseNumber(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
    }
}
