import SwiftUI

enum FeedingLogSheetTarget: Identifiable {
    case create(petID: UUID, mealSlot: MealSlot)
    case edit(FeedingLogEntry)

    var id: String {
        switch self {
        case .create(let petID, let slot):
            return "create-\(petID.uuidString)-\(slot.rawValue)"
        case .edit(let entry):
            return "edit-\(entry.id.uuidString)"
        }
    }
}

enum LogFoodFilter: String, CaseIterable, Identifiable {
    case recommended
    case ratio
    case single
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
    @FocusState private var isKeyboardActive: Bool

    private var editingEntry: FeedingLogEntry? {
        if case .edit(let entry) = target { return entry }
        return nil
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
        case .ratio:
            return sorted.filter { $0.mode == .ratio }
        case .single:
            return sorted.filter { $0.mode == .single }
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

    private var previewMetrics: (kcal: Double, proteinG: Double, fatG: Double, carbG: Double, kcalPer100g: Double) {
        let grams = parsedGrams
        if let entry = editingEntry {
            let factor = grams / 100.0
            return (
                kcal: entry.kcalPer100g * factor,
                proteinG: entry.proteinPct * factor,
                fatG: entry.fatPct * factor,
                carbG: entry.carbPct * factor,
                kcalPer100g: entry.kcalPer100g
            )
        }
        if let food = selectedFood {
            let nut = food.nutrition
            let intake = food.intake(forGrams: grams)
            return (intake.kcal, intake.proteinG, intake.fatG, intake.carbG, nut.kcalPer100g)
        }
        return (0, 0, 0, 0, 0)
    }

    private var canSubmit: Bool {
        guard parsedGrams > 0 else { return false }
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
                        editingFoodHeader(entry)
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
                FoodEditorSheet(store: store, target: editorTarget) { savedFood in
                    selectedFoodID = savedFood.id
                    if savedFood.servingGrams > 0 {
                        gramsText = PetFeedingStore.formatGrams(savedFood.servingGrams)
                    }
                }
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
                    onCreateNew: { autoScan in
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(250))
                            newFoodTarget = .create(defaultSpecies: activePet?.species, autoScan: autoScan)
                        }
                    }
                )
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
        HStack {
            HStack(spacing: 8) {
                Circle()
                    .fill(entry.category.color)
                    .frame(width: 9, height: 9)
                Text(entry.foodName)
                    .font(.subheadline.weight(.bold))
            }
            Spacer()
            Text("\(Int(entry.kcalPer100g.rounded())) kcal/100g")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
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
                        newFoodTarget = .create(defaultSpecies: activePet?.species, autoScan: .camera)
                    } label: {
                        Label("拍照识别成分表", systemImage: "camera")
                    }
                    Button {
                        newFoodTarget = .create(defaultSpecies: activePet?.species, autoScan: .photoLibrary)
                    } label: {
                        Label("从相册选图识别", systemImage: "photo.on.rectangle")
                    }
                    Button {
                        newFoodTarget = .create(defaultSpecies: activePet?.species, autoScan: nil)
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
                        Circle()
                            .fill(food.category.color)
                            .frame(width: 10, height: 10)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(food.name)
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                Text(food.mode.badgeLabel)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())

                                if food.mode == .ratio && food.isDryMatterBasis {
                                    Text("干物质折算")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(Color(hex: "#10B981"))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color(hex: "#10B981").opacity(0.14), in: Capsule())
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
                        newFoodTarget = .create(defaultSpecies: activePet?.species, autoScan: .camera)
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
                                Text(item.name)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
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
                if editingEntry == nil, let food = selectedFood, food.servingGrams > 0 {
                    let label = food.servingLabel.isEmpty ? "1份" : food.servingLabel
                    Button {
                        gramsText = PetFeedingStore.formatGrams(food.servingGrams)
                    } label: {
                        Text("常用 \(label) (\(PetFeedingStore.formatGrams(food.servingGrams))g)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color(hex: "#10B981").opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8).strokeBorder(Color(hex: "#10B981").opacity(0.45), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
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
        case .create(let petID, let slot):
            selectedPetID = petID
            mealSlot = slot
            let targetPet = store.pets.first(where: { $0.id == petID })
            if let first = foods(for: targetPet?.species, petID: petID, filter: foodFilter).first ?? store.foods.first {
                selectedFoodID = first.id
                gramsText = first.servingGrams > 0 ? PetFeedingStore.formatGrams(first.servingGrams) : "30"
            }
        case .edit(let entry):
            selectedPetID = entry.petID
            mealSlot = entry.mealSlot
            selectedFoodID = entry.foodID
            gramsText = PetFeedingStore.formatGrams(entry.grams)
            note = entry.note
        }
    }

    private func commitAction() {
        guard canSubmit else { return }
        if let entry = editingEntry {
            store.updateLogEntry(id: entry.id, mealSlot: mealSlot, grams: parsedGrams, note: note)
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

/// 悬浮弹出式进食项目选择列表：支持搜索、按配方/单一原料/适用宠物过滤、展示最近喂过
struct FoodPickerFloatingSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PetFeedingStore
    let pet: PetProfile?
    let selectedFoodID: UUID?
    let initialFilter: LogFoodFilter
    let onSelect: (FoodItem) -> Void
    let onCreateNew: (FoodScanAutoStart?) -> Void

    @State private var filter: LogFoodFilter = .recommended
    @State private var searchText: String = ""

    private var recommendedTitle: String {
        guard let species = pet?.species else { return "推荐" }
        return "\(species.emoji) \(species.shortLabel)用+通用"
    }

    private var filteredFoods: [FoodItem] {
        let sorted = store.foodsSorted(for: pet?.species, petID: pet?.id)
        let scoped: [FoodItem] = sorted.filter { item in
            switch filter {
            case .recommended:
                return pet?.species.map { item.suitableFor.matches($0) } ?? true
            case .ratio:
                return item.mode == .ratio
            case .single:
                return item.mode == .single
            case .all:
                return true
            }
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return scoped }
        return scoped.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.note.localizedCaseInsensitiveContains(query)
        }
    }

    private var recentFoods: [FoodItem] {
        guard searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              filter == .recommended || filter == .all else {
            return []
        }
        let recentIDs = store.recentFoodIDs(for: pet?.id)
        let allowedIDs = Set(filteredFoods.map(\.id))
        return Array(
            recentIDs
                .filter { allowedIDs.contains($0) }
                .compactMap { id in filteredFoods.first(where: { $0.id == id }) }
                .prefix(4)
        )
    }

    private var remainingFoods: [FoodItem] {
        let recentSet = Set(recentFoods.map(\.id))
        return filteredFoods.filter { !recentSet.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    searchBar
                    filterStrip
                }
                .padding(.horizontal)
                .padding(.top, 6)
                .padding(.bottom, 10)

                Divider()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if filteredFoods.isEmpty {
                            ContentUnavailableView {
                                Label("没有找到匹配的进食项目", systemImage: "magnifyingglass")
                            } description: {
                                Text("可切换上方筛选条件，或右上角新建 / 拍照识别")
                            } actions: {
                                Button("拍照识别包装") {
                                    dismiss()
                                    onCreateNew(.camera)
                                }
                                .buttonStyle(.borderedProminent)
                            }
                            .padding(.top, 24)
                        } else {
                            if !recentFoods.isEmpty {
                                sectionHeader("最近喂过")
                                ForEach(recentFoods) { item in
                                    pickerRow(item)
                                }
                            }

                            if !remainingFoods.isEmpty {
                                sectionHeader(recentFoods.isEmpty ? "全部可选项目 (\(remainingFoods.count))" : "其他项目 (\(remainingFoods.count))")
                                ForEach(remainingFoods) { item in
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
                            onCreateNew(.camera)
                        } label: {
                            Label("拍照识别成分表", systemImage: "camera")
                        }
                        Button {
                            dismiss()
                            onCreateNew(.photoLibrary)
                        } label: {
                            Label("从相册选图识别", systemImage: "photo.on.rectangle")
                        }
                        Button {
                            dismiss()
                            onCreateNew(nil)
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

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索名称或备注…", text: $searchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !searchText.isEmpty {
                Button {
                    searchText = ""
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

    private var filterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterPill(.recommended, title: recommendedTitle)
                filterPill(.ratio, title: "配方粮")
                filterPill(.single, title: "单一原料")
                filterPill(.all, title: "全部")
            }
        }
    }

    private func filterPill(_ target: LogFoodFilter, title: String) -> some View {
        let isSelected = filter == target
        return Button {
            filter = target
        } label: {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(
                    isSelected ? Color(hex: "#2563EB").opacity(0.16) : Color(uiColor: .secondarySystemGroupedBackground),
                    in: Capsule()
                )
                .overlay(
                    Capsule().strokeBorder(isSelected ? Color(hex: "#2563EB") : Color.clear, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 2)
    }

    private func pickerRow(_ food: FoodItem) -> some View {
        let isSelected = food.id == selectedFoodID
        let nut = food.nutrition
        return Button {
            onSelect(food)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Circle()
                    .fill(food.category.color)
                    .frame(width: 9, height: 9)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(food.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Text(food.suitableFor.emoji)
                            .font(.caption2)

                        Text(food.mode.badgeLabel)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())

                        if food.mode == .ratio && food.isDryMatterBasis {
                            Text("干物质")
                                .font(.caption2)
                                .foregroundStyle(Color(hex: "#10B981"))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Color(hex: "#10B981").opacity(0.14), in: Capsule())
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
