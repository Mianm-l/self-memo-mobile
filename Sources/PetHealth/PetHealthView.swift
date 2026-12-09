import SwiftUI

/// 宠物健康监测主视图：项圈状态、24 小时行为时间轴、14 天抓挠基线、异常告警。
/// 数据全部来自 PetHealthStore（BLE 直连项圈 + 本地分钟记录），无设备时走演示模式。
struct PetHealthView: View {

    @ObservedObject var feedingStore: PetFeedingStore
    @ObservedObject var healthStore: PetHealthStore
    @ObservedObject private var pushBridge = PetHealthPushBridge.shared

    @State private var showingBinding = false
    @State private var showingSettings = false
    @State private var selectedPetID: UUID?

    private static let cobaltBlue = Color(hex: "#2563EB")
    private static let mintGreen = Color(hex: "#10B981")
    private static let alertRed = Color(hex: "#EF4444")
    private static let amberOrange = Color(hex: "#F59E0B")

    private var currentPetID: UUID? {
        selectedPetID ?? feedingStore.activePet?.id
    }

    private var currentPet: PetProfile? {
        guard let currentPetID else { return nil }
        return feedingStore.pets.first(where: { $0.id == currentPetID }) ?? feedingStore.activePet
    }

    var body: some View {
        NavigationStack {
            Group {
                if feedingStore.pets.isEmpty {
                    emptyPetsView
                } else {
                    contentView
                }
            }
            .navigationTitle("健康监测")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showingSettings = true
                    } label: {
                        Label("设置", systemImage: "gearshape")
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        if let currentPetID { healthStore.refresh(petID: currentPetID) }
                    } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                    .disabled(currentPetID == nil || healthStore.syncState.isBusy)

                    Button {
                        showingBinding = true
                    } label: {
                        Label("绑定项圈", systemImage: "dot.radiowaves.left.and.right")
                    }
                }
            }
            .sheet(isPresented: $showingBinding) {
                if let pet = currentPet {
                    CollarBindingSheet(
                        store: healthStore,
                        pet: pet,
                        allPets: feedingStore.pets
                    )
                }
            }
            .sheet(isPresented: $showingSettings) {
                PetHealthSettingsSheet(store: healthStore, pets: feedingStore.pets)
            }
            .onAppear {
                if selectedPetID == nil { selectedPetID = feedingStore.activePet?.id }
                loadIfNeeded()
            }
            .onChange(of: currentPetID) { _, _ in
                loadIfNeeded()
            }
            .onChange(of: pushBridge.pendingLink) { _, newValue in
                guard let link = newValue else { return }
                if let petID = link.petID, feedingStore.pets.contains(where: { $0.id == petID }) {
                    selectedPetID = petID
                    healthStore.markAlertsRead(for: petID)
                }
                pushBridge.pendingLink = nil
            }
        }
    }

    // MARK: - 数据加载

    private func loadIfNeeded() {
        guard let petID = currentPetID else { return }
        if healthStore.summary(for: petID) == nil || healthStore.demoMode {
            healthStore.refresh(petID: petID)
        }
    }

    // MARK: - 主体

    private var contentView: some View {
        ScrollView {
            VStack(spacing: 14) {
                petSwitcher

                if healthStore.demoMode {
                    demoBanner
                }

                deviceCard

                if let summary = currentSummary {
                    kpiRow(summary: summary)
                    sleepActivityCard(summary: summary)
                    timelineCard(summary: summary)
                    baselineCard(summary: summary)
                } else {
                    noDataCard
                }

                alertsCard
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private var currentSummary: HealthSummary? {
        guard let petID = currentPetID else { return nil }
        return healthStore.summary(for: petID)
    }

    private var currentDevice: CollarDevice? {
        guard let petID = currentPetID else { return nil }
        return healthStore.device(for: petID)
    }

    private var petSwitcher: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(feedingStore.pets) { pet in
                    let isSelected = pet.id == currentPetID
                    Button {
                        selectedPetID = pet.id
                    } label: {
                        HStack(spacing: 6) {
                            Text(pet.species.emoji)
                            Text(pet.name)
                                .font(.subheadline.weight(.semibold))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            isSelected
                                ? Self.cobaltBlue.opacity(0.14)
                                : Color(uiColor: .secondarySystemGroupedBackground),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                isSelected ? Self.cobaltBlue : Color.clear,
                                lineWidth: 1.2
                            )
                        )
                        .foregroundStyle(isSelected ? Self.cobaltBlue : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var demoBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "sparkles")
                .foregroundStyle(Self.amberOrange)
            VStack(alignment: .leading, spacing: 3) {
                Text("当前为演示数据")
                    .font(.subheadline.weight(.semibold))
                Text("曲线由本地生成，用于预览图表与告警样式。绑定真实项圈后自动切换为设备数据。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("绑定") {
                showingBinding = true
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
        }
        .padding(12)
        .background(Self.amberOrange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var deviceCard: some View {
        let device = currentDevice
        let state = device?.connectionState() ?? .unknown

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: state.symbol)
                    .foregroundStyle(Color(hex: state.colorHex))
                Text(deviceTitle(device))
                    .font(.subheadline.weight(.bold))
                Text(state.label)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color(hex: state.colorHex).opacity(0.15), in: Capsule())
                    .foregroundStyle(Color(hex: state.colorHex))
                Spacer()
                if let device {
                    Text(device.batteryText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(device.batteryFraction < 0.2 ? Self.alertRed : .secondary)
                }
            }

            if let device {
                batteryBar(fraction: device.batteryFraction)

                HStack(spacing: 14) {
                    Label(lastSeenText(device.lastSeen), systemImage: "clock")
                    Label("固件 \(device.firmwareVersion)", systemImage: "cpu")
                    Spacer()
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    Text("还没有绑定项圈，绑定后可查看实时行为数据。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("去绑定") { showingBinding = true }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func batteryBar(fraction: Double) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color(uiColor: .tertiarySystemFill))
                Capsule()
                    .fill(fraction < 0.2 ? Self.alertRed : Self.mintGreen)
                    .frame(width: max(4, geometry.size.width * fraction))
            }
        }
        .frame(height: 6)
    }

    private func kpiRow(summary: HealthSummary) -> some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: 10),
                GridItem(.flexible(), spacing: 10)
            ],
            spacing: 10
        ) {
            kpiTile(
                title: "今日睡眠",
                value: hoursText(summary.sleepMinutesToday),
                unit: "小时",
                colorHex: BehaviorKind.deepSleep.colorHex,
                symbol: "moon.zzz.fill"
            )
            kpiTile(
                title: "今日活动",
                value: hoursText(summary.activeMinutesToday),
                unit: "小时",
                colorHex: BehaviorKind.active.colorHex,
                symbol: "figure.run"
            )
            kpiTile(
                title: "今日抓挠",
                value: "\(summary.scratchSecondsToday)",
                unit: "秒",
                colorHex: "#F59E0B",
                symbol: "hand.raised.fill"
            )
            kpiTile(
                title: "今日甩头",
                value: "\(summary.shakeCountToday)",
                unit: "次",
                colorHex: "#2563EB",
                symbol: "ear.fill"
            )
        }
    }

    private func sleepActivityCard(summary: HealthSummary) -> some View {
        let totals = summary.totals
        let sleepMinutes = Int(totals.deepSleepMinutes.rounded())
        let nightSleep = Int(totals.nightSleepMinutes.rounded())
        let daySleep = Int(totals.daySleepMinutes.rounded())

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("睡眠与活动")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Text("昨夜夜醒 \(summary.nightWakeCountLastNight) 次")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(durationText(sleepMinutes))
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("睡眠")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text("夜间 \(compactDuration(nightSleep)) · 日间 \(compactDuration(daySleep))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            BehaviorCompositionBar(totals: totals)

            HStack(spacing: 10) {
                compositionItem(.deepSleep, minutes: Int(totals.deepSleepMinutes.rounded()))
                compositionItem(.rest, minutes: Int(totals.restMinutes.rounded()))
                compositionItem(.active, minutes: Int(totals.activeMinutes.rounded()))
                compositionItem(.scratch, minutes: Int(totals.scratchMinutes.rounded()))
            }

            Divider()

            HStack(spacing: 12) {
                Text("近 14 天")
                    .font(.caption.weight(.semibold))
                Spacer()
                trendLegendDot(colorHex: BehaviorKind.deepSleep.colorHex, text: "睡眠")
                trendLegendDot(colorHex: BehaviorKind.active.colorHex, text: "活动")
            }

            if summary.hasDailySleepData {
                SleepActivityTrendChart(daily: summary.daily)
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(uiColor: .tertiarySystemFill))
                    .frame(height: 90)
                    .overlay(
                        Text("项圈记录不足 2 天，趋势图还没法画")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    )
            }

            Text("睡眠只统计深睡（连续静止 ≥ 20 分钟且无体位变化），白天小睡同样计入；静息是清醒但不动，既不算睡眠也不算活动。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func compositionItem(_ kind: BehaviorKind, minutes: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Circle()
                    .fill(Color(hex: kind.colorHex))
                    .frame(width: 6, height: 6)
                Text(kind.label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Text(compactDuration(minutes))
                .font(.caption.weight(.semibold))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func trendLegendDot(colorHex: String, text: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(Color(hex: colorHex))
                .frame(width: 8, height: 8)
            Text(text)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func hoursText(_ minutes: Int) -> String {
        String(format: "%.1f", Double(minutes) / 60)
    }

    /// 卡片标题用完整写法：7 小时 18 分
    private func durationText(_ minutes: Int) -> String {
        let clamped = max(0, minutes)
        let hours = clamped / 60
        let mins = clamped % 60
        if hours == 0 { return "\(mins) 分" }
        if mins == 0 { return "\(hours) 小时" }
        return "\(hours) 小时 \(mins) 分"
    }

    /// 并排展示用紧凑写法：7h18m
    private func compactDuration(_ minutes: Int) -> String {
        let clamped = max(0, minutes)
        let hours = clamped / 60
        let mins = clamped % 60
        if hours == 0 { return "\(mins)m" }
        if mins == 0 { return "\(hours)h" }
        return "\(hours)h\(mins)m"
    }

    private func kpiTile(title: String, value: String, unit: String, colorHex: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10))
                Text(title)
                    .font(.caption2)
            }
            .foregroundStyle(Color(hex: colorHex))

            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text(unit)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func timelineCard(summary: HealthSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("24 小时行为时间轴")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Text("按小时切片 · 虚线为当前时间")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            BehaviorTimelineChart(segments: summary.segments, day: Date())
            BehaviorLegend()
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func baselineCard(summary: HealthSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("14 天抓挠基线")
                    .font(.subheadline.weight(.bold))
                Spacer()
                if let baseline = summary.baseline {
                    Text("中位数 \(Int(baseline.scratchMedian))s · 样本 \(baseline.sampleDays) 天")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            ScratchBaselineChart(daily: summary.daily, baseline: summary.baseline)

            if let baseline = summary.baseline {
                Text("红线为 μ+2.5σ 告警上限，灰虚线为基线中位数。超过上限会推送提醒，回落到 \(Int(baseline.scratchResetBound)) 秒以下才解除。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var noDataCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 26))
                .foregroundStyle(.secondary)
            Text("还没有行为数据")
                .font(.subheadline.weight(.semibold))
            Text("项圈不联网，打开这一页会主动连一次把分钟记录拉到手机。想先看睡眠/活动统计长什么样，可在右上角设置里打开「演示数据」。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var alertsCard: some View {
        let items = currentPetID.map { healthStore.alerts(for: $0) } ?? []

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("异常提醒")
                    .font(.subheadline.weight(.bold))
                if !items.isEmpty {
                    Text("\(items.count)")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Self.alertRed.opacity(0.15), in: Capsule())
                        .foregroundStyle(Self.alertRed)
                }
                Spacer()
                if !items.isEmpty, let petID = currentPetID {
                    Button("全部已读") {
                        healthStore.markAlertsRead(for: petID)
                    }
                    .font(.caption2)
                }
            }

            if items.isEmpty {
                Text("暂无异常见闻。抓挠或甩头超过基线、设备失联、电量过低时会出现在这里。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(items.prefix(4)) { alert in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: alert.kind.symbol)
                            .font(.system(size: 12))
                            .foregroundStyle(alert.isRead ? Color.secondary : Self.alertRed)
                            .frame(width: 16)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(alert.kind.title)
                                .font(.caption.weight(.semibold))
                            Text(alert.message)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Text(relativeText(alert.createdAt))
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var emptyPetsView: some View {
        ContentUnavailableView {
            Label("还没有宠物档案", systemImage: "pawprint")
        } description: {
            Text("先在「宠物进食」里添加宠物，健康监测会按宠物分别绑定项圈。")
        }
    }

    // MARK: - 文案

    private func deviceTitle(_ device: CollarDevice?) -> String {
        guard let device, !device.displayName.isEmpty else { return "项圈" }
        return device.displayName
    }

    private func lastSeenText(_ date: Date?) -> String {
        guard let date else { return "尚未上报" }
        return "上报于 " + relativeText(date)
    }

    private func relativeText(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}
