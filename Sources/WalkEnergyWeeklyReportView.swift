import SwiftUI
import Charts

/// 能量结余周报页：近 7 天（不含今天）结余、体重变化、遛狗概览与环比，可导出单页 A4 PDF
struct WalkEnergyWeeklyReportView: View {
    @ObservedObject var store: PetFeedingStore
    @State private var clockNow = Date()
    @State private var shareItem: ShareItem?
    @State private var exportError: String?

    private static let cobaltBlue = AppTheme.brand
    private static let mintGreen = AppTheme.success
    private static let amberOrange = AppTheme.warning

    struct ShareItem: Identifiable {
        let id = UUID()
        let url: URL
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日"
        return formatter
    }()

    var body: some View {
        Group {
            if let pet = store.activePet {
                content(for: pet)
            } else {
                Text("还没有添加宠物")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("能量结余周报")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let pet = store.activePet {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        exportPDF(for: pet)
                    } label: {
                        Label("导出 PDF", systemImage: "doc.richtext")
                    }
                }
            }
        }
        .sheet(item: $shareItem) { item in
            shareSheet(item)
        }
        .alert("导出失败", isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
        .onReceive(WalkHomeClock.timer) { now in
            clockNow = now
        }
    }

    private func content(for pet: PetProfile) -> some View {
        let report = makeReport(for: pet)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: AppTheme.sectionSpacing) {
                headerCard(report)
                energyCard(report)
                chartCard(report)
                walkCard(report)
                dailyCard(report)
                Text("这是估算，误差可能在 10% 以上，只看趋势不看单日。灰柱是摄入未记录的日子，不参与校准。")
                    .appFont(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .appTabBarBottomInset()
        }
        .background(AppTheme.pageBackground)
    }

    private func makeReport(for pet: PetProfile) -> WalkEnergyWeeklyReport {
        let weightAnalysis = store.weightAnalysis(for: pet, now: clockNow)
        let factors = Dictionary(
            weightAnalysis.readings.map { ($0.entry.id, $0.factor) },
            uniquingKeysWith: { current, _ in current }
        )
        return WalkEnergyWeeklyReportAnalyzer.build(
            pet: pet,
            sessions: store.walkSessions(for: pet.id),
            restDayMarks: store.restDayMarks.filter { $0.petID == pet.id },
            feedingLogs: store.logs.filter { $0.petID == pet.id },
            weightEntries: weightAnalysis.readings.map(\.entry),
            weightFactors: factors,
            now: clockNow
        )
    }

    // MARK: 卡片

