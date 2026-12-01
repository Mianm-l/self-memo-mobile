import Charts
import SwiftUI

/// 单条检验指标的历史时间点
struct LabTrendPoint: Identifiable, Hashable {
    let id: UUID
    let reportID: UUID
    let reportTitle: String
    let hospitalName: String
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

/// 按规范化指标代号聚合后的历史趋势序列
struct LabTrendSeries: Identifiable {
    let id: String // canonicalKey
    let canonicalCode: String
    let displayName: String
    let unit: String
    let points: [LabTrendPoint] // 按时间升序排列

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
    case multiPoint
    case abnormal
    case all

    var id: String { rawValue }

    var label: String {
        switch self {
        case .multiPoint: return "多次可对比"
        case .abnormal: return "异常关注"
        case .all: return "全部指标"
        }
    }
}

extension PetMedicalStore {
    /// 聚合指定宠物所有报告中带数值的检验指标，按规范化代号分组并按时间升序排列
    func labTrendSeries(for petID: UUID) -> [LabTrendSeries] {
        let petReports = reports(for: petID).sorted { $0.reportDate < $1.reportDate }
        var buckets: [String: (name: String, code: String, unit: String, points: [LabTrendPoint])] = [:]

        for report in petReports {
            for item in report.labItems {
                guard let numeric = item.numericValue else { continue }
                let key = item.canonicalCode.isEmpty ? item.name : item.canonicalCode
                guard !key.isEmpty else { continue }

                let point = LabTrendPoint(
                    id: item.id,
                    reportID: report.id,
                    reportTitle: report.title,
                    hospitalName: report.hospitalName,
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

                if var existing = buckets[key] {
                    existing.points.append(point)
                    if existing.name.isEmpty && !item.name.isEmpty {
                        existing.name = item.name
                    }
                    if existing.unit.isEmpty && !item.unit.isEmpty {
                        existing.unit = item.unit
                    }
                    buckets[key] = existing
                } else {
                    buckets[key] = (
                        name: item.name.isEmpty ? key : item.name,
                        code: key,
                        unit: item.unit,
                        points: [point]
                    )
                }
            }
        }

        return buckets.map { key, value in
            let sortedPoints = value.points.sorted { $0.date < $1.date }
            let displayName = LabIndicatorCatalog.sanitizedDisplayTitle(
                name: value.name,
                code: value.code,
                canonicalCode: key,
                valueText: sortedPoints.last?.valueText ?? ""
            )
            return LabTrendSeries(
                id: key,
                canonicalCode: value.code,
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
            return lhs.displayName < rhs.displayName
        }
    }

    func labTrendSeries(for petID: UUID, canonicalKey: String) -> LabTrendSeries? {
        labTrendSeries(for: petID).first {
            $0.id.caseInsensitiveCompare(canonicalKey) == .orderedSame
                || $0.canonicalCode.caseInsensitiveCompare(canonicalKey) == .orderedSame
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
    @State private var searchText: String = ""
    @State private var selectedSeriesID: String? = nil

    private var pet: PetProfile? {
        feedingStore.pets.first(where: { $0.id == petID })
    }

    private var allSeries: [LabTrendSeries] {
        medicalStore.labTrendSeries(for: petID)
    }

    private var filteredSeries: [LabTrendSeries] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allSeries.filter { series in
            let passFilter: Bool
            switch filter {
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
                    .background(Color(uiColor: .systemGroupedBackground))
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            filterAndSearchHeader

                            if filteredSeries.isEmpty {
                                ContentUnavailableView(
                                    "当前筛选条件下暂无指标",
                                    systemImage: "line.3.horizontal.decrease.circle",
                                    description: Text("切换上方「全部指标」或清空搜索词查看")
                                )
                                .padding(.top, 24)
                            } else {
                                ForEach(filteredSeries) { series in
                                    NavigationLink {
                                        LabTrendSeriesDetailView(
                                            feedingStore: feedingStore,
                                            medicalStore: medicalStore,
                                            series: series
                                        )
                                    } label: {
                                        trendOverviewCard(series)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 10)
                    }
                    .background(Color(uiColor: .systemGroupedBackground))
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
                } else if allSeries.contains(where: \.hasMultiplePoints) {
                    filter = .multiPoint
                } else if allSeries.contains(where: \.hasAbnormalLatest) {
                    filter = .abnormal
                } else {
                    filter = .all
                }
            }
            .navigationDestination(item: $selectedSeriesID) { seriesID in
                if let matched = allSeries.first(where: { $0.id == seriesID }) {
                    LabTrendSeriesDetailView(
                        feedingStore: feedingStore,
                        medicalStore: medicalStore,
                        series: matched
                    )
                } else {
                    ContentUnavailableView("未找到该指标数据", systemImage: "chart.xyaxis.line")
                }
            }
        }
    }

    private var filterAndSearchHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("搜索指标名称或缩写，如 cCRP / WBC…", text: $searchText)
                    .font(.subheadline)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))

            Picker("指标筛选", selection: $filter) {
                ForEach(LabTrendFilter.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    private func trendOverviewCard(_ series: LabTrendSeries) -> some View {
        let latest = series.latestPoint

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(series.displayName)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                    HStack(spacing: 6) {
                        Text("共 \(series.points.count) 次记录")
                        if let latest {
                            Text("· 最近 \(PetMedicalStore.formatShortDate(latest.date))")
                        }
                        if let delta = series.deltaText {
                            Text("· \(delta)")
                                .foregroundStyle(Color(hex: "#2563EB"))
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }

                Spacer()

                if let latest {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(latest.unit.isEmpty ? latest.valueText : "\(latest.valueText) \(latest.unit)")
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(latest.flag.isAbnormal ? latest.flag.color : .primary)
                        Text(latest.flag.shortBadge)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(latest.flag.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(latest.flag.color.opacity(0.14), in: Capsule())
                    }
                }
            }

            LabTrendChartView(series: series, compact: true)
                .frame(height: 120)
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}

/// 单个指标的详细趋势页（完整 Swift Charts 折线 + 参考绿带 + 历次原始记录列表）
struct LabTrendSeriesDetailView: View {
    @ObservedObject var feedingStore: PetFeedingStore
    @ObservedObject var medicalStore: PetMedicalStore
    let series: LabTrendSeries

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(series.displayName)
                                .font(.headline)
                            if let latest = series.latestPoint, !latest.referenceText.isEmpty {
                                Text("参考范围：\(latest.referenceText) \(series.unit)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if let latest = series.latestPoint {
                            Text(latest.unit.isEmpty ? latest.valueText : "\(latest.valueText) \(latest.unit)")
                                .font(.title3.weight(.bold).monospacedDigit())
                                .foregroundStyle(latest.flag.isAbnormal ? latest.flag.color : Color(hex: "#2563EB"))
                        }
                    }

                    LabTrendChartView(series: series, compact: false)
                        .frame(height: 220)

                    if series.points.count == 1 {
                        Text("当前仅有 1 次检测记录，后续复查录入同一指标后将自动连成趋势折线。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))

                VStack(alignment: .leading, spacing: 10) {
                    Text("历次检测明细（\(series.points.count) 次）")
                        .font(.headline)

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
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(.primary)
                                    Text([point.hospitalName, point.reportTitle].filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    if !point.conclusion.isEmpty {
                                        Text(point.conclusion)
                                            .font(.caption2)
                                            .foregroundStyle(point.flag.color)
                                    }
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(point.unit.isEmpty ? point.valueText : "\(point.valueText) \(point.unit)")
                                        .font(.subheadline.weight(.bold).monospacedDigit())
                                        .foregroundStyle(point.flag.isAbnormal ? point.flag.color : .primary)
                                    Text(point.flag.shortBadge)
                                        .font(.caption2.weight(.semibold))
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
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(series.canonicalCode)
        .navigationBarTitleDisplayMode(.inline)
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
                .foregroundStyle(Color(hex: "#10B981").opacity(0.11))
            }

            if let low = bounds.low {
                RuleMark(y: .value("下限", low))
                    .foregroundStyle(Color(hex: "#10B981").opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            if let high = bounds.high {
                RuleMark(y: .value("上限", high))
                    .foregroundStyle(Color(hex: "#10B981").opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }

            if series.points.count >= 2 {
                ForEach(series.points) { point in
                    LineMark(
                        x: .value("日期", point.date),
                        y: .value("数值", point.value)
                    )
                    .foregroundStyle(Color(hex: "#2563EB"))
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
                            .font(.caption2.weight(.semibold).monospacedDigit())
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
