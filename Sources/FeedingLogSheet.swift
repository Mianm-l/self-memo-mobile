import SwiftUI

enum FeedingLogSheetTarget: Identifiable {
    case create(petID: UUID, mealSlot: MealSlot, preselectedFoodID: UUID? = nil, initialGrams: Double? = nil)
    case edit(FeedingLogEntry)

    var id: String {
        switch self {
        case .create(let petID, let slot, let preselectedFoodID, _):
            return "create-\(petID.uuidString)-\(slot.rawValue)-\(preselectedFoodID?.uuidString ?? "auto")"
        case .edit(let entry):
            return "edit-\(entry.id.uuidString)"
        }
    }
}

enum LogFoodFilter: String, CaseIterable, Identifiable {
    case recommended
    case all

    var id: String { rawValue }
}

/// 记一笔进食 / 编辑进食记录弹窗
struct FeedingLogSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PetFeedingStore
    let target: FeedingLogSheetTarget

    @State private var selectedPetID: UUID = UUID()
    @State private var mealSlot: MealSlot = .breakfast
    @State private var foodFilter: LogFoodFilter = .recommended
    @State private var selectedFoodID: UUID?
    @State private var gramsText: String = "30"
    @State private var note: String = ""
    @State private var newFoodTarget: FoodEditorTarget?
    @State private var showingFoodPickerSheet = false
    @State private var photoQuickLogTarget: FoodPhotoQuickLogTarget?
    @State private var oneTimeFoodName: String = ""
    @State private var oneTimeCategory: FoodCategory = .single
    @State private var oneTimeKcalPer100gText: String = "0"
    @State private var oneTimeProteinPctText: String = "0"
    @State private var oneTimeFatPctText: String = "0"
    @State private var oneTimeCarbPctText: String = "0"
    /// 编辑关联项目记录时，是否改按项目库当前营养值重算（默认仍按记录时快照）
    @State private var useCurrentNutrition = false
    @FocusState private var isKeyboardActive: Bool

    private var editingEntry: FeedingLogEntry? {
        if case .edit(let entry) = target { return entry }
        return nil
    }

    /// 编辑中的关联项目对应的当前项目库条目（单次识图记录没有对应条目，返回 nil）
    private var linkedEditingFood: FoodItem? {
        guard let entry = editingEntry, !entry.isOneTime else { return nil }
        return store.foods.first(where: { $0.id == entry.foodID })
    }

    /// 本条记录参与计算的营养快照：默认取记录时快照，用户点「按当前值重算」后取项目库当前值
    private var editingNutrition: (kcalPer100g: Double, proteinPct: Double, fatPct: Double, carbPct: Double) {
        guard let entry = editingEntry else { return (0, 0, 0, 0) }
        if useCurrentNutrition, let food = linkedEditingFood {
            let nut = food.nutrition
            return (nut.kcalPer100g, nut.proteinPct, nut.fatPct, nut.carbPct)
        }
        return (entry.kcalPer100g, entry.proteinPct, entry.fatPct, entry.carbPct)
    }

    private var activePet: PetProfile? {
        store.pets.first(where: { $0.id == selectedPetID }) ?? store.activePet
    }

    private func foods(for species: PetSpecies?, petID: UUID?, filter: LogFoodFilter) -> [FoodItem] {
        let sorted = store.foodsSorted(for: species, petID: petID)
        switch filter {
        case .recommended:
            guard let species else { return sorted }
            return sorted.filter { $0.suitableFor.matches(species) }
        case .all:
            return sorted
        }
    }

    private var candidateFoods: [FoodItem] {
        foods(for: activePet?.species, petID: selectedPetID, filter: foodFilter)
    }

    private var recentShortcutFoods: [FoodItem] {
        let species = activePet?.species
        let recentIDs = store.recentFoodIDs(for: selectedPetID)
        let mapped = recentIDs.compactMap { id in
            store.foods.first(where: { $0.id == id })
        }.filter { food in
            species.map { food.suitableFor.matches($0) } ?? true
        }
        return Array(mapped.prefix(4))
    }

    private var selectedFood: FoodItem? {
        if let selectedFoodID, let found = store.foods.first(where: { $0.id == selectedFoodID }) {
            return found
        }
        return candidateFoods.first ?? store.foods.first
    }

    private var parsedGrams: Double {
        Swift.max(0, Double(gramsText.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")) ?? 0)
    }

    private func parsedOptionalDouble(_ text: String) -> Double {
        Swift.max(0, Double(text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")) ?? 0)
    }

    private var previewMetrics: (kcal: Double, proteinG: Double, fatG: Double, carbG: Double, kcalPer100g: Double) {
        let grams = parsedGrams
        if let entry = editingEntry {
            let factor = grams / 100.0
            if entry.isOneTime {
                let density = parsedOptionalDouble(oneTimeKcalPer100gText)
                let p = parsedOptionalDouble(oneTimeProteinPctText)
                let f = parsedOptionalDouble(oneTimeFatPctText)
                let c = parsedOptionalDouble(oneTimeCarbPctText)
                return (
                    kcal: density * factor,
                    proteinG: p * factor,
                    fatG: f * factor,
                    carbG: c * factor,
                    kcalPer100g: density
                )
            }
            let nut = editingNutrition
            return (
                kcal: nut.kcalPer100g * factor,
                proteinG: nut.proteinPct * factor,
                fatG: nut.fatPct * factor,
                carbG: nut.carbPct * factor,
                kcalPer100g: nut.kcalPer100g
            )
        }
        if let food = selectedFood {
            let nut = food.nutrition
            let intake = food.intake(forGrams: grams)
            return (intake.kcal, intake.proteinG, intake.fatG, intake.carbG, nut.kcalPer100g)
        }
        return (0, 0, 0, 0, 0)
    }

    private var baselineConsumedKcal: Double {
        let daySummary = store.summary(for: selectedPetID, on: store.selectedDate)
        if let entry = editingEntry {
            return Swift.max(0, daySummary.totalKcal - entry.kcal)
        }
        return daySummary.totalKcal
    }

    private var remainingDeficitKcal: Double {
        guard let pet = activePet else { return 0 }
        return Swift.max(0, pet.dailyTargetKcal - baselineConsumedKcal)
    }

    private var deficitFillGrams: Double? {
        // 与主页的缺口喂食建议同一规则：只在今天 17 点后出现，历史日期不提示
        guard PetFeedingStore.shouldShowDeficitSuggestion(isTodaySelected: store.isTodaySelected) else { return nil }
        guard remainingDeficitKcal >= 1.0, previewMetrics.kcalPer100g > 0.1 else { return nil }
        let grams = FeedingDeficitAdvisor.practicalGrams(
            forExact: remainingDeficitKcal / previewMetrics.kcalPer100g * 100.0
        )
        return grams > 0 ? grams : nil
    }

    private var canSubmit: Bool {
        guard parsedGrams > 0 else { return false }
        if let entry = editingEntry, entry.isOneTime {
            return !oneTimeFoodName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return editingEntry != nil || selectedFood != nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if editingEntry == nil && store.pets.count > 1 {
                        petSelectorSection
                    }

                    mealSlotSection

                    if let entry = editingEntry {
                        if entry.isOneTime {
                            editingOneTimeFoodSection
                        } else {
                            editingFoodHeader(entry)
                        }
                    } else {
                        foodPickerSection
                    }

                    weightInputSection
                    noteInputSection
                    previewCard
                    actionButtons
                }
                .padding()
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(editingEntry == nil ? "记一笔进食" : "编辑进食记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(editingEntry == nil ? "记入" : "保存") {
                        commitAction()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSubmit)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { isKeyboardActive = false }
                }
            }
            .sheet(item: $newFoodTarget) { editorTarget in
                FoodEditorSheet(
                    store: store,
                    target: editorTarget,
                    onSaved: { savedFood in
                        selectedFoodID = savedFood.id
                        if savedFood.servingGrams > 0 {
                            gramsText = PetFeedingStore.formatGrams(savedFood.servingGrams)
                        }
                    }
                )
            }
            .sheet(isPresented: $showingFoodPickerSheet) {
                FoodPickerFloatingSheet(
                    store: store,
                    pet: activePet,
                    selectedFoodID: selectedFood?.id,
                    initialFilter: foodFilter,
                    onSelect: { food in
                        selectFood(food)
                    },
                    onCreateNew: { autoScan, defaultCategory in
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(250))
                            newFoodTarget = .create(
                                defaultSpecies: activePet?.species,
                                defaultCategory: defaultCategory,
                                autoScan: autoScan
                            )
                        }
                    }
                )
            }
            .sheet(item: $photoQuickLogTarget) { photoTarget in
                FoodPhotoQuickLogSheet(store: store, target: photoTarget) {
                    dismiss()
                }
            }
            .onAppear {
                loadInitialState()
            }
        }
    }

    // MARK: - Sections

    private var petSelectorSection: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.pets) { pet in
                    let isSelected = pet.id == selectedPetID
                    Button {
                        selectedPetID = pet.id
                        if let first = foods(for: pet.species, petID: pet.id, filter: foodFilter).first ?? store.foods.first {
                            selectFood(first)
                        }
                    } label: {
                        Text("\(pet.species.emoji) \(pet.name)")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                isSelected ? Color(hex: "#2563EB").opacity(0.16) : Color(uiColor: .secondarySystemGroupedBackground),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(isSelected ? Color(hex: "#2563EB") : Color.clear, lineWidth: 1.2)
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
                            .font(.caption.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(
                        isSelected ? Color(hex: "#2563EB").opacity(0.16) : Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 10)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(isSelected ? Color(hex: "#2563EB") : Color.clear, lineWidth: 1.2)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func editingFoodHeader(_ entry: FeedingLogEntry) -> some View {
        let currentKcal = linkedEditingFood?.nutrition.kcalPer100g ?? 0
        // 与进食主页行内的「旧数据」标记同一口径：热量或任一项营养成分与项目库当前值不一致即视为已更新
        let diverges = store.isNutritionStale(entry)
        let kcalChanged = abs(currentKcal - entry.kcalPer100g) > 0.05
        let divergeText = kcalChanged
            ? "项目库已更新为 \(Int(currentKcal.rounded())) kcal/100g，本条按记录时 \(Int(entry.kcalPer100g.rounded())) 计算"
            : "项目库的蛋白/脂肪/碳水已更新，本条仍按记录时的数值计算"

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(entry.foodName)
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
                FoodCategoryBadge(category: entry.category)
                Spacer(minLength: 6)
                Text("\(Int(editingNutrition.kcalPer100g.rounded())) kcal/100g")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            // 项目库值在记录后被改过：提示快照口径，并提供一键按当前值重算
            if diverges {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.caption2.weight(.semibold))
                    Text(divergeText)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    if useCurrentNutrition {
                        Label("已重算", systemImage: "checkmark.circle.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color(hex: "#10B981"))
                    } else {
                        Button {
                            useCurrentNutrition = true
                        } label: {
                            Text("按当前值重算")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color(hex: "#2563EB").opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .font(.caption2)
                .foregroundStyle(Color(hex: "#F59E0B"))
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var editingOneTimeFoodSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("单次识图食物信息（不入食物库）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(hex: "#10B981"))
                Spacer()
                Menu {
                    ForEach(FoodCategory.allCases) { cat in
                        Button {
                            oneTimeCategory = cat
                        } label: {
                            if oneTimeCategory == cat {
                                Label(cat.label, systemImage: "checkmark")
                            } else {
                                Text(cat.label)
                            }
                        }
                    }
                } label: {
                    FoodCategoryBadge(category: oneTimeCategory)
                }
            }

            TextField("食物名称", text: $oneTimeFoodName)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                .focused($isKeyboardActive)

            HStack(spacing: 8) {
                oneTimeNumberField(title: "kcal/100g", text: $oneTimeKcalPer100gText)
                oneTimeNumberField(title: "蛋白%", text: $oneTimeProteinPctText)
                oneTimeNumberField(title: "脂肪%", text: $oneTimeFatPctText)
                oneTimeNumberField(title: "碳水%", text: $oneTimeCarbPctText)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func oneTimeNumberField(title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            TextField("0", text: text)
                .keyboardType(.decimalPad)
                .font(.caption.weight(.semibold).monospacedDigit())
                .multilineTextAlignment(.center)
                .padding(.vertical, 6)
                .padding(.horizontal, 4)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
                .focused($isKeyboardActive)
        }
        .frame(maxWidth: .infinity)
    }

    private var foodPickerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("进食项目")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button {
                        newFoodTarget = .create(defaultSpecies: activePet?.species, defaultCategory: nil, autoScan: .camera)
                    } label: {
                        Label("拍照识别成分表", systemImage: "camera")
                    }
                    Button {
                        newFoodTarget = .create(defaultSpecies: activePet?.species, defaultCategory: nil, autoScan: .photoLibrary)
                    } label: {
                        Label("从相册选图识别", systemImage: "photo.on.rectangle")
                    }
                    Button {
                        newFoodTarget = .create(defaultSpecies: activePet?.species, defaultCategory: nil, autoScan: nil)
                    } label: {
                        Label("手动新建", systemImage: "square.and.pencil")
                    }
                } label: {
                    Text("+ 新项目")
                        .font(.caption.weight(.semibold))
                }
            }

            if let food = selectedFood {
                let nut = food.nutrition
                Button {
                    isKeyboardActive = false
                    showingFoodPickerSheet = true
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(food.name)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            TagFlowLayout(spacing: 5, lineSpacing: 4) {
                                FoodCategoryBadge(category: food.category)

                                if food.mode == .ratio {
                                    FoodTagPill(text: food.mode.badgeLabel)
                                } else if food.category != .single {
                                    FoodTagPill(text: "热量直算")
                                }

                                if food.mode == .ratio && food.isDryMatterBasis {
                                    FoodTagPill(
                                        text: "干物质折算",
                                        foreground: Color(hex: "#10B981"),
                                        background: Color(hex: "#10B981").opacity(0.14)
                                    )
                                }
                            }

                            Text("\(Int(nut.kcalPer100g.rounded())) kcal/100g · 蛋白 \(PetFeedingStore.formatDecimal(nut.proteinPct))g · 脂肪 \(PetFeedingStore.formatDecimal(nut.fatPct))g")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 6)

                        HStack(spacing: 4) {
                            Text("切换")
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2.weight(.semibold))
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(hex: "#2563EB"))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(hex: "#2563EB").opacity(0.12), in: Capsule())
                    }
                    .padding(14)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .strokeBorder(Color(hex: "#2563EB").opacity(0.35), lineWidth: 1)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                HStack {
                    Text("暂无进食项目，请先新建或拍照识别")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("拍照录入") {
                        newFoodTarget = .create(defaultSpecies: activePet?.species, defaultCategory: nil, autoScan: .camera)
                    }
                    .font(.caption.weight(.semibold))
                }
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            }

            if recentShortcutFoods.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text("最近")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                        ForEach(recentShortcutFoods) { item in
                            let isCurrent = item.id == selectedFood?.id
                            Button {
                                selectFood(item)
                            } label: {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(item.category.color)
                                        .frame(width: 6, height: 6)
                                    Text(item.name)
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    isCurrent ? Color(hex: "#2563EB").opacity(0.15) : Color(uiColor: .secondarySystemGroupedBackground),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().strokeBorder(isCurrent ? Color(hex: "#2563EB") : Color.clear, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            HStack(spacing: 10) {
                Image(systemName: "camera.viewfinder")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(hex: "#10B981"))
                    .frame(width: 32, height: 32)
                    .background(Color(hex: "#10B981").opacity(0.14), in: RoundedRectangle(cornerRadius: 8))

                VStack(alignment: .leading, spacing: 2) {
                    Text("拍照识食 · 单次记入")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.primary)
                    Text("识别类型、估克重算大卡，不加进「进食项目」")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                Button("拍照") {
                    isKeyboardActive = false
                    photoQuickLogTarget = FoodPhotoQuickLogTarget(
                        petID: selectedPetID,
                        mealSlot: mealSlot,
                        autoStart: .camera
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(hex: "#10B981"))
                .controlSize(.small)
                .font(.caption.weight(.semibold))

                Button("选图") {
                    isKeyboardActive = false
                    photoQuickLogTarget = FoodPhotoQuickLogTarget(
                        petID: selectedPetID,
                        mealSlot: mealSlot,
                        autoStart: .photoLibrary
                    )
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .font(.caption.weight(.semibold))
            }
            .padding(12)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func selectFood(_ food: FoodItem) {
        selectedFoodID = food.id
        if food.servingGrams > 0 {
            gramsText = PetFeedingStore.formatGrams(food.servingGrams)
        }
    }

    private var weightInputSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    adjustGrams(by: -5)
                } label: {
                    Text("-5")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .frame(width: 40, height: 36)
                        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)

                TextField("0", text: $gramsText)
                    .keyboardType(.decimalPad)
                    .font(.title2.weight(.bold).monospacedDigit())
                    .multilineTextAlignment(.center)
                    .focused($isKeyboardActive)

                Text("g")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                Button {
                    adjustGrams(by: 5)
                } label: {
                    Text("+5")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .frame(width: 40, height: 36)
                        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
            .padding(12)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))

            HStack {
                Text("快捷计量")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
            }

            if (editingEntry == nil && (selectedFood?.servingGrams ?? 0) > 0) || deficitFillGrams != nil {
                TagFlowLayout(spacing: 6, lineSpacing: 6) {
                    if let fillGrams = deficitFillGrams {
                        Button {
                            gramsText = PetFeedingStore.formatGrams(fillGrams)
                            isKeyboardActive = false
                        } label: {
                            Text("补缺口 \(PetFeedingStore.formatGrams(fillGrams))g (差\(Int(remainingDeficitKcal.rounded()))kcal)")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(Color(hex: "#2563EB"))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Color(hex: "#2563EB").opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8).strokeBorder(Color(hex: "#2563EB").opacity(0.45), lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }

                    if editingEntry == nil, let food = selectedFood, food.servingGrams > 0 {
                        let label = food.servingLabel.isEmpty ? "1份" : food.servingLabel
                        Button {
                            gramsText = PetFeedingStore.formatGrams(food.servingGrams)
                            isKeyboardActive = false
                        } label: {
                            Text("常用 \(label) (\(PetFeedingStore.formatGrams(food.servingGrams))g)")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(Color(hex: "#10B981"))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Color(hex: "#10B981").opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8).strokeBorder(Color(hex: "#10B981").opacity(0.45), lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 56), spacing: 8)], spacing: 8) {
                ForEach(QuickWeightPresets.gramsList, id: \.self) { preset in
                    let isSelected = abs(parsedGrams - preset) < 0.05
                    Button {
                        gramsText = PetFeedingStore.formatGrams(preset)
                        isKeyboardActive = false
                    } label: {
                        Text("\(Int(preset))g")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                isSelected ? Color(hex: "#2563EB").opacity(0.16) : Color(uiColor: .secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 10)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(isSelected ? Color(hex: "#2563EB") : Color.clear, lineWidth: 1.2)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var noteInputSection: some View {
        HStack {
            Text("备注")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            TextField("可选（如：拌温水、撕成丝）", text: $note)
                .font(.subheadline)
                .multilineTextAlignment(.trailing)
                .focused($isKeyboardActive)
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var previewCard: some View {
        let m = previewMetrics
        let petName = activePet?.name ?? ""
        let targetKcal = activePet?.dailyTargetKcal ?? 0
        let projectedTotal = baselineConsumedKcal + m.kcal

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(petName.isEmpty ? "本次计算热量" : "本次计算热量 (\(petName))")
                    .font(.caption.weight(.semibold))
                Spacer()
                Text("\(PetFeedingStore.formatDecimal(m.kcal)) kcal")
                    .font(.title3.weight(.bold).monospacedDigit())
                    .foregroundStyle(Color(hex: "#2563EB"))
            }
            HStack {
                Text("蛋白 \(PetFeedingStore.formatDecimal(m.proteinG))g · 脂肪 \(PetFeedingStore.formatDecimal(m.fatG))g · 碳水 \(PetFeedingStore.formatDecimal(m.carbG))g")
                Spacer()
                Text("\(Int(m.kcalPer100g.rounded()))/100g")
            }
            .font(.caption.monospacedDigit())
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
                    if ratio >= 0.90 && ratio <= 1.10 {
                        return Color(hex: "#10B981")
                    }
                    if ratio > 1.10 {
                        return Color(hex: "#F59E0B")
                    }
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
                .font(.caption.monospacedDigit())
            }
        }
        .padding(14)
        .background(Color(hex: "#2563EB").opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color(hex: "#2563EB").opacity(0.28), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var actionButtons: some View {
        if let entry = editingEntry {
            HStack(spacing: 12) {
                Button("删除记录", role: .destructive) {
                    store.deleteLogEntry(id: entry.id)
                    dismiss()
                }
                .frame(maxWidth: .infinity)
                .buttonStyle(.bordered)
                .controlSize(.large)

                Button("保存修改") {
                    commitAction()
                }
                .frame(maxWidth: .infinity)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!canSubmit)
            }
        } else {
            let petName = activePet?.name ?? ""
            let kcalInt = Int(previewMetrics.kcal.rounded())
            Button {
                commitAction()
            } label: {
                Text("记入 \(petName) 的\(mealSlot.label)（\(kcalInt) kcal）")
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!canSubmit)
        }
    }

    // MARK: - Helpers

    private func adjustGrams(by delta: Double) {
        let next = Swift.max(1, parsedGrams + delta)
        gramsText = PetFeedingStore.formatGrams(next)
    }

    private func loadInitialState() {
        switch target {
        case .create(let petID, let slot, let preselectedFoodID, let initialGrams):
            selectedPetID = petID
            mealSlot = slot
            let targetPet = store.pets.first(where: { $0.id == petID })
            if let preselectedFoodID,
               let preselected = store.foods.first(where: { $0.id == preselectedFoodID }) {
                if let species = targetPet?.species, !preselected.suitableFor.matches(species) {
                    foodFilter = .all
                }
                selectedFoodID = preselected.id
                if let initialGrams, initialGrams > 0 {
                    gramsText = PetFeedingStore.formatGrams(initialGrams)
                } else if preselected.servingGrams > 0 {
                    gramsText = PetFeedingStore.formatGrams(preselected.servingGrams)
                } else {
                    gramsText = "30"
                }
            } else if let first = foods(for: targetPet?.species, petID: petID, filter: foodFilter).first ?? store.foods.first {
                selectedFoodID = first.id
                gramsText = first.servingGrams > 0 ? PetFeedingStore.formatGrams(first.servingGrams) : "30"
            }
        case .edit(let entry):
            selectedPetID = entry.petID
            mealSlot = entry.mealSlot
            selectedFoodID = entry.foodID
            gramsText = PetFeedingStore.formatGrams(entry.grams)
            note = entry.note
            useCurrentNutrition = false
            if entry.isOneTime {
                oneTimeFoodName = entry.foodName
                oneTimeCategory = entry.category
                oneTimeKcalPer100gText = PetFeedingStore.formatGrams(entry.kcalPer100g)
                oneTimeProteinPctText = PetFeedingStore.formatDecimal(entry.proteinPct)
                oneTimeFatPctText = PetFeedingStore.formatDecimal(entry.fatPct)
                oneTimeCarbPctText = PetFeedingStore.formatDecimal(entry.carbPct)
            }
        }
    }

    private func commitAction() {
        guard canSubmit else { return }
        if let entry = editingEntry {
            if entry.isOneTime {
                store.updateOneTimeLogEntry(
                    id: entry.id,
                    mealSlot: mealSlot,
                    foodName: oneTimeFoodName,
                    category: oneTimeCategory,
                    kcalPer100g: parsedOptionalDouble(oneTimeKcalPer100gText),
                    proteinPct: parsedOptionalDouble(oneTimeProteinPctText),
                    fatPct: parsedOptionalDouble(oneTimeFatPctText),
                    carbPct: parsedOptionalDouble(oneTimeCarbPctText),
                    grams: parsedGrams,
                    note: note
                )
            } else {
                store.updateLogEntry(
                    id: entry.id,
                    mealSlot: mealSlot,
                    grams: parsedGrams,
                    note: note,
                    nutrition: editingNutrition
                )
            }
        } else if let food = selectedFood {
            store.addLogEntry(
                petID: selectedPetID,
                date: store.selectedDate,
                mealSlot: mealSlot,
                food: food,
                grams: parsedGrams,
                note: note
            )
        }
        dismiss()
    }
}

private struct FoodPickerCategorySection: Identifiable {
    let category: FoodCategory
    let items: [FoodItem]

    var id: FoodCategory { category }
}

/// 悬浮弹出式进食项目选择列表：支持搜索、按分类标签筛选与分组、按适用宠物过滤、展示最近喂过
struct FoodPickerFloatingSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PetFeedingStore
    let pet: PetProfile?
    let selectedFoodID: UUID?
    let initialFilter: LogFoodFilter
    let onSelect: (FoodItem) -> Void
    let onCreateNew: (FoodScanAutoStart?, FoodCategory?) -> Void

    @State private var filter: LogFoodFilter = .recommended
    @State private var selectedCategory: FoodCategory? = nil
    @State private var searchText: String = ""

    private var recommendedTitle: String {
        guard let species = pet?.species else { return "推荐" }
        return "\(species.emoji) \(species.shortLabel)用+通用"
    }

    private var speciesScopedFoods: [FoodItem] {
        let sorted = store.foodsSorted(for: pet?.species, petID: pet?.id)
        switch filter {
        case .recommended:
            return sorted.filter { item in
                pet.map { item.suitableFor.matches($0.species) } ?? true
            }
        case .all:
            return sorted
        }
    }

    private var searchScopedFoods: [FoodItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return speciesScopedFoods }
        return speciesScopedFoods.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.note.localizedCaseInsensitiveContains(query)
                || $0.category.label.localizedCaseInsensitiveContains(query)
        }
    }

    private var filteredFoods: [FoodItem] {
        guard let selectedCategory else { return searchScopedFoods }
        return searchScopedFoods.filter { $0.category == selectedCategory }
    }

    private var recentFoods: [FoodItem] {
        guard searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              selectedCategory == nil else {
            return []
        }
        let recentIDs = store.recentFoodIDs(for: pet?.id)
        let allowedByID = Dictionary(filteredFoods.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return Array(recentIDs.compactMap { allowedByID[$0] }.prefix(4))
    }

    private var categorizedSections: [FoodPickerCategorySection] {
        let grouped = Dictionary(grouping: filteredFoods, by: \.category)
        return FoodCategory.allCases.compactMap { category in
            guard let items = grouped[category], !items.isEmpty else { return nil }
            return FoodPickerCategorySection(category: category, items: items)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        FoodSearchBar(text: $searchText, placeholder: "搜索名称、分类或备注…")
                        if pet != nil {
                            speciesScopeButton
                        }
                    }

                    FoodCategoryFilterStrip(
                        selectedCategory: $selectedCategory,
                        foods: searchScopedFoods
                    )
                }
                .padding(.horizontal)
                .padding(.top, 6)
                .padding(.bottom, 10)

                Divider()

                ScrollView {
                    // 项目总数少，用普通 VStack 保证自定义标签布局（TagFlowLayout）行高预估稳定，
                    // 避免懒加载在滚动前预留错误高度导致卡片“下拉才显示”
                    VStack(alignment: .leading, spacing: 10) {
                        if filteredFoods.isEmpty {
                            emptyStateView
                        } else {
                            if !recentFoods.isEmpty {
                                sectionHeader(title: "最近喂过", count: recentFoods.count, color: nil)
                                ForEach(recentFoods) { item in
                                    pickerRow(item)
                                }
                            }

                            ForEach(categorizedSections) { section in
                                sectionHeader(
                                    title: section.category.label,
                                    count: section.items.count,
                                    color: section.category.color
                                )
                                ForEach(section.items) { item in
                                    pickerRow(item)
                                }
                            }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 12)
                }
                .background(Color(uiColor: .systemGroupedBackground))
            }
            .navigationTitle("选择进食项目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            dismiss()
                            onCreateNew(.camera, selectedCategory)
                        } label: {
                            Label("拍照识别成分表", systemImage: "camera")
                        }
                        Button {
                            dismiss()
                            onCreateNew(.photoLibrary, selectedCategory)
                        } label: {
                            Label("从相册选图识别", systemImage: "photo.on.rectangle")
                        }
                        Button {
                            dismiss()
                            onCreateNew(nil, selectedCategory)
                        } label: {
                            Label("手动新建", systemImage: "square.and.pencil")
                        }
                    } label: {
                        Label("新建", systemImage: "plus")
                    }
                }
            }
            .onAppear {
                filter = initialFilter
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var speciesScopeButton: some View {
        let isRecommended = filter == .recommended
        return Menu {
            Button {
                filter = .recommended
            } label: {
                if isRecommended {
                    Label(recommendedTitle, systemImage: "checkmark")
                } else {
                    Text(recommendedTitle)
                }
            }
            Button {
                filter = .all
            } label: {
                if !isRecommended {
                    Label("全部适用宠物", systemImage: "checkmark")
                } else {
                    Text("全部适用宠物")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(isRecommended ? (pet?.species.emoji ?? "🐾") : "🐾")
                Text(isRecommended ? "\(pet?.species.shortLabel ?? "")用" : "全部")
                    .font(.caption.weight(.semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(isRecommended ? Color(hex: "#2563EB") : .secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                isRecommended ? Color(hex: "#2563EB").opacity(0.14) : Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 10)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(isRecommended ? Color(hex: "#2563EB").opacity(0.45) : Color.clear, lineWidth: 1)
            )
        }
    }

    private var emptyStateView: some View {
        ContentUnavailableView {
            Label(
                selectedCategory.map { "「\($0.label)」暂无匹配项目" } ?? "没有找到匹配的进食项目",
                systemImage: "magnifyingglass"
            )
        } description: {
            Text("可切换上方分类标签或搜索条件，也可以新建项目")
        } actions: {
            if selectedCategory != nil {
                Button("查看全部分类") {
                    selectedCategory = nil
                }
                .buttonStyle(.bordered)
            }

            if filter == .recommended && pet != nil {
                Button("查看全部宠物适用") {
                    filter = .all
                }
                .buttonStyle(.bordered)
            }

            Button(selectedCategory != nil ? "新建此分类项目" : "拍照识别包装") {
                dismiss()
                onCreateNew(selectedCategory == nil ? .camera : nil, selectedCategory)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.top, 24)
    }

    private func sectionHeader(title: String, count: Int, color: Color?) -> some View {
        HStack(spacing: 6) {
            if let color {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
            } else {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundStyle(color ?? .secondary)
            Text("(\(count))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    private func pickerRow(_ food: FoodItem) -> some View {
        let isSelected = food.id == selectedFoodID
        let nut = food.nutrition
        return Button {
            onSelect(food)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(food.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    TagFlowLayout(spacing: 5, lineSpacing: 4) {
                        FoodCategoryBadge(category: food.category)

                        FoodTagPill(text: "\(food.suitableFor.emoji) \(food.suitableFor.label)")

                        if food.mode == .ratio {
                            FoodTagPill(text: food.mode.badgeLabel)
                        } else if food.category != .single {
                            FoodTagPill(text: "热量直算")
                        }

                        if food.mode == .ratio && food.isDryMatterBasis {
                            FoodTagPill(
                                text: "干物质",
                                foreground: Color(hex: "#10B981"),
                                background: Color(hex: "#10B981").opacity(0.14)
                            )
                        }
                    }

                    HStack(spacing: 6) {
                        Text("\(Int(nut.kcalPer100g.rounded())) kcal/100g · 蛋白 \(PetFeedingStore.formatDecimal(nut.proteinPct))g · 脂肪 \(PetFeedingStore.formatDecimal(nut.fatPct))g")
                        if food.servingGrams > 0 {
                            Text("· \(food.servingLabel.isEmpty ? "1份" : food.servingLabel) \(PetFeedingStore.formatGrams(food.servingGrams))g")
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Spacer(minLength: 6)

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color(hex: "#2563EB"))
                }
            }
            .padding(12)
            .background(
                isSelected ? Color(hex: "#2563EB").opacity(0.10) : Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 14)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(isSelected ? Color(hex: "#2563EB") : Color.clear, lineWidth: 1.2)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
