import SwiftUI
import WidgetKit

struct WalkWidgetView: View {
    let entry: WalkWidgetEntry
    @Environment(\.widgetFamily) private var family

    private var accent: Color { AppTheme.walkTeal }

    private var isTransparent: Bool {
        entry.style == .transparent
    }

    private var trackColor: Color {
        WidgetTheme.track(isTransparent: isTransparent)
    }

    private var innerFill: Color {
        WidgetTheme.innerFill(isTransparent: isTransparent)
    }

    private var deepLinkURL: URL? {
        let scheme = TransparentBackgroundStore.urlScheme
        if let pet = entry.pet {
            return URL(string: "\(scheme)://walk?pet=\(pet.id.uuidString)") ?? URL(string: "\(scheme)://walk")
        }
        return URL(string: "\(scheme)://walk")
    }

    var body: some View {
        widgetContent
            .containerBackground(for: .widget) {
                if family == .accessoryRectangular || family == .accessoryCircular || family == .accessoryInline {
                    Color.clear
                } else if entry.style == .transparent {
                    Color.clear
                        .overlay {
                            if let slice = entry.transparentSlice {
                                Image(uiImage: slice)
                                    .resizable()
                                    .scaledToFill()
                            }
                        }
                        .overlay {
                            WidgetTheme.containerFill(isTransparent: true)
                        }
                        .clipped()
                } else {
                    AppTheme.cardBackground
                }
            }
            .widgetURL(deepLinkURL)
    }

    // MARK: - Root router

    @ViewBuilder
    private var widgetContent: some View {
        switch family {
        case .accessoryInline:
            inlineView
        case .accessoryCircular:
            circularView
        case .accessoryRectangular:
            rectangularView
                .padding(.horizontal, 2)
                .padding(.vertical, 1)
        case .systemMedium:
            if let pet = entry.pet, let snapshot = entry.snapshot {
                mediumView(pet: pet, snapshot: snapshot)
                    .padding(12)
            } else {
                emptyStateView
                    .padding(12)
            }
        default:
            if let pet = entry.pet, let snapshot = entry.snapshot {
                smallView(pet: pet, snapshot: snapshot)
                    .padding(12)
            } else {
                emptyStateView
                    .padding(12)
            }
        }
    }

    // MARK: - Small

