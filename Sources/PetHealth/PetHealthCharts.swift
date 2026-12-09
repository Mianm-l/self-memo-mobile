import SwiftUI
import Charts

/// 24 小时行为时间轴：单条 Gantt。
/// 分段之间插 1pt 分隔线、叠 3 小时网格和「现在」游标，解决整条色带糊成一片、
/// 看不出切分点与当前时刻的问题
struct BehaviorTimelineChart: View {

    var segments: [BehaviorSegment]
    var day: Date

    private var dayStart: Date { Calendar.current.startOfDay(for: day) }
    private var dayEnd: Date { dayStart.addingTimeInterval(24 * 3600) }
    private var now: Date { Date() }
    private var showsNowMarker: Bool { now >= dayStart && now <= dayEnd }

    var body: some View {
        Group {
            if segments.isEmpty {
                placeholder("暂无行为数据")
            } else {
                Chart {
                    RectangleMark(
                        xStart: .value("开始", dayStart),
                        xEnd: .value("结束", dayEnd),
                        yStart: .value("底部", 0.0),
                        yEnd: .value("顶部", 0.8)
                    )
                    .foregroundStyle(Color(uiColor: .tertiarySystemFill).opacity(0.4))

                    ForEach(segments) { segment in
                        RectangleMark(
                            xStart: .value("开始", segment.start),
                            xEnd: .value("结束", segment.end),
                            yStart: .value("底部", 0.0),
                            yEnd: .value("顶部", 0.8)
                        )
                        .foregroundStyle(Color(hex: segment.kind.colorHex))
                        .cornerRadius(2)
                    }

                    ForEach(segments.dropFirst()) { segment in
                        RuleMark(x: .value("分界", segment.start))
                            .foregroundStyle(Color(uiColor: .secondarySystemGroupedBackground))
                            .lineStyle(StrokeStyle(lineWidth: 1))
                    }

                    if showsNowMarker {
                        RuleMark(
                            x: .value("现在", now),
                            yStart: .value("底部", 0.0),
                            yEnd: .value("顶部", 0.8)
                        )
                        .foregroundStyle(Color.primary.opacity(0.55))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 2]))
                        .annotation(position: .top, alignment: .center, spacing: 1) {
                            Text("现在")
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .chartXScale(domain: dayStart...dayEnd)
                .chartYScale(domain: 0.0...1.0)
                .chartYAxis(.hidden)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .hour, count: 3)) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                    }
                    AxisMarks(values: .stride(by: .hour, count: 6)) { _ in
                        AxisValueLabel(format: .dateTime.hour())
                    }
                }
                .frame(height: 78)
            }
        }
    }

    private func placeholder(_ text: String) -> some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color(uiColor: .tertiarySystemFill))
            .frame(height: 78)
            .overlay(
                Text(text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            )
    }
}