    private func headerCard(_ report: WalkEnergyWeeklyReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(report.petName) · 近 7 天")
                        .appFont(.subheadline.weight(.bold))
                    Text(rangeText(report))
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if report.isCalibrated {
                    AppBadge(text: "已校准", color: Self.mintGreen)
                } else {
                    AppBadge(text: "遛狗系数 \(String(format: "%.2f", report.walkCoefficient)) · 未校准", color: AppTheme.neutralData)
                }
            }
            Text(report.summarySentence)
                .appFont(.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            Text("数据完整 \(report.validDayCount)/\(report.days.count) 天")
                .appFont(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCard()
    }

    private func energyCard(_ report: WalkEnergyWeeklyReport) -> some View {
        let columns = [
            GridItem(.flexible(), alignment: .leading),
            GridItem(.flexible(), alignment: .leading),
            GridItem(.flexible(), alignment: .leading),
        ]
        return VStack(alignment: .leading, spacing: 12) {
            Text("摄入与消耗")
                .appFont(.subheadline.weight(.bold))
            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                gridTile("累计摄入", report.totalIntakeKcal.map(Self.kcalText) ?? "—")
                gridTile("累计消耗", report.totalSpendKcal.map(Self.kcalText) ?? "—")
                gridTile(
                    "累计结余",
                    report.totalBalanceKcal.map(WalkEnergyWeeklyReport.signedKcal) ?? "—",
                    color: balanceColor(report.totalBalanceKcal)
                )
            }
            Divider()
            if let totalRER = report.totalRERKcal,
               let totalActivity = report.totalActivityKcal,
               let totalWalkDelta = report.totalWalkDeltaKcal {
                VStack(alignment: .leading, spacing: 6) {
                    Text("消耗拆解（合计）")
                        .appFont(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    weightRow("静息（RER）", value: Self.kcalText(totalRER))
                    weightRow("日常活动（含室内低活动与基线遛狗）", value: Self.kcalText(totalActivity))
                    weightRow("遛狗偏离基线", value: WalkEnergyWeeklyReport.signedKcal(totalWalkDelta))
                }
                Divider()
            }
            weightRow("折算体重变化", value: report.estimatedWeightChangeKg.map { "\(WeightFormat.signedKg($0)) kg" } ?? "—")
            HStack(spacing: 8) {
                weightRow("实际体重变化", value: report.actualWeightChangeKg.map { "\(WeightFormat.signedKg($0)) kg" } ?? "—")
                if let agree = report.directionsAgree {
                    AppBadge(text: agree ? "方向一致" : "方向不一致", color: agree ? Self.mintGreen : Self.amberOrange)
                }
            }
            if let maintenance = report.maintenanceIntakeKcal {
                if report.isCalibrated {
                    Text("维持摄入约 \(Int(maintenance.rounded())) kcal（\(String(format: "%.2f", report.maintenanceFactor))×RER，基准 \(String(format: "%.2f", report.baseMaintenanceFactor)) \(String(format: "%+.2f", report.calibrationK))，已校准）")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("维持摄入约 \(Int(maintenance.rounded())) kcal（\(String(format: "%.2f", report.maintenanceFactor))×RER，未校准，按档案/默认系数）")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text("结余 = 摄入 − 消耗；消耗 = 静息（RER）+ 日常活动（含室内低活动与基线遛狗）+ 遛狗偏离基线。")
                .appFont(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCard()
    }

    private func chartCard(_ report: WalkEnergyWeeklyReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("每日结余")
                .appFont(.subheadline.weight(.bold))
            if report.days.isEmpty {
                Text("还没有足够的数据。")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
            } else {
                Chart {
                    ForEach(report.days) { day in
                        if let balance = day.balanceKcal {
                            BarMark(
                                x: .value("日期", day.date, unit: .day),
                                y: .value("结余", balance)
                            )
                            .foregroundStyle(day.isValid
                                ? (balance >= 0 ? Self.mintGreen.opacity(0.75) : Self.amberOrange.opacity(0.75))
                                : AppTheme.innerFill)
                            .cornerRadius(3)
                        }
                    }
                    RuleMark(y: .value("零线", 0))
                        .foregroundStyle(Color.secondary.opacity(0.35))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 7)) {
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.month().day())
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading)
                }
                .frame(height: 150)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCard()
    }

    private func walkCard(_ report: WalkEnergyWeeklyReport) -> some View {
        let columns = [
            GridItem(.flexible(), alignment: .leading),
            GridItem(.flexible(), alignment: .leading),
            GridItem(.flexible(), alignment: .leading),
        ]
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("遛狗概览")
                    .appFont(.subheadline.weight(.bold))
                Spacer(minLength: 8)
                if let ratio = report.walkDistanceChangeRatio {
                    let percent = ratio * 100
                    let text = abs(percent) < 1 ? "距离与上周持平" : String(format: "距离比上周 %+.0f%%", percent)
                    Text(text)
                        .appFont(.caption.monospacedDigit())
                        .foregroundStyle(percent >= 0 ? Self.mintGreen : Self.amberOrange)
                }
            }
            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                gridTile("次数", "\(report.walkCount) 次")
                gridTile("总时长", WalkFormat.duration(report.walkDurationSeconds))
                gridTile("总距离", WalkActivityAnalyzer.distanceText(report.walkDistanceM))
            }
            if let low = report.walkKcalLow, let high = report.walkKcalHigh {
                Text("粗估消耗 ≈ \(Self.rangeKcalText(low: low, high: high))")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("上周 \(report.previousWalkCount) 次 · \(WalkActivityAnalyzer.distanceText(report.previousWalkDistanceM)) · \(WalkFormat.duration(report.previousWalkDurationSeconds))")
                .appFont(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCard()
    }

    private func dailyCard(_ report: WalkEnergyWeeklyReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("每日明细")
                .appFont(.subheadline.weight(.bold))
            ForEach(report.days) { day in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Self.dayFormatter.string(from: day.date))
                        .appFont(.caption.weight(.semibold))
                        .frame(width: 52, alignment: .leading)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("摄入 \(day.intakeKcal.map(Self.kcalText) ?? "—") · 消耗 \(Self.kcalText(day.spendKcal))")
                            .appFont(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        if let km = day.walkDistanceKm {
                            Text("遛狗 \(String(format: "%.2f", km)) km")
                                .appFont(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Spacer(minLength: 6)
                    Text(day.balanceKcal.map(WalkEnergyWeeklyReport.signedKcal) ?? "—")
                        .appFont(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(balanceColor(day.balanceKcal))
                }
                if day.id != report.days.last?.id {
                    Divider()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCard()
    }

    private func gridTile(_ title: String, _ value: String, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .appFont(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .appFont(.body.weight(.semibold).monospacedDigit())
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }

    private func weightRow(_ title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .appFont(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .appFont(.subheadline.weight(.semibold).monospacedDigit())
        }
    }

    private func balanceColor(_ value: Double?) -> Color {
        guard let value else { return .secondary }
        if value > 20 { return Self.mintGreen }
        if value < -20 { return Self.amberOrange }
        return .primary
    }

    private func rangeText(_ report: WalkEnergyWeeklyReport) -> String {
        let start = Self.dayFormatter.string(from: report.periodStart)
        let end = Self.dayFormatter.string(from: report.periodEnd)
        return "\(start) – \(end)（不含今天）"
    }

    private static func kcalText(_ value: Double) -> String {
        "\(Int(value.rounded())) kcal"
    }

    private static func rangeKcalText(low: Double, high: Double) -> String {
        let lowInt = Int(low.rounded())
        let highInt = Int(high.rounded())
        return lowInt == highInt ? "\(lowInt) kcal" : "\(lowInt)–\(highInt) kcal"
    }

    // MARK: 导出

    private func exportPDF(for pet: PetProfile) {
        let report = makeReport(for: pet)
        let data = WalkEnergyWeeklyPDFExporter.generate(report: report)
        if let url = WalkEnergyWeeklyPDFExporter.makeTemporaryURL(report: report, data: data) {
            shareItem = ShareItem(url: url)
        } else {
            exportError = "生成 PDF 文件失败，请稍后重试。"
        }
    }

    private func shareSheet(_ item: ShareItem) -> some View {
        NavigationStack {
            VStack(spacing: 16) {
                Image(systemName: "doc.richtext")
                    .appFont(.largeTitle)
                    .foregroundStyle(Self.cobaltBlue)
                Text("能量结余周报 PDF 已生成")
                    .appFont(.headline)
                Text("单页 A4，可发送给家人或保存到「文件」App。")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                ShareLink(item: item.url) {
                    Label("分享 / 存储 PDF", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(AppPrimaryPillButtonStyle())
                Button("完成") {
                    shareItem = nil
                }
                .buttonStyle(AppGhostPillButtonStyle())
            }
            .padding(20)
            .navigationTitle("导出周报")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.height(300)])
    }
}
