import SwiftUI

/// 记体重 / 编辑体重记录弹窗：边输入边判定，并按保存后的有效体重给出每日所需
struct PetWeightEntrySheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PetFeedingStore
    let pet: PetProfile
    let target: WeightLogTarget

    @State private var weightText: String = ""
    @State private var measuredAt: Date = Date()
    @State private var condition: WeightCondition = .fasted
    @State private var isManualCondition = false
    @State private var note: String = ""
    /// nil 表示用户还没动过「同步更新每日目标」的开关，此时按当前目标是否跟着公式走来决定默认值
    @State private var targetSyncOverride: Bool?
    @State private var showHoldSubtraction = false
    @State private var holdTotalText: String = ""
    @State private var holdPersonText: String = ""
    @State private var didLoad = false
    @FocusState private var focusedField: Field?

    private enum Field {
        case weight, holdTotal, holdPerson, note
    }

    private static let cobaltBlue = AppTheme.brand
    private static let mintGreen = AppTheme.success
    private static let targetSyncThreshold = 0.02

    /// 弹窗当前输入对应的全部推导结果，每次渲染只算一遍
    private struct DraftModel {
        /// 按进食记录自动推断的条件说明
        let autoContext: WeightFeedingContext
        /// 最终采用的上下文（手动指定时用手动值）
        let context: WeightFeedingContext
        /// 称重时刻（不含本条）的有效体重
        let baselineKg: Double?
        /// 本次读数的判定；还没输入体重时为 nil，此时不下判定
        let verdict: WeightReadingVerdict?
        /// 保存后的有效体重
        let effectiveKg: Double
        let rerKcal: Int
        let suggestedKcal: Int
        let diffRatio: Double
        let showsTargetSync: Bool
    }

    // MARK: - Derived

    private var editingEntry: PetWeightEntry? {
        if case .edit(let entry) = target { return entry }
        return nil
    }

    private var parsedWeight: Double? {
        let cleaned = weightText.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(cleaned), value > 0 else { return nil }
        return Swift.min(200.0, value)
    }

    /// 除编辑中的这条以外的全部记录（时间升序）
    private var otherEntries: [PetWeightEntry] {
        store.weightEntries(for: pet.id).filter { $0.id != editingEntry?.id }
    }

    /// 最近一次早于当前称重时间的读数，没有则取全部记录里最近的一次
    private var lastWeightKg: Double? {
        let earlier = otherEntries.filter { $0.measuredAt <= measuredAt }
        return (earlier.last ?? otherEntries.last)?.weightKg
    }

    private var draftEntry: PetWeightEntry {
        PetWeightEntry(
            petID: pet.id,
            measuredAt: measuredAt,
            weightKg: parsedWeight ?? 0,
            condition: condition,
            isManualCondition: isManualCondition,
            note: note
        )
    }

    /// 当前每日目标是否一直跟着公式走（与档案体重按系数算出的值相差不到 3%）
    private var targetFollowsFormula: Bool {
        guard pet.dailyTargetKcal > 0 else { return false }
        let formulaKcal = PetSpecies.calculateMER(weightKg: pet.weightKg, factor: pet.merFactor)
        return abs(formulaKcal - pet.dailyTargetKcal) / pet.dailyTargetKcal < 0.03
    }

    private var factorText: String {
        String(format: "%.1f×", pet.merFactor)
    }

    private var targetSyncBinding: Binding<Bool> {
        Binding(
            get: { targetSyncOverride ?? targetFollowsFormula },
            set: { targetSyncOverride = $0 }
        )
    }

    /// 称重条件选择器的绑定：只有用户亲手选择才算「手动指定」。
    /// 不能用 onChange(of: condition) 判断，否则自动推断写入条件时也会被误标成手动
    private var conditionBinding: Binding<WeightCondition> {
        Binding(
            get: { condition },
            set: { newValue in
                condition = newValue
                isManualCondition = true
            }
        )
    }

    private func buildModel() -> DraftModel {
        let others = otherEntries
        var autoDraft = draftEntry
        autoDraft.isManualCondition = false

        let autoContext = PetWeightAnalyzer.feedingContext(for: autoDraft, feedingLogs: store.logs, pet: pet)
        let resolvedContext = PetWeightAnalyzer.feedingContext(for: draftEntry, feedingLogs: store.logs, pet: pet)
        let factors = PetWeightAnalyzer.factors(
            from: PetWeightAnalyzer.analyze(entries: others, feedingLogs: store.logs, pet: pet).readings
        )
        let baseline = PetWeightAnalyzer.effectiveWeight(
            entries: others.filter { $0.measuredAt <= measuredAt },
            factors: factors,
            asOf: measuredAt
        )
        // 还没输入体重时不下判定，否则会拿 0 kg 去比、恒为「偏低」
        let liveVerdict = parsedWeight.map { weight in
            PetWeightAnalyzer.verdict(
                weightKg: weight,
                measuredAt: measuredAt,
                context: resolvedContext,
                baselineKg: baseline?.value,
                dailyTargetKcal: pet.dailyTargetKcal
            )
        }

        let projected: EffectiveWeightResult
        if parsedWeight != nil,
           let computed = PetWeightAnalyzer.effectiveWeight(entries: others + [draftEntry], factors: factors, asOf: Date()) {
            projected = computed
        } else {
            projected = EffectiveWeightResult(value: pet.weightKg, sampleCount: 0, usesProfileFallback: true)
        }

        let suggested = Int(PetSpecies.calculateMER(weightKg: projected.value, factor: pet.merFactor).rounded())
        let diffRatio: Double
        if pet.dailyTargetKcal > 0 {
            diffRatio = abs(Double(suggested) - pet.dailyTargetKcal) / pet.dailyTargetKcal
        } else {
            diffRatio = 0
        }

        return DraftModel(
            autoContext: autoContext,
            context: resolvedContext,
            baselineKg: baseline?.value,
            verdict: liveVerdict,
            effectiveKg: projected.value,
            rerKcal: Int(PetSpecies.calculateRER(weightKg: projected.value).rounded()),
            suggestedKcal: suggested,
            diffRatio: diffRatio,
            showsTargetSync: diffRatio >= Self.targetSyncThreshold
        )
    }

    // MARK: - View

    var body: some View {
        let model = buildModel()

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    petHeader
                    weightInputSection
                    if showHoldSubtraction {
                        holdSubtractionSection
                    }
                    quickChipRow(model: model)
                    conditionSection(model: model)
                    verdictSection(model: model)
                    dailyTargetSection(model: model)
                    noteSection
                    saveButton(model: model)
                }
                .padding()
            }
            .background(AppTheme.pageBackground)
            .navigationTitle(editingEntry == nil ? "记体重" : "编辑体重")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { focusedField = nil }
                }
            }
            .onAppear {
                if !didLoad {
                    didLoad = true
                    loadInitialState()
                }
            }
            .onChange(of: measuredAt) { _, _ in
                // 改了称重时间后，自动判断的条件可能跟着变
                if !isManualCondition {
                    condition = buildModel().autoContext.condition
                }
            }
        }
        .presentationDragIndicator(.visible)
    }

    private var petHeader: some View {
        HStack(spacing: 6) {
            Text("\(pet.species.emoji) \(pet.name)")
                .appFont(.subheadline.weight(.semibold))
            Text("\(pet.species.shortLabel) · 系数 \(factorText)")
                .appFont(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    // MARK: - Weight Input

    private var weightInputSection: some View {
        HStack(spacing: 8) {
            VStack(spacing: 6) {
                stepButton("-0.1") { adjustWeight(by: -0.1) }
                stepButton("-0.01") { adjustWeight(by: -0.01) }
            }

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                TextField("0.00", text: $weightText)
                    .keyboardType(.decimalPad)
                    .appFont(.system(size: 30, weight: .bold).monospacedDigit())
                    .multilineTextAlignment(.trailing)
                    .focused($focusedField, equals: .weight)
                Text("kg")
                    .appFont(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)

            VStack(spacing: 6) {
                stepButton("+0.01") { adjustWeight(by: 0.01) }
                stepButton("+0.1") { adjustWeight(by: 0.1) }
            }
        }
        .padding(12)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private func stepButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            focusedField = nil
            action()
        } label: {
            Text(title)
                .appFont(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(.primary)
                .frame(width: 52, height: 32)
                .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }

    /// 输入框为空时，以上一次读数为基准增减
    private func adjustWeight(by delta: Double) {
        let base = parsedWeight ?? (lastWeightKg ?? pet.weightKg)
        weightText = WeightFormat.kg(Swift.max(0.2, base + delta))
    }

    // MARK: - Hold & Subtract

    /// 没有宠物秤时：抱着宠物上秤，再减去人的体重
    private var holdSubtractionSection: some View {
        let diff: Double?
        if let total = parseNumber(holdTotalText), let person = parseNumber(holdPersonText) {
            diff = Swift.max(0, total - person)
        } else {
            diff = nil
        }

        return HStack(spacing: 8) {
            holdField(title: "人 + 宠", text: $holdTotalText, field: .holdTotal)
            Image(systemName: "minus")
                .appFont(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            holdField(title: "人", text: $holdPersonText, field: .holdPerson)
            Image(systemName: "equal")
                .appFont(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if let diff = diff, diff > 0 {
                Text(WeightFormat.kg(diff))
                    .appFont(.title3.weight(.bold).monospacedDigit())
                Button("填入") {
                    weightText = WeightFormat.kg(diff)
                    focusedField = nil
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else {
                Text("kg")
                    .appFont(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private func holdField(title: String, text: Binding<String>, field: Field) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .appFont(.caption2)
                .foregroundStyle(.secondary)
            TextField("0.00", text: text)
                .keyboardType(.decimalPad)
                .appFont(.subheadline.weight(.semibold).monospacedDigit())
                .focused($focusedField, equals: field)
        }
        .frame(maxWidth: .infinity)
    }

    private func parseNumber(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
    }

    // MARK: - Quick Chips

    private func quickChipRow(model: DraftModel) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Text("快捷")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                if let lastKg = lastWeightKg {
                    chip("上次 \(WeightFormat.kg(lastKg))") {
                        weightText = WeightFormat.kg(lastKg)
                        focusedField = nil
                    }
                }
                if let baselineKg = model.baselineKg {
                    chip("有效体重 \(WeightFormat.kg(baselineKg))") {
                        weightText = WeightFormat.kg(baselineKg)
                        focusedField = nil
                    }
                }
                chip(showHoldSubtraction ? "收起抱称相减" : "抱称相减 ›") {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showHoldSubtraction.toggle()
                    }
                }
            }
        }
    }

    private func chip(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            focusedField = nil
            action()
        } label: {
            Text(title)
                .appFont(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(Self.cobaltBlue)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Self.cobaltBlue.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Self.cobaltBlue.opacity(0.4), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Condition

    private func conditionSection(model: DraftModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("称重条件")
                    .appFont(.subheadline)
                Spacer()
                DatePicker(
                    "",
                    selection: $measuredAt,
                    in: ...Date(),
                    displayedComponents: [.date, .hourAndMinute]
                )
                .labelsHidden()
            }

            Text(automaticReasonText(model.autoContext))
                .appFont(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Picker("称重条件", selection: conditionBinding) {
                ForEach(WeightCondition.allCases) { item in
                    Text(item.label).tag(item)
                }
            }
            .pickerStyle(.segmented)

            if isManualCondition {
                Button {
                    isManualCondition = false
                    condition = buildModel().autoContext.condition
                } label: {
                    Text("已手动指定 · 恢复自动判断")
                        .appFont(.caption2.weight(.semibold))
                        .foregroundStyle(Self.cobaltBlue)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private func automaticReasonText(_ context: WeightFeedingContext) -> String {
        var parts = ["自动判断：\(WeightFormat.hoursSinceMeal(context.hoursSinceLastMeal))"]
        if context.condition == .postMeal {
            parts.append("已吃约 \(Int(context.eatenGramsInWindow.rounded()))g")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Verdict

    /// 还没输入体重时不下判定，只说明会跟谁比
    @ViewBuilder
    private func verdictSection(model: DraftModel) -> some View {
        if let verdict = model.verdict {
            readingVerdictSection(model: model, verdict: verdict)
        } else {
            emptyVerdictSection(model: model)
        }
    }

    private func readingVerdictSection(model: DraftModel, verdict: WeightReadingVerdict) -> some View {
        let color = verdict.color

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("实时解读")
                    .appFont(.caption.weight(.semibold))
                Spacer()
                Text(verdict.label)
                    .appFont(.caption2.weight(.semibold))
                    .foregroundStyle(color)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(color.opacity(0.18), in: Capsule())
            }

            // 走到这里说明已经输入了体重，取不到差值只会是因为没有可比的记录
            if let baselineKg = model.baselineKg, let deltaKg = parsedWeight.map({ $0 - baselineKg }) {
                let deltaPct = baselineKg > 0 ? deltaKg / baselineKg * 100.0 : 0
                Text("比有效体重 \(WeightFormat.kg(baselineKg)) kg \(deltaKg >= 0 ? "高" : "低") \(WeightFormat.kg(abs(deltaKg))) kg（\(WeightFormat.signedPct(deltaPct))）")
                    .appFont(.subheadline.monospacedDigit())
            } else {
                Text("这是第一条体重记录")
                    .appFont(.subheadline.monospacedDigit())
            }

            Text(verdictExplanation(model, verdict: verdict))
                .appFont(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            Text(verdictHeadline(verdict))
                .appFont(.caption.weight(.semibold))
            Text(verdictFooter(model, verdict: verdict))
                .appFont(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    /// 没输入体重时的占位：有历史记录就提示会跟谁比，没有就说明这条会是起点
    private func emptyVerdictSection(model: DraftModel) -> some View {
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("实时解读")
                    .appFont(.caption.weight(.semibold))
                Spacer()
                Text("待输入")
                    .appFont(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color(uiColor: .secondarySystemFill), in: Capsule())
            }

            Text(emptyVerdictHint(model.baselineKg))
                .appFont(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private func emptyVerdictHint(_ baselineKg: Double?) -> String {
        if let baselineKg = baselineKg {
            return "输入体重后，与有效体重 \(WeightFormat.kg(baselineKg)) kg 比较给出解读"
        }
        return "这是第一条体重记录，保存后作为有效体重的起点"
    }

    private func verdictExplanation(_ model: DraftModel, verdict: WeightReadingVerdict) -> String {
        switch verdict {
        case .baseline:
            return "之前没有可比的称重记录，保存后作为有效体重的起点。"
        case .normal:
            return "在正常波动带以内，属于称重误差与日常起伏。"
        case .postMealSpike:
            let eaten = Int(model.context.eatenGramsInWindow.rounded())
            let window = Int(PetWeightAnalyzer.postMealWindowHours(for: pet.species))
            return "≈ 近 \(window) 小时吃下的约 \(eaten)g 食物还在肠胃里，偏高幅度与进食量相符。"
        case .fastedLow:
            return "超出正常波动带，但已是晚间、今天又吃得少，偏低与肠胃排空相符。"
        case .pendingHigh:
            return "超出正常波动带，且没有足够的进食量可以解释。"
        case .pendingLow:
            return "超出正常波动带，空腹读数偏低是值得留意的信号。"
        }
    }

    private func verdictHeadline(_ verdict: WeightReadingVerdict) -> String {
        switch verdict {
        case .baseline: return "首次记录"
        case .normal: return "判定：正常波动"
        case .postMealSpike: return "判定：只是吃撑了，不是真的变重"
        case .fastedLow: return "判定：空腹偏低，先不算真的瘦"
        case .pendingHigh: return "判定：偏高，先观察"
        case .pendingLow: return "判定：偏低，待复测"
        }
    }

    private func verdictFooter(_ model: DraftModel, verdict: WeightReadingVerdict) -> String {
        let factor = PetWeightAnalyzer.weightFactor(condition: model.context.condition, verdict: verdict)
        let weightNote = "本次读数按 \(Int((factor * 100).rounded()))% 权重计入有效体重"
        switch verdict {
        case .baseline:
            return "之后的读数将与有效体重比较"
        case .normal, .postMealSpike:
            return weightNote
        case .fastedLow:
            return "\(weightNote)；若其实已喂过，请把条件改为「餐后」"
        case .pendingHigh, .pendingLow:
            return "建议连续 3 天空腹复测，持续偏离才算真的变化"
        }
    }

    // MARK: - Daily Target

    private func dailyTargetSection(model: DraftModel) -> some View {
        let currentTarget = Int(pet.dailyTargetKcal.rounded())

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("每日所需")
                    .appFont(.subheadline)
                Text("保存后有效体重 \(WeightFormat.kg(model.effectiveKg)) kg × \(factorText)")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("\(model.suggestedKcal)")
                    .appFont(.title2.weight(.bold).monospacedDigit())
                    .foregroundStyle(Self.cobaltBlue)
                Text("kcal/日")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                Text("RER \(model.rerKcal)")
                    .appFont(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text("当前目标 \(currentTarget)")
                    .appFont(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Divider()

            if model.showsTargetSync {
                Toggle(isOn: targetSyncBinding) {
                    Text("同步更新每日目标 \(currentTarget) → \(model.suggestedKcal)")
                        .appFont(.subheadline.monospacedDigit())
                }
                .tint(Self.mintGreen)
            } else {
                Text("与当前目标仅差 \(abs(model.suggestedKcal - currentTarget)) kcal，无需调整")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    // MARK: - Note & Save

    private var noteSection: some View {
        HStack {
            Text("备注")
                .appFont(.subheadline)
                .foregroundStyle(.secondary)
            TextField("选填（如：医院称重）", text: $note)
                .appFont(.subheadline)
                .multilineTextAlignment(.trailing)
                .focused($focusedField, equals: .note)
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private func saveButton(model: DraftModel) -> some View {
        let isEnabled = parsedWeight != nil

        return Button {
            save(model: model)
        } label: {
            Text(editingEntry == nil ? "保存体重" : "保存修改")
                .appFont(.body.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(
                    isEnabled ? Self.cobaltBlue : Color(uiColor: .tertiarySystemFill),
                    in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
                )
                .foregroundStyle(isEnabled ? Color.white : Color.secondary)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
    }

    // MARK: - Actions

    private func loadInitialState() {
        if let entry = editingEntry {
            weightText = WeightFormat.kg(entry.weightKg)
            measuredAt = entry.measuredAt
            condition = entry.condition
            isManualCondition = entry.isManualCondition
            note = entry.note
        } else {
            measuredAt = Date()
            condition = buildModel().autoContext.condition
        }
    }

    private func save(model: DraftModel) {
        guard let weight = parsedWeight else { return }

        let entry = PetWeightEntry(
            id: editingEntry?.id ?? UUID(),
            petID: pet.id,
            measuredAt: measuredAt,
            weightKg: (weight * 100).rounded() / 100,
            condition: condition,
            isManualCondition: isManualCondition,
            note: note
        )

        var syncKcal: Double?
        if model.showsTargetSync, targetSyncBinding.wrappedValue {
            syncKcal = Double(model.suggestedKcal)
        }

        store.saveWeightLog(entry, syncDailyTargetKcal: syncKcal)
        dismiss()
    }
}
