import SwiftUI
import Charts

/// 24 小时行为时间轴：Gantt 式分段，比堆叠柱更贴近「什么时间在做什么」的阅读习惯
struct BehaviorTimelineChart: View {

    var segments: [BehaviorSegment]
    var day: Date

    private var dayStart: Date { Calendar.current.startOfDay(for: day) }
    private var dayEnd: Date { dayStart.addingTimeInterval(24 * 3600) }

    var body: some View {
        Group {
            if segments.isEmpty {
                placeholder("暂无行为数据")
            } else {
                Chart {
                    ForEach(segments) { segment in
                        RectangleMark(
                            xStart: .value("开始", segment.start),
                            xEnd: .value("结束", segment.end),
                            yStart: .value("底部", 0.0),
                            yEnd: .value("顶部", 1.0)
                        )
                        .foregroundStyle(Color(hex: segment.kind.colorHex))
                    }
                }
                .chartXScale(domain: dayStart...dayEnd)
                .chartYScale(domain: 0.0...1.0)
                .chartYAxis(.hidden)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .hour, count: 6)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.hour())
                    }
                }
                .frame(height: 54)
            }
        }
    }

    private func placeholder(_ text: String) -> some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color(uiColor: .tertiarySystemFill))
            .frame(height: 54)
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

    private static let sleepColor = Color(hex: "#4C1D95")
    private static let activeColor = Color(hex: "#10B981")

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
