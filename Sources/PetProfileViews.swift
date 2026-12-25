import SwiftUI

enum PetEditorTarget: Identifiable {
    case create
    case edit(PetProfile)

    var id: String {
        switch self {
        case .create: return "create"
        case .edit(let pet): return pet.id.uuidString
        }
    }
}

/// 多宠物管理弹窗：查看所有猫狗今日热量进度、切换当前宠物或新增/编辑档案
struct PetManagerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PetFeedingStore
    @State private var editorTarget: PetEditorTarget?
    @State private var showingBackupSheet = false
    @State private var showingPDFExportSheet = false

    var body: some View {
        NavigationStack {
            List {
                if store.pets.isEmpty {
                    ContentUnavailableView {
                        Label("还没有添加宠物", systemImage: "pawprint")
                    } description: {
                        Text("添加你的猫咪或狗狗，系统会按体重估算每日建议热量")
                    } actions: {
                        Button("添加宠物") {
                            editorTarget = .create
                        }
                        .buttonStyle(AppPrimaryPillButtonStyle())
                    }
                } else {
                    Section {
                        ForEach(store.pets) { pet in
                            petRow(pet)
                        }
                    } footer: {
                        Text("点击宠物可直接切换日报视角，点右侧「编辑」修改体重或目标热量。")
                    }
                    .listRowBackground(AppTheme.cardBackground)
                }

                Section("数据备份与导出") {
                    if !store.pets.isEmpty {
                        Button {
                            showingPDFExportSheet = true
                        } label: {
                            Label("分宠导出喂食报告 PDF", systemImage: "doc.text.fill")
                        }
                    }

                    Button {
                        showingBackupSheet = true
                    } label: {
                        Label("全量导出 / 导入备份", systemImage: "arrow.up.arrow.down.circle")
                    }
                }
                .listRowBackground(AppTheme.cardBackground)
            }
            .appFormSurface()
            .navigationTitle("宠物列表 (\(store.pets.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        editorTarget = .create
                    } label: {
                        Label("新增", systemImage: "plus")
                    }
                }
            }
            .sheet(item: $editorTarget) { target in
                PetEditorSheet(store: store, target: target)
            }
            .sheet(isPresented: $showingBackupSheet) {
                PetFeedingBackupSheet(store: store)
            }
            .sheet(isPresented: $showingPDFExportSheet) {
                FeedingReportExportSheet(store: store, initialPetID: store.activePet?.id)
            }
        }
    }

    private func petRow(_ pet: PetProfile) -> some View {
        let summary = store.summary(for: pet.id, on: store.selectedDate)
        let isSelected = store.activePet?.id == pet.id
        let target = Swift.max(1, pet.dailyTargetKcal)
        let pct = Int(((summary.totalKcal / target) * 100).rounded())

        return HStack(spacing: 12) {
            Button {
                store.selectPet(id: pet.id)
                dismiss()
            } label: {
                HStack(spacing: 10) {
                    Text(pet.species.emoji)
                        .appFont(.title2)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(pet.name)
                                .appFont(.subheadline.weight(.bold))
                                .foregroundStyle(.primary)
                            Text("\(pet.species.shortLabel) · \(PetFeedingStore.formatDecimal(pet.weightKg))kg")
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(AppTheme.innerFill, in: Capsule())
                        }
                        Text("当日已摄入 \(Int(summary.totalKcal.rounded())) / \(Int(pet.dailyTargetKcal.rounded())) kcal (\(pct)%)")
                            .appFont(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(AppTheme.brand)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button("编辑") {
                editorTarget = .edit(pet)
            }
            .buttonStyle(AppSecondaryPillButtonStyle(compact: true))
        }
        .padding(.vertical, 2)
    }
}

/// 新增 / 编辑单个宠物档案（支持猫/狗品种切换及 RER/MER 热量辅助估算）
struct PetEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PetFeedingStore
    let target: PetEditorTarget

    @State private var name: String = ""
    @State private var species: PetSpecies = .cat
    @State private var weightText: String = "4.0"
    @State private var merFactor: Double = 1.2
    @State private var targetKcalText: String = "238"
    @State private var sex: PetSex = .unknown
    @State private var breed: String = ""
    @State private var ageText: String = ""
    @State private var hasBirthDate: Bool = false
    @State private var birthDate: Date = Date()
    @State private var showDeleteConfirm = false
    @State private var weightLogTarget: WeightLogTarget?
    @FocusState private var focusedField: Field?

    private enum Field {
        case name, weight, target, breed, age
    }

    private var existingPet: PetProfile? {
        if case .edit(let pet) = target { return pet }
        return nil
    }

    /// 档案的最新值：记录体重后档案体重会被同步，这里不能读打开编辑器时的快照
    private var livePet: PetProfile? {
        guard let pet = existingPet else { return nil }
        return store.pets.first(where: { $0.id == pet.id }) ?? pet
    }

    /// 已有称重记录时，档案体重由体重记录自动同步，这里不再手动填写
    private var usesWeightLogs: Bool {
        guard let pet = existingPet else { return false }
        return store.weightLogs.contains { $0.petID == pet.id }
    }

    private var parsedWeight: Double {
        if usesWeightLogs, let pet = livePet {
            return Swift.max(0.2, pet.weightKg)
        }
        return Swift.max(0.2, parseNumber(weightText) ?? 4.0)
    }

    private var parsedTarget: Double {
        Swift.max(10, parseNumber(targetKcalText) ?? estimatedMER)
    }

    private var estimatedRER: Double {
        PetSpecies.calculateRER(weightKg: parsedWeight)
    }

    private var estimatedMER: Double {
        PetSpecies.calculateMER(weightKg: parsedWeight, factor: merFactor)
    }

    private var isValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && parsedTarget > 0
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    Picker("物种", selection: $species) {
                        ForEach(PetSpecies.allCases) { item in
                            Text("\(item.emoji) \(item.label)").tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: species) { _, newSpecies in
                        merFactor = newSpecies.defaultMERFactor
                        if existingPet == nil {
                            let defaultWeight = newSpecies == .cat ? 4.0 : 10.0
                            weightText = PetFeedingStore.formatDecimal(defaultWeight)
                            let suggested = PetSpecies.calculateMER(weightKg: defaultWeight, factor: merFactor)
                            targetKcalText = String(Int(suggested.rounded()))
                        }
                    }

                    HStack {
                        Text("昵称")
                        Spacer()
                        TextField("如：Mouse / 豆包", text: $name)
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .name)
                    }

                    HStack {
                        Text("每日目标热量")
                        Spacer()
                        TextField("260", text: $targetKcalText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .focused($focusedField, equals: .target)
                            .frame(width: 90)
                        Text("kcal")
                            .foregroundStyle(.secondary)
                    }
                }
                .listRowBackground(AppTheme.cardBackground)

                Section {
                    if usesWeightLogs, let pet = livePet {
                        HStack(spacing: 10) {
                            Text("体重")
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("\(WeightFormat.kg(pet.weightKg)) kg")
                                    .appFont(.body.weight(.semibold).monospacedDigit())
                                Text("按体重记录自动更新")
                                    .appFont(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Button("记体重") {
                                weightLogTarget = .create(petID: pet.id)
                            }
                            .buttonStyle(AppSecondaryPillButtonStyle(compact: true))
                        }
                    } else {
                        HStack {
                            Text("体重")
                            Spacer()
                            TextField("4.0", text: $weightText)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .monospacedDigit()
                                .focused($focusedField, equals: .weight)
                                .frame(width: 80)
                            Text("kg")
                                .foregroundStyle(.secondary)
                        }
                    }

                    Picker("生理阶段系数", selection: $merFactor) {
                        ForEach(species.merFactorPresets) { preset in
                            Text(preset.label).tag(preset.factor)
                        }
                    }

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("RER ≈ \(Int(estimatedRER.rounded())) kcal")
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                            Text("建议每日 \(Int(estimatedMER.rounded())) kcal")
                                .appFont(.subheadline.weight(.semibold))
                        }
                        .monospacedDigit()
                        Spacer()
                        Button("填入目标") {
                            targetKcalText = String(Int(estimatedMER.rounded()))
                            focusedField = nil
                        }
                        .buttonStyle(AppPrimaryPillButtonStyle(compact: true))
                    }
                } header: {
                    Text("\(species.emoji) \(species.shortLabel)用 RER / MER 热量估算助手")
                } footer: {
                    Text("公式：RER = 70 × 体重(kg)^0.75，再乘以绝育与活跃度系数。有称重记录后，体重取最近记录算出的有效体重；实际食量请结合体态与便便情况微调。")
                }
                .listRowBackground(AppTheme.cardBackground)

                Section("病史基础信息（可选）") {
                    Picker("性别/绝育", selection: $sex) {
                        ForEach(PetSex.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }

                    HStack {
                        Text("品种")
                        Spacer()
                        TextField("如：中华田园犬 / 银渐层", text: $breed)
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .breed)
                    }

                    Toggle("按出生日期自动算年龄", isOn: $hasBirthDate)

                    if hasBirthDate {
                        DatePicker("出生日期", selection: $birthDate, in: ...Date(), displayedComponents: .date)
                    } else {
                        HStack {
                            Text("年龄描述")
                            Spacer()
                            TextField("如：12岁 / 2岁半", text: $ageText)
                                .multilineTextAlignment(.trailing)
                                .focused($focusedField, equals: .age)
                        }
                    }
                }
                .listRowBackground(AppTheme.cardBackground)

                if existingPet != nil {
                    Section {
                        Button("删除该宠物及历史喂食记录", role: .destructive) {
                            showDeleteConfirm = true
                        }
                    }
                    .listRowBackground(AppTheme.cardBackground)
                }
            }
            .appFormSurface()
            .navigationTitle(existingPet == nil ? "新增宠物" : "编辑宠物")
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
                    Button("完成") { focusedField = nil }
                }
            }
            .onAppear {
                loadInitialValues()
            }
            .alert("确认删除宠物？", isPresented: $showDeleteConfirm) {
                Button("删除", role: .destructive) {
                    if let pet = existingPet {
                        store.deletePet(id: pet.id)
                    }
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("删除后将同时清除「\(name)」的按天喂食明细和体重记录，已设定的食物项目库会保留。")
            }
            .sheet(item: $weightLogTarget) { target in
                if let pet = livePet {
                    PetWeightEntrySheet(store: store, pet: pet, target: target)
                }
            }
        }
    }

    private func loadInitialValues() {
        if let pet = existingPet {
            name = pet.name
            species = pet.species
            weightText = PetFeedingStore.formatDecimal(pet.weightKg)
            merFactor = pet.merFactor
            targetKcalText = String(Int(pet.dailyTargetKcal.rounded()))
            sex = pet.sex
            breed = pet.breed
            ageText = pet.ageText
            if let existingBirth = pet.birthDate {
                hasBirthDate = true
                birthDate = existingBirth
            } else {
                hasBirthDate = false
                birthDate = Date()
            }
        } else {
            species = .cat
            merFactor = PetSpecies.cat.defaultMERFactor
            weightText = "4.0"
            let suggested = PetSpecies.calculateMER(weightKg: 4.0, factor: merFactor)
            targetKcalText = String(Int(suggested.rounded()))
            sex = .unknown
            breed = ""
            ageText = ""
            hasBirthDate = false
            birthDate = Date()
        }
    }

    private func saveAndClose() {
        let pet = PetProfile(
            id: existingPet?.id ?? UUID(),
            name: name,
            species: species,
            weightKg: parsedWeight,
            merFactor: merFactor,
            dailyTargetKcal: parsedTarget,
            sex: sex,
            breed: breed.trimmingCharacters(in: .whitespacesAndNewlines),
            ageText: hasBirthDate ? "" : ageText.trimmingCharacters(in: .whitespacesAndNewlines),
            birthDate: hasBirthDate ? birthDate : nil,
            allergies: existingPet?.allergies ?? [],
            chronicConditions: existingPet?.chronicConditions ?? [],
            trackedIndicatorCodes: existingPet?.trackedIndicatorCodes ?? []
        )
        store.savePet(pet)
        dismiss()
    }

    private func parseNumber(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
    }
}