    private func smallView(pet: PetProfile, snapshot: WalkWidgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            headerRow(pet: pet, snapshot: snapshot)
            Spacer(minLength: 0)
            Text(primaryValue(snapshot))
                .font(.system(size: 26, weight: .bold, design: .serif).monospacedDigit())
                .foregroundStyle(primaryColor(snapshot))
                .lineLimit(1)
                .minimumScaleFactor(0.55)
            Text(secondaryLine(snapshot))
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            progressBar(snapshot)
        }
    }

    // MARK: - Medium

    private func mediumView(pet: PetProfile, snapshot: WalkWidgetSnapshot) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                headerRow(pet: pet, snapshot: snapshot)
                Spacer(minLength: 0)
                Text(primaryValue(snapshot))
                    .font(.system(size: 26, weight: .bold, design: .serif).monospacedDigit())
                    .foregroundStyle(primaryColor(snapshot))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(secondaryLine(snapshot))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                progressBar(snapshot)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 7) {
                statRow(title: "近 7 天日均", value: snapshot.weekAverageDistanceM > 1 ? WalkWidgetSnapshot.distanceText(snapshot.weekAverageDistanceM) : "—")
                statRow(title: "今日中高强度", value: "\(Int((snapshot.todayModeratePlusS / 60).rounded())) 分钟")
                statRow(title: "今日记录", value: "\(snapshot.todaySessionCount) 条")
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(innerFill, in: RoundedRectangle(cornerRadius: WidgetTheme.smallInnerRadius, style: .continuous))
        }
    }

    // MARK: - Shared pieces

    private func headerRow(pet: PetProfile, snapshot: WalkWidgetSnapshot) -> some View {
        HStack(spacing: 4) {
            Text("\(pet.species.emoji) \(pet.name)")
                .font(.system(size: 12, weight: .bold))
                .lineLimit(1)
            Spacer(minLength: 2)
            Text(statusShortLabel(snapshot.status))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(statusColor(snapshot.status))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(statusColor(snapshot.status).opacity(0.14), in: Capsule())
                .lineLimit(1)
        }
    }

    private func statRow(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 13, weight: .bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    private func progressBar(_ snapshot: WalkWidgetSnapshot) -> some View {
        let progress = snapshot.progressAgainstWeekAverage
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(trackColor)
                if progress > 0 {
                    Capsule()
                        .fill(accent)
                        .frame(width: max(4, geo.size.width * progress))
                }
            }
        }
        .frame(height: 4)
    }

    private func primaryValue(_ snapshot: WalkWidgetSnapshot) -> String {
        switch snapshot.status {
        case .tracking, .done:
            return WalkWidgetSnapshot.distanceText(snapshot.todayDistanceM)
        case .rest:
            return "今天休息"
        case .notWalked:
            return "还没遛"
        }
    }

    private func primaryColor(_ snapshot: WalkWidgetSnapshot) -> Color {
        switch snapshot.status {
        case .tracking, .done: return .primary
        case .rest, .notWalked: return .secondary
        }
    }

    private func secondaryLine(_ snapshot: WalkWidgetSnapshot) -> String {
        switch snapshot.status {
        case .tracking, .done:
            let moderateMinutes = Int((snapshot.todayModeratePlusS / 60).rounded())
            let prefix = snapshot.status == .tracking ? "记录中 · " : ""
            return "\(prefix)\(WalkWidgetSnapshot.durationText(snapshot.todayDurationS)) · 中高 \(moderateMinutes) 分钟"
        case .rest, .notWalked:
            if snapshot.weekAverageDistanceM > 1 {
                return "近 7 天日均 \(WalkWidgetSnapshot.distanceText(snapshot.weekAverageDistanceM))"
            }
            return snapshot.status == .rest ? "今天标记为没遛" : "点开开始记录遛狗"
        }
    }

    private func statusShortLabel(_ status: WalkWidgetStatus) -> String {
        switch status {
        case .done: return "已遛"
        case .tracking: return "记录中"
        case .rest: return "休息"
        case .notWalked: return "未遛"
        }
    }

    private func statusColor(_ status: WalkWidgetStatus) -> Color {
        switch status {
        case .done, .tracking: return accent
        case .rest, .notWalked: return WidgetTheme.neutral
        }
    }

    private func statusSymbol(_ status: WalkWidgetStatus) -> String {
        switch status {
        case .done: return "checkmark.circle.fill"
        case .tracking: return "figure.walk"
        case .rest: return "bed.double.fill"
        case .notWalked: return "figure.walk"
        }
    }

    private var emptyStateView: some View {
        let icon: String
        let title: String
        let subtitle: String
        switch entry.unavailableReason {
        case .needsRemindersPermission:
            icon = "checklist"
            title = "需要提醒事项权限"
            subtitle = "无 App Group 时借提醒事项同步，点此打开 App 授权"
        case .awaitingInitialSync:
            icon = "arrow.triangle.2.circlepath"
            title = "等待首次同步"
            subtitle = "打开一次随手备忘即可同步遛狗数据"
        case .none:
            icon = "figure.walk"
            title = "还没有宠物档案"
            subtitle = "打开随手备忘 → 遛狗"
        }
        return VStack(alignment: .leading, spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(accent)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    // MARK: - Lock screen accessory

    private var inlineView: some View {
        Label(inlineText, systemImage: "figure.walk")
    }

    private var inlineText: String {
        guard let pet = entry.pet, let snapshot = entry.snapshot else { return "遛狗" }
        switch snapshot.status {
        case .done:
            return "\(pet.name) 已遛 \(WalkWidgetSnapshot.distanceText(snapshot.todayDistanceM))"
        case .tracking:
            return "\(pet.name) 正在遛狗"
        case .rest:
            return "\(pet.name) 今天休息"
        case .notWalked:
            return "\(pet.name) 今天还没遛"
        }
    }

    private var circularView: some View {
        let snapshot = entry.snapshot
        let progress = snapshot?.progressAgainstWeekAverage ?? 0
        let status = snapshot?.status ?? .notWalked
        return ZStack {
            Circle()
                .stroke(trackColor, lineWidth: 5)
            Circle()
                .trim(from: 0, to: max(0.001, min(1, progress)))
                .stroke(accent, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 1) {
                Image(systemName: statusSymbol(status))
                    .font(.system(size: 12, weight: .semibold))
                Text(circularText(snapshot))
                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .padding(.horizontal, 6)
        }
        .padding(2)
    }

    private func circularText(_ snapshot: WalkWidgetSnapshot?) -> String {
        guard let snapshot else { return "—" }
        switch snapshot.status {
        case .notWalked: return "未遛"
        case .rest: return "休"
        case .done, .tracking:
            let meters = snapshot.todayDistanceM
            if meters >= 1000 {
                return String(format: "%.1fkm", meters / 1000)
            }
            return "\(Int(meters.rounded()))m"
        }
    }

    @ViewBuilder
    private var rectangularView: some View {
        if let pet = entry.pet, let snapshot = entry.snapshot {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: statusSymbol(snapshot.status))
                        .font(.system(size: 11, weight: .semibold))
                    Text("\(pet.species.emoji) \(pet.name) · \(snapshot.headlineText(petName: pet.name))")
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                }
                if snapshot.status == .done || snapshot.status == .tracking {
                    Text("\(WalkWidgetSnapshot.distanceText(snapshot.todayDistanceM)) · \(WalkWidgetSnapshot.durationText(snapshot.todayDurationS))")
                        .font(.system(size: 13, weight: .bold).monospacedDigit())
                        .lineLimit(1)
                    Text(secondaryLine(snapshot))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text(secondaryLine(snapshot))
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
            Label("遛狗 · 还没有宠物档案", systemImage: "figure.walk")
                .font(.system(size: 12, weight: .semibold))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}
