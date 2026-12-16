import SwiftUI
import Charts

/// 一条遛狗记录的详情（方案 §11.2）
struct WalkSessionDetailView: View {
    @ObservedObject var store: PetFeedingStore
    let sessionID: UUID
    /// 粗估消耗用的体重和遛狗系数
    var weightKg: Double
    var walkCoefficient: Double

    @Environment(\.dismiss) private var dismiss
    @State private var showEdit = false
    @State private var confirmDelete = false
    @State private var groupDeletePrompt = false

    private static let amberOrange = AppTheme.warning
    private static let coralRed = AppTheme.danger

    private var session: WalkSession? {
        store.walkSession(id: sessionID)
    }

    private var route: WalkRoute? {
        store.route(for: sessionID)
    }

    var body: some View {
        Group {
            if let session {
                content(session)
            } else {
                Text("这条记录已经删除")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("遛狗记录")
        .navigationBarTitleDisplayMode(.inline)
        // 编辑/删除放到右上角工具胶囊里，和其他页签的工具栏一致
        .toolbar {
            if let session {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showEdit = true
                    } label: {
                        Label("编辑", systemImage: "pencil")
                    }

                    Button(role: .destructive) {
                        if session.groupID != nil && store.walkSessions.contains(where: { $0.groupID == session.groupID && $0.id != session.id }) {
                            groupDeletePrompt = true
                        } else {
                            confirmDelete = true
                        }
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                    .tint(Self.coralRed)
                    // 确认框挂在删除按钮上：iOS 26 把它画成带箭头的气泡，挂在整个页面上会锚到页面顶部而偏移
                    .confirmationDialog("删除这条记录？", isPresented: $confirmDelete, titleVisibility: .visible) {
                        Button("删除", role: .destructive) { delete(applyToGroup: false) }
                        Button("取消", role: .cancel) {}
                    }
                    .confirmationDialog("删除同一次遛狗的全部记录？", isPresented: $groupDeletePrompt, titleVisibility: .visible) {
                        Button("全部删除", role: .destructive) { delete(applyToGroup: true) }
                        Button("只删这一条", role: .destructive) { delete(applyToGroup: false) }
                        Button("取消", role: .cancel) {}
                    }
                }
            }
        }
    }

    private func content(_ session: WalkSession) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                headerCard(session)
                if session.hasSpeedData {
                    if let route, let projection = WalkRouteProjection(route: route) {
                        routeCard(session, route: route, projection: projection)
                    }
                    numbersCard(session)
                    zonesCard(session)
                    speedCurveCard(session)
                } else {
                    manualCard(session)
                }
                flagsCard(session)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, appTabBarBottomClearance)
        }
        .background(AppTheme.pageBackground)
        .sheet(isPresented: $showEdit) {
            WalkEntrySheet(store: store, mode: .edit(session))
        }
    }

    // MARK: 卡片

    private func headerCard(_ session: WalkSession) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(WeightFormat.dateTime(session.startedAt))
                    .font(.title3.weight(.semibold))
                Spacer()
                Text(session.source.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.deviceBadge)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(AppTheme.soft(AppTheme.deviceBadge), in: Capsule())
            }
            HStack(spacing: 12) {
                Label(WalkFormat.duration(session.durationSeconds()), systemImage: "clock")
                Label(WalkActivityAnalyzer.distanceText(session.effectiveDistanceM), systemImage: "figure.walk")
                Text("≈ \(Int((session.effectiveDistanceM / 1000 * walkCoefficient * weightKg).rounded())) kcal · 粗估")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if !session.note.isEmpty {
                Text(session.note)
                    .font(.subheadline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private func routeCard(_ session: WalkSession, route: WalkRoute, projection: WalkRouteProjection) -> some View {
        // 全程没有确认到位移（或定位没更新）时路线缩成一个点，画不出线，直接说明原因
        let hasExtent = max(projection.bounds.width, projection.bounds.height) >= WalkTrackConstants.tailMinMeters
        return VStack(alignment: .leading, spacing: 10) {
            ZStack {
                if hasExtent {
                    WalkRouteSpeedCanvas(route: route, speedByMinute: session.speedByMinute)
                    WalkRouteEndpoints(projection: projection, inset: 6, diameter: 8)
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "location.slash")
                            .font(.title3)
                            .foregroundStyle(.tertiary)
                        Text("这次没有确认到位移，没有可画的路线")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(height: 240)
            Text(hasExtent
                ? "约 \(WalkActivityAnalyzer.distanceText(projection.bounds.width)) × \(WalkActivityAnalyzer.distanceText(projection.bounds.height))"
                : "路线范围 0 米")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 14) {
                legendDot(WalkSpeedZone.low.color, "低速")
                legendDot(WalkSpeedZone.moderate.color, "中速")
                legendDot(WalkSpeedZone.high.color, "高速")
                legendDot(AppTheme.success, "起点")
                legendDot(AppTheme.danger, "终点")
            }
            .font(.caption2)
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private func legendDot(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
        }
    }

    private func numbersCard(_ session: WalkSession) -> some View {
        card(title: "数据") {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 14) {
                numberTile("距离", WalkActivityAnalyzer.distanceText(session.effectiveDistanceM))
                numberTile("时长", WalkFormat.duration(session.durationSeconds()))
                numberTile("移动 / 停留", "\(WalkFormat.clock(session.movingSeconds)) / \(WalkFormat.clock(session.stopSeconds))")
                numberTile("停留次数", "\(session.stopCount) 次")
                numberTile("平均移动速度", session.movingSeconds > 0
                    ? String(format: "%.2f m/s", session.effectiveDistanceM / session.movingSeconds)
                    : "—")
                numberTile("峰值速度", String(format: "%.2f m/s", peakSpeedMps(session.speedHistogram)))
            }
        }
    }

    private func numberTile(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.body.weight(.semibold))
                .monospacedDigit()
        }
    }

    private func zonesCard(_ session: WalkSession) -> some View {
        let low = session.lowSpeedSeconds
        let moderatePlus = session.moderatePlusSeconds
        let moderate = session.speedHistogram.prefix(12).reduce(0) { $0 + Double($1) } - session.speedHistogram.prefix(6).reduce(0) { $0 + Double($1) }
        let high = moderatePlus - moderate
        let stationary = session.durationSeconds() - session.movingSeconds
        return card(title: "速度分区") {
            WalkZoneBar(
                stationarySeconds: stationary,
                lowSeconds: low,
                moderateSeconds: moderate,
                highSeconds: high
            )
            VStack(alignment: .leading, spacing: 6) {
                zoneRow(.stationary, stationary, total: session.durationSeconds())
                zoneRow(.low, low, total: session.durationSeconds())
                zoneRow(.moderate, moderate, total: session.durationSeconds())
                zoneRow(.high, high, total: session.durationSeconds())
            }
            Text("中高强度 = 中速 + 高速")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func zoneRow(_ zone: WalkSpeedZone, _ seconds: Double, total: Double) -> some View {
        HStack {
            Circle().fill(zone.color).frame(width: 7, height: 7)
            Text(zone.label)
                .font(.caption)
            Spacer()
            Text(WalkFormat.clock(seconds))
                .font(.caption.monospacedDigit())
            Text(total > 0 ? WalkActivityAnalyzer.percentText(seconds / total * 100) : "—")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .trailing)
        }
    }

    private func speedCurveCard(_ session: WalkSession) -> some View {
        card(title: "逐分钟速度") {
            Chart {
                RuleMark(y: .value("阈值", 1.5))
                    .foregroundStyle(WalkSpeedZone.moderate.color.opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                RuleMark(y: .value("阈值", 3.0))
                    .foregroundStyle(WalkSpeedZone.high.color.opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                ForEach(Array(session.speedByMinute.enumerated()), id: \.offset) { minute, speed in
                    LineMark(
                        x: .value("分钟", minute),
                        y: .value("速度", speed)
                    )
                    .foregroundStyle(AppTheme.brand)
                    .lineStyle(StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.linear)
                }
            }
            .chartXAxisLabel("分钟")
            .chartYAxisLabel("m/s")
            .frame(height: 160)
            .padding(.vertical, 4)
            Text("停留和乘车路段的分钟贴着底；两条虚线是 1.5 和 3.0 m/s。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    /// 补录和「无路线」的手表导入没有速度分区和路线
    private func manualCard(_ session: WalkSession) -> some View {
        card(title: "数据") {
            Text(Self.noSpeedZonesText(session))
                .font(.caption)
                .foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 14) {
                numberTile("距离", WalkActivityAnalyzer.distanceText(session.effectiveDistanceM))
                numberTile("时长", WalkFormat.duration(session.durationSeconds()))
            }
        }
    }

    /// 没有速度分区的记录，卡片里那句说明按来源给
    private static func noSpeedZonesText(_ session: WalkSession) -> String {
        switch session.source {
        case .manual: return "手动记录没有速度分区和路线。"
        case .appleWatch: return "这条手表训练没同步到路线（多半没定位上），距离用手表记的值。"
        case .tracked: return "这条记录没有速度分区和路线。"
        }
    }

    private func flagsCard(_ session: WalkSession) -> some View {
        card(title: "数据标记") {
            if slowedLater(speedByMinute: session.speedByMinute, vehicleMinutes: session.vehicleMinutes) {
                flagBadge("后半程变慢", Self.amberOrange)
            }
            ForEach(session.flags, id: \.self) { flag in
                flagBadge(flag.label, Color.primary.opacity(0.6))
            }
            if session.flags.isEmpty && session.source == .manual {
                Text("没有标记")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let mergedSource = session.mergedSource, let mergedDistance = session.mergedDistanceM {
                Text("已合并同时段的\(mergedSource.label)记录 · \(WalkActivityAnalyzer.distanceText(mergedDistance))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if session.manualDistanceM != nil {
                Text("距离已手动修改，原始距离 \(WalkActivityAnalyzer.distanceText(session.distanceM))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("来源：\(session.source.label)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func flagBadge(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }

    private func card<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.subheadline.weight(.bold))
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private func delete(applyToGroup: Bool) {
        let targets: [WalkSession] = (applyToGroup && session?.groupID != nil)
            ? store.walkSessions.filter { $0.groupID == session?.groupID }
            : [session].compactMap { $0 }
        for target in targets {
            store.deleteWalkSession(id: target.id)
        }
        dismiss()
    }
}

/// 遛狗页签里共用的格式化
enum WalkFormat {
    /// 47 分钟、1 小时 12 分钟；不足 1 分钟按分钟算
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((max(0, seconds) / 60).rounded())
        if minutes >= 60 {
            let hours = minutes / 60
            let rest = minutes % 60
            return rest == 0 ? "\(hours) 小时" : "\(hours) 小时 \(rest) 分钟"
        }
        return "\(minutes) 分钟"
    }

    /// 分:秒，给移动和停留的明细用
    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds).rounded())
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        formatter.locale = Locale(identifier: "zh_CN")
        return formatter
    }()

    static func time(_ date: Date) -> String {
        timeFormatter.string(from: date)
    }
}
