import Charts
import SwiftUI

/// 单条检验指标的历史时间点
struct LabTrendPoint: Identifiable, Hashable {
    let id: UUID
    let reportID: UUID
    let reportTitle: String
    let hospitalName: String
    let sampleType: String
    let specimenLabel: String
    let date: Date
    let value: Double
    let valueText: String
    let unit: String
    let referenceText: String
    let refMin: Double?
    let refMax: Double?
    let flag: IndicatorFlag
    let conclusion: String
}

/// 按「规范化指标代号 × 采样标本」聚合后的历史趋势序列（不同标本不混合展示）
struct LabTrendSeries: Identifiable {
    let id: String // canonicalKey::specimenKey
    let canonicalCode: String
    let specimenKey: String
    let specimenLabel: String
    let displayName: String
    let unit: String
    let points: [LabTrendPoint] // 按时间升序排列

    var formattedDisplayNameWithSpecimen: String {
        specimenLabel.isEmpty ? displayName : "\(displayName)（\(specimenLabel)）"
    }

    var latestPoint: LabTrendPoint? { points.last }
    var previousPoint: LabTrendPoint? {
        points.count >= 2 ? points[points.count - 2] : nil
    }

    var hasAbnormalLatest: Bool {
        latestPoint?.flag.isAbnormal ?? false
    }

    var hasMultiplePoints: Bool {
        points.count >= 2
    }

    var deltaText: String? {
        guard let prev = previousPoint, let curr = latestPoint else { return nil }
        let diff = curr.value - prev.value
        if abs(diff) < 1e-6 {
            return "与上次持平"
        }
        let sign = diff > 0 ? "+" : ""
        let formattedDiff = abs(diff) >= 10
            ? String(format: "%.1f", diff)
            : String(format: "%.2f", diff)
        if abs(prev.value) > 1e-6 {
            let pct = (diff / prev.value) * 100.0
            let pctStr = String(format: "%.0f", abs(pct))
            return "\(sign)\(formattedDiff) (\(diff > 0 ? "↑" : "↓")\(pctStr)%)"
        }
        return "\(sign)\(formattedDiff)"
    }
}

enum LabTrendFilter: String, CaseIterable, Identifiable {
    case tracked
    case multiPoint
    case abnormal
    case all

    var id: String { rawValue }

    var label: String {
        switch self {
        case .tracked: return "已关注"
        case .multiPoint: return "多次对比"
        case .abnormal: return "异常项"
        case .all: return "全部"
        }
    }
}

extension PetMedicalStore {
    /// 聚合指定宠物所有报告中带数值的检验指标，按「规范化代号 × 采样标本」独立分组，避免全血/血清/尿液/粪便等不同标本混在一起
    func labTrendSeries(for petID: UUID) -> [LabTrendSeries] {
        if let cached = labTrendSeriesCache[petID] {
            return cached
        }

        let petReports = reports(for: petID).sorted { $0.reportDate < $1.reportDate }
        var buckets: [String: (name: String, code: String, specimen: SpecimenDescriptor, unit: String, points: [LabTrendPoint])] = [:]

        for report in petReports {
            let specimen = Self.normalizedSpecimen(for: report)
            for item in report.labItems {
                guard let numeric = item.numericValue else { continue }
                let key = Self.resolvedIndicatorCanonicalKey(for: item)
                guard !key.isEmpty else { continue }

                let bucketKey = "\(key.lowercased())::\(specimen.key)"
                let point = LabTrendPoint(
                    id: item.id,
                    reportID: report.id,
                    reportTitle: report.title,
                    hospitalName: report.hospitalName,
                    sampleType: report.sampleType,
                    specimenLabel: specimen.label,
                    date: report.reportDate,
                    value: numeric,
                    valueText: item.valueText,
                    unit: item.unit,
                    referenceText: item.referenceText,
                    refMin: item.refMin,
                    refMax: item.refMax,
                    flag: item.flag,
                    conclusion: item.conclusion
                )

                if var existing = buckets[bucketKey] {
                    existing.points.append(point)
                    if existing.name.isEmpty && !item.name.isEmpty {
                        existing.name = item.name
                    }
                    if existing.unit.isEmpty && !item.unit.isEmpty {
                        existing.unit = item.unit
                    }
                    buckets[bucketKey] = existing
                } else {
                    buckets[bucketKey] = (
                        name: item.name.isEmpty ? key : item.name,
                        code: key,
                        specimen: specimen,
                        unit: item.unit,
                        points: [point]
                    )
                }
            }
        }

        let series = buckets.map { bucketKey, value in
            let sortedPoints = value.points.sorted { $0.date < $1.date }
            let displayName = LabIndicatorCatalog.sanitizedDisplayTitle(
                name: value.name,
                code: value.code,
                canonicalCode: value.code,
                valueText: sortedPoints.last?.valueText ?? ""
            )
            return LabTrendSeries(
                id: bucketKey,
                canonicalCode: value.code,
                specimenKey: value.specimen.key,
                specimenLabel: value.specimen.label,
                displayName: displayName,
                unit: sortedPoints.last?.unit ?? value.unit,
                points: sortedPoints
            )
        }.sorted { lhs, rhs in
            if lhs.hasMultiplePoints != rhs.hasMultiplePoints {
                return lhs.hasMultiplePoints && !rhs.hasMultiplePoints
            }
            if lhs.hasAbnormalLatest != rhs.hasAbnormalLatest {
                return lhs.hasAbnormalLatest && !rhs.hasAbnormalLatest
            }
            if lhs.points.count != rhs.points.count {
                return lhs.points.count > rhs.points.count
            }
            if lhs.displayName != rhs.displayName {
                return lhs.displayName < rhs.displayName
            }
            return lhs.specimenLabel < rhs.specimenLabel
        }
        labTrendSeriesCache[petID] = series
        return series
    }