/// 行为类型图例
struct BehaviorLegend: View {
    var body: some View {
        HStack(spacing: 12) {
            ForEach(BehaviorKind.allCases) { kind in
                HStack(spacing: 4) {
                    Circle()
                        .fill(Color(hex: kind.colorHex))
                        .frame(width: 7, height: 7)
                    Text(kind.label)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// 14 天抓挠趋势 + 稳健基线上限
struct ScratchBaselineChart: View {
    var daily: [DailyBehaviorPoint]
    var baseline: HealthBaseline?

    private static let cobaltBlue = Color(hex: "#2563EB")
    private static let alertRed = Color(hex: "#EF4444")

    private var upperBound: Double {
        baseline?.scratchUpperBound ?? 0
    }

    private var yMax: Double {
        let dataMax = daily.map { Double($0.scratchSeconds) }.max() ?? 0
        return max(60, max(dataMax, upperBound) * 1.18)
    }

    var body: some View {
        Group {
            if daily.isEmpty {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(uiColor: .tertiarySystemFill))
                    .frame(height: 140)
                    .overlay(
                        Text("暂无 14 天数据")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    )
            } else {
                Chart {
                    ForEach(daily) { point in
                        LineMark(
                            x: .value("日期", point.day),
                            y: .value("抓挠秒数", point.scratchSeconds)
                        )
                        .foregroundStyle(Self.cobaltBlue)
                        .interpolationMethod(.catmullRom)
                        .lineStyle(StrokeStyle(lineWidth: 2))

                        PointMark(
                            x: .value("日期", point.day),
                            y: .value("抓挠秒数", point.scratchSeconds)
                        )
                        .foregroundStyle(
                            Double(point.scratchSeconds) > upperBound && upperBound > 0
                                ? Self.alertRed
                                : Self.cobaltBlue
                        )
                        .symbolSize(28)
                    }

                    if let baseline = baseline {
                        RuleMark(y: .value("基线上限", baseline.scratchUpperBound))
                            .foregroundStyle(Self.alertRed.opacity(0.75))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .annotation(position: .top, alignment: .trailing) {
                                Text("μ+2.5σ")
                                    .font(.system(size: 9))
                                    .foregroundStyle(Self.alertRed)
                            }

                        RuleMark(y: .value("基线中位数", baseline.scratchMedian))
                            .foregroundStyle(Color(uiColor: .secondaryLabel).opacity(0.5))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    }
                }
                .chartYScale(domain: 0...yMax)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: 3)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.month(.defaultDigits).day())
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { _ in
                        AxisGridLine()
                        AxisValueLabel()
                    }
                }
                .frame(height: 150)
            }
        }
    }
}

/// 今日行为构成占比条：深睡 / 静息 / 活动 / 抓挠
struct BehaviorCompositionBar: View {

    var totals: BehaviorTotals

    private struct Part: Identifiable {
        let kind: BehaviorKind
        let minutes: Double
        var id: String { kind.rawValue }
    }

    private var parts: [Part] {
        [
            Part(kind: .deepSleep, minutes: totals.deepSleepMinutes),
            Part(kind: .rest, minutes: totals.restMinutes),
            Part(kind: .active, minutes: totals.activeMinutes),
            Part(kind: .scratch, minutes: totals.scratchMinutes)
        ]
    }

    var body: some View {
        GeometryReader { geometry in
            let total = max(1, totals.totalMinutes)
            let available = max(0, geometry.size.width - 3)
            HStack(spacing: 1) {
                ForEach(parts) { part in
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color(hex: part.kind.colorHex))
                        .frame(width: available * CGFloat(part.minutes / total))
                }
            }
        }
        .frame(height: 10)
        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        .clipShape(Capsule())
    }
}

/// 14 天睡眠与活动时长对比：睡眠只算深睡，日间小睡已包含在内
struct SleepActivityTrendChart: View {

    var daily: [DailyBehaviorPoint]

    private static let sleepColor = Color(hex: BehaviorKind.deepSleep.colorHex)
    private static let activeColor = Color(hex: BehaviorKind.active.colorHex)

    var body: some View {
        Group {
            if daily.isEmpty {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(uiColor: .tertiarySystemFill))
                    .frame(height: 150)
                    .overlay(
                        Text("暂无 14 天数据")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    )
            } else {
                Chart {
                    ForEach(daily) { point in
                        BarMark(
                            x: .value("日期", point.day, unit: .day),
                            y: .value("小时", Double(point.sleepMinutes) / 60)
                        )
                        .foregroundStyle(Self.sleepColor)
                        .position(by: .value("类型", "睡眠"))
                        .cornerRadius(2)

                        BarMark(
                            x: .value("日期", point.day, unit: .day),
                            y: .value("小时", Double(point.activityMinutes) / 60)
                        )
                        .foregroundStyle(Self.activeColor)
                        .position(by: .value("类型", "活动"))
                        .cornerRadius(2)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let hours = value.as(Double.self) {
                                Text("\(Int(hours))h")
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: 3)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.month(.defaultDigits).day())
                    }
                }
                .frame(height: 150)
            }
        }
    }
}