    func labTrendSeries(for petID: UUID, canonicalKey: String, specimenKey: String? = nil) -> LabTrendSeries? {
        let normalizedKey = PetFeedingStore.normalizedTrackedIndicatorKey(canonicalKey)
        let candidates = labTrendSeries(for: petID)
        if let specimenKey {
            if let exact = candidates.first(where: { series in
                series.specimenKey == specimenKey && (
                    series.id.caseInsensitiveCompare(canonicalKey) == .orderedSame
                        || series.canonicalCode.caseInsensitiveCompare(canonicalKey) == .orderedSame
                        || (!normalizedKey.isEmpty && series.canonicalCode.caseInsensitiveCompare(normalizedKey) == .orderedSame)
                )
            }) {
                return exact
            }
            return nil
        }
        return candidates.first {
            $0.id.caseInsensitiveCompare(canonicalKey) == .orderedSame
                || $0.canonicalCode.caseInsensitiveCompare(canonicalKey) == .orderedSame
                || (!normalizedKey.isEmpty && (
                    $0.id.caseInsensitiveCompare(normalizedKey) == .orderedSame
                        || $0.canonicalCode.caseInsensitiveCompare(normalizedKey) == .orderedSame
                ))
        }
    }
}

/// 跨时间检验指标变化趋势面板（Swift Charts）
struct LabTrendDashboardView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var feedingStore: PetFeedingStore
    @ObservedObject var medicalStore: PetMedicalStore
    let petID: UUID
    var initialSeriesID: String? = nil

    @State private var filter: LabTrendFilter = .all
    @State private var selectedSpecimenKey: String? = nil
    @State private var searchText: String = ""
    @State private var selectedSeriesID: String? = nil

    private var pet: PetProfile? {
        feedingStore.pets.first(where: { $0.id == petID })
    }

    private var allSeries: [LabTrendSeries] {
        medicalStore.labTrendSeries(for: petID)
    }

    private var availableSpecimens: [(key: String, label: String, count: Int)] {
        var counts: [String: (label: String, count: Int)] = [:]
        var order: [String] = []
        for s in allSeries {
            if counts[s.specimenKey] == nil {
                order.append(s.specimenKey)
                counts[s.specimenKey] = (label: s.specimenLabel, count: 1)
            } else {
                counts[s.specimenKey]?.count += 1
            }
        }
        return order.compactMap { key in
            guard let info = counts[key] else { return nil }
            return (key: key, label: info.label, count: info.count)
        }
    }

    private var filteredSeries: [LabTrendSeries] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allSeries.filter { series in
            if let selectedSpecimenKey, series.specimenKey != selectedSpecimenKey {
                return false
            }
            let passFilter: Bool
            switch filter {
            case .tracked:
                passFilter = feedingStore.isTrackingIndicator(
                    series.canonicalCode,
                    specimenLabel: series.specimenLabel,
                    for: petID
                )
            case .multiPoint:
                passFilter = series.hasMultiplePoints
            case .abnormal:
                passFilter = series.hasAbnormalLatest || series.points.contains(where: { $0.flag.isAbnormal })
            case .all:
                passFilter = true
            }
            guard passFilter else { return false }
            guard !query.isEmpty else { return true }
            return series.displayName.lowercased().contains(query)
                || series.canonicalCode.lowercased().contains(query)
                || series.specimenLabel.lowercased().contains(query)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if allSeries.isEmpty {
                    ContentUnavailableView {
                        Label("暂无可绘制的数值指标", systemImage: "chart.line.uptrend.xyaxis")
                    } description: {
                        Text("扫描或录入带有数值的化验报告（如 cCRP、血常规、生化）后，同一指标跨时间的变化趋势将自动汇总到这里。")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.pageBackground)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: AppTheme.sectionSpacing) {
                            filterAndSearchHeader

                            if filteredSeries.isEmpty {
                                ContentUnavailableView(
                                    filter == .tracked ? "暂无已关注的数值指标" : "当前筛选条件下暂无指标",
                                    systemImage: filter == .tracked ? "star" : "line.3.horizontal.decrease.circle",
                                    description: Text(filter == .tracked ? "点指标卡片右上角 ☆ 或在病史首页「管理关注指标」添加" : "切换上方「全部」或清空搜索词查看")
                                )
                                .padding(.top, 24)
                            } else {
                                ForEach(filteredSeries) { series in
                                    trendOverviewCard(series)
                                }
                            }
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 10)
                    }
                    .background(AppTheme.pageBackground)
                }
            }
            .navigationTitle("\(pet?.name ?? "宠物") · 指标趋势")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                if let initialSeriesID {
                    selectedSeriesID = initialSeriesID
                    filter = .all
                } else if allSeries.contains(where: {
                    feedingStore.isTrackingIndicator($0.canonicalCode, specimenLabel: $0.specimenLabel, for: petID)
                }) && !allSeries.contains(where: \.hasMultiplePoints) {
                    filter = .tracked
                } else if allSeries.contains(where: \.hasMultiplePoints) {
                    filter = .multiPoint
                } else if allSeries.contains(where: \.hasAbnormalLatest) {
                    filter = .abnormal
                } else {
                    filter = .all
                }
            }
            .navigationDestination(item: $selectedSeriesID) { seriesID in
                if let matched = allSeries.first(where: {
                    $0.id.caseInsensitiveCompare(seriesID) == .orderedSame
                        || $0.canonicalCode.caseInsensitiveCompare(seriesID) == .orderedSame
                }) {
                    LabTrendSeriesDetailView(
                        feedingStore: feedingStore,
                        medicalStore: medicalStore,
                        petID: petID,
                        series: matched
                    )
                } else {
                    ContentUnavailableView("未找到该指标数据", systemImage: "chart.xyaxis.line")
                }
            }
        }
    }

    private var filterAndSearchHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .appFont(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("搜索指标名称或缩写，如 cCRP / WBC…", text: $searchText)
                    .appFont(.subheadline)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .appFont(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(AppTheme.cardBackground, in: Capsule())
            .overlay(
                Capsule().strokeBorder(Color(uiColor: .separator).opacity(0.25), lineWidth: 1)
            )

            Picker("指标筛选", selection: $filter) {
                ForEach(LabTrendFilter.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
            .pickerStyle(.segmented)

            if availableSpecimens.count >= 2 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        specimenFilterCapsule(title: "全部标本 (\(allSeries.count))", specimenKey: nil)
                        ForEach(availableSpecimens, id: \.key) { spec in
                            specimenFilterCapsule(title: "\(spec.label) (\(spec.count))", specimenKey: spec.key)
                        }
                    }
                    .padding(.vertical, 1)
                }
            }
        }
    }

    private func specimenFilterCapsule(title: String, specimenKey: String?) -> some View {
        let isSelected = selectedSpecimenKey == specimenKey
        return Button {
            selectedSpecimenKey = specimenKey
        } label: {
            Text(title)
                .appFont(.caption.weight(.semibold))
                .foregroundStyle(isSelected ? AppTheme.brand : .primary)
                .padding(.horizontal, 13)
                .frame(height: 32)
                .background(
                    isSelected ? AppTheme.soft(AppTheme.brand, opacity: 0.16) : AppTheme.cardBackground,
                    in: Capsule()
                )
                .overlay(
                    Capsule().strokeBorder(
                        isSelected ? AppTheme.brand : Color(uiColor: .separator).opacity(0.28),
                        lineWidth: isSelected ? 1.2 : 1
                    )
                )
        }
        .buttonStyle(.plain)
    }

    /// 趋势概览卡：突出「最新值 + 变化量 + 迷你折线」，点卡片进单指标详情看完整图表与参考区间
    private func trendOverviewCard(_ series: LabTrendSeries) -> some View {
        let latest = series.latestPoint
        let isTracked = feedingStore.isTrackingIndicator(
            series.canonicalCode,
            specimenLabel: series.specimenLabel,
            for: petID
        )
        let isAbnormal = latest?.flag.isAbnormal ?? false

        return NavigationLink {
            LabTrendSeriesDetailView(
                feedingStore: feedingStore,
                medicalStore: medicalStore,
                petID: petID,
                series: series
            )
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text(series.displayName)
                        .appFont(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !series.specimenLabel.isEmpty {
                        Text(series.specimenLabel)
                            .appFont(.caption2.weight(.semibold))
                            .foregroundStyle(AppTheme.walkTeal)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(AppTheme.soft(AppTheme.walkTeal, opacity: 0.12), in: Capsule())
                    }
                    Spacer(minLength: 36)
                }

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(latest?.valueText ?? "—")
                                .appFont(.title2.weight(.bold).design(.serif).monospacedDigit())
                                .foregroundStyle(isAbnormal ? (latest?.flag.color ?? .primary) : .primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            if let latest, !latest.unit.isEmpty {
                                Text(latest.unit)
                                    .appFont(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            if let latest {
                                AppBadge(text: latest.flag.shortBadge, color: latest.flag.color)
                            }
                        }

                        if let delta = series.deltaText {
                            Text(delta)
                                .appFont(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(AppTheme.brand)
                                .lineLimit(1)
                        }

                        Text("共 \(series.points.count) 次记录" + (latest.map { " · 最近 \(PetMedicalStore.formatShortDate($0.date))" } ?? ""))
                            .appFont(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)

                    LabMiniSparkline(series: series)
                        .frame(width: 92, height: 44)
                }
            }
            .appCard()
            .contentShape(RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            Button {
                feedingStore.toggleTrackedIndicator(
                    series.canonicalCode,
                    specimenLabel: series.specimenLabel,
                    for: petID
                )
            } label: {
                Image(systemName: isTracked ? "star.fill" : "star")
                    .appFont(.subheadline)
                    .foregroundStyle(isTracked ? AppTheme.warning : Color.secondary.opacity(0.55))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 6)
            .padding(.trailing, 6)
            .accessibilityLabel(isTracked ? "取消关注该指标" : "关注该指标")
        }
    }
}

/// 趋势概览卡里的迷你折线：折线 + 淡色面积 + 末点圆点（最新值异常时跟随状态色）
private struct LabMiniSparkline: View {
    let series: LabTrendSeries
    private let inset: CGFloat = 5

    private var lineColor: Color {
        if series.hasAbnormalLatest, let flag = series.latestPoint?.flag {
            return flag.color
        }
        return AppTheme.brand
    }

    private var dotColor: Color {
        series.latestPoint?.flag.color ?? AppTheme.brand
    }

    var body: some View {
        GeometryReader { geo in
            let pts = points(in: geo.size)
            ZStack {
                if pts.count >= 2 {
                    Path { path in
                        path.move(to: CGPoint(x: pts[0].x, y: geo.size.height - 2))
                        for p in pts {
                            path.addLine(to: p)
                        }
                        path.addLine(to: CGPoint(x: pts[pts.count - 1].x, y: geo.size.height - 2))
                        path.closeSubpath()
                    }
                    .fill(
                        LinearGradient(
                            colors: [lineColor.opacity(0.20), lineColor.opacity(0.0)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    Path { path in
                        path.move(to: pts[0])
                        for p in pts.dropFirst() {
                            path.addLine(to: p)
                        }
                    }
                    .stroke(lineColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
                if let last = pts.last {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6, height: 6)
                        .position(last)
                }
            }
        }
    }

    private func points(in size: CGSize) -> [CGPoint] {
        let values = series.points.map(\.value)
        guard !values.isEmpty else { return [] }
        if values.count == 1 {
            return [CGPoint(x: size.width / 2, y: size.height / 2)]
        }
        guard let minV = values.min(), let maxV = values.max() else { return [] }
        let span = max(maxV - minV, 1e-6)
        let w = max(size.width - inset * 2, 1)
        let h = max(size.height - inset * 2, 1)
        return values.enumerated().map { idx, value in
            let x = inset + w * CGFloat(idx) / CGFloat(values.count - 1)
            let y = inset + h * CGFloat(1 - (value - minV) / span)
            return CGPoint(x: x, y: y)
        }
    }
}

/// 单个指标的详细趋势页（完整 Swift Charts 折线 + 参考绿带 + 历次原始记录列表）
struct LabTrendSeriesDetailView: View {
    @ObservedObject var feedingStore: PetFeedingStore
    @ObservedObject var medicalStore: PetMedicalStore
    let petID: UUID
    let series: LabTrendSeries

    private var isTracked: Bool {
        feedingStore.isTrackingIndicator(
            series.canonicalCode,
            specimenLabel: series.specimenLabel,
            for: petID
        )
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: AppTheme.sectionSpacing) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 6) {
                        Text(series.displayName)
                            .appFont(.headline)
                        if !series.specimenLabel.isEmpty {
                            Text(series.specimenLabel)
                                .appFont(.caption2.weight(.semibold))
                                .foregroundStyle(AppTheme.walkTeal)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(AppTheme.soft(AppTheme.walkTeal, opacity: 0.12), in: Capsule())
                        }
                        Spacer()
                        if let latest = series.latestPoint {
                            AppBadge(text: latest.flag.shortBadge, color: latest.flag.color)
                        }
                    }

                    // 最新值 + 变化量：本页第一视觉层
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let latest = series.latestPoint {
                            Text(latest.valueText)
                                .appFont(.system(size: 34, weight: .bold).design(.serif).monospacedDigit())
                                .foregroundStyle(latest.flag.isAbnormal ? latest.flag.color : .primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                            if !latest.unit.isEmpty {
                                Text(latest.unit)
                                    .appFont(.subheadline.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 8)
                        if let delta = series.deltaText {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("较上次")
                                    .appFont(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(delta)
                                    .appFont(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(AppTheme.brand)
                                    .lineLimit(1)
                            }
                        }
                    }

                    if let latest = series.latestPoint, !latest.referenceText.isEmpty {
                        Text("参考范围：\(latest.referenceText) \(series.unit)")
                            .appFont(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    LabTrendChartView(series: series, compact: false)
                        .frame(height: 220)

                    if series.points.count == 1 {
                        Text("当前仅有 1 次检测记录，后续复查录入同一指标后将自动连成趋势折线。")
                            .appFont(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .appCard()

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Text("历次检测明细")
                            .appFont(.headline)
                        AppBadge(text: "\(series.points.count) 次", color: AppTheme.deviceBadge)
                    }

                    ForEach(Array(series.points.reversed().enumerated()), id: \.element.id) { idx, point in
                        if idx > 0 { Divider() }
                        NavigationLink {
                            MedicalReportDetailView(
                                feedingStore: feedingStore,
                                medicalStore: medicalStore,
                                reportID: point.reportID
                            )
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(PetMedicalStore.formatDateTime(point.date))
                                        .appFont(.caption.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(.primary)
                                    Text([point.hospitalName, point.reportTitle, point.specimenLabel].filter { !$0.isEmpty }.joined(separator: " · "))
                                        .appFont(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    if !point.conclusion.isEmpty {
                                        Text(point.conclusion)
                                            .appFont(.caption2)
                                            .foregroundStyle(point.flag.color)
                                    }
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(point.unit.isEmpty ? point.valueText : "\(point.valueText) \(point.unit)")
                                        .appFont(.subheadline.weight(.bold).monospacedDigit())
                                        .foregroundStyle(point.flag.isAbnormal ? point.flag.color : .primary)
                                    Text(point.flag.shortBadge)
                                        .appFont(.caption2.weight(.semibold))
                                        .foregroundStyle(point.flag.color)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(point.flag.color.opacity(0.14), in: Capsule())
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .appCard()
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            .appTabBarBottomInset()
        }
        .background(AppTheme.pageBackground)
        .navigationTitle(series.specimenLabel.isEmpty ? series.canonicalCode : "\(series.canonicalCode) · \(series.specimenLabel)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    feedingStore.toggleTrackedIndicator(
                        series.canonicalCode,
                        specimenLabel: series.specimenLabel,
                        for: petID
                    )
                } label: {
                    Label(
                        isTracked ? "已关注" : "关注",
                        systemImage: isTracked ? "star.fill" : "star"
                    )
                    .foregroundStyle(isTracked ? AppTheme.warning : AppTheme.brand)
                }
            }
        }
    }
}

/// 基于 Swift Charts 的带参考区间背景带趋势图
struct LabTrendChartView: View {
    let series: LabTrendSeries
    let compact: Bool

    private var referenceBounds: (low: Double?, high: Double?) {
        let refPoints = series.points.reversed()
        for pt in refPoints where pt.refMin != nil || pt.refMax != nil {
            return (pt.refMin, pt.refMax)
        }
        return (nil, nil)
    }

    private var yDomain: ClosedRange<Double> {
        var candidates = series.points.map(\.value)
        if let low = referenceBounds.low { candidates.append(low) }
        if let high = referenceBounds.high { candidates.append(high) }
        let rawMin = candidates.min() ?? 0
        let rawMax = candidates.max() ?? 10
        let span = Swift.max(0.5, rawMax - rawMin)
        let pad = span * 0.18
        let lower = rawMin >= 0 ? Swift.max(0, rawMin - pad) : (rawMin - pad)
        let upper = rawMax + pad
        return lower < upper ? (lower...upper) : (0...(upper + 1))
    }

    var body: some View {
        let bounds = referenceBounds
        let bandLow = bounds.low ?? (bounds.high != nil ? yDomain.lowerBound : nil)
        let bandHigh = bounds.high ?? (bounds.low != nil ? yDomain.upperBound : nil)

        Chart {
            if let low = bandLow, let high = bandHigh, high > low {
                RectangleMark(
                    yStart: .value("正常下限", low),
                    yEnd: .value("正常上限", high)
                )
                .foregroundStyle(AppTheme.success.opacity(0.11))
            }

            if let low = bounds.low {
                RuleMark(y: .value("下限", low))
                    .foregroundStyle(AppTheme.success.opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            if let high = bounds.high {
                RuleMark(y: .value("上限", high))
                    .foregroundStyle(AppTheme.success.opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }

            if series.points.count >= 2 {
                ForEach(series.points) { point in
                    LineMark(
                        x: .value("日期", point.date),
                        y: .value("数值", point.value)
                    )
                    .foregroundStyle(AppTheme.brand)
                    .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.catmullRom)
                }
            }

            ForEach(series.points) { point in
                PointMark(
                    x: .value("日期", point.date),
                    y: .value("数值", point.value)
                )
                .symbolSize(compact ? 45 : 70)
                .foregroundStyle(point.flag.color)
                .annotation(position: .top, spacing: 4) {
                    if !compact || series.points.count <= 5 {
                        Text(point.valueText)
                            .appFont(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(point.flag.isAbnormal ? point.flag.color : .secondary)
                    }
                }
            }
        }
        .chartYScale(domain: yDomain)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: compact ? 3 : 5)) { value in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.month().day())
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading)
        }
    }
}
