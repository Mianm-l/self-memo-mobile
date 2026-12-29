import SwiftUI
import Foundation

private struct VoiceMemoTarget: Identifiable {
    let id: UUID
}

/// 全局搜索与统一时间线：搜索框为空时按天展示所有模块记录，有文字时跨模块搜索
struct GlobalSearchView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var router: AppRouter

    @ObservedObject var feedingStore: PetFeedingStore
    @ObservedObject var medicalStore: PetMedicalStore
    @ObservedObject var voiceMemoStore: VoiceMemoStore
    let reminders: [ReminderItem]

    @State private var query = ""
    @State private var selectedKind: GlobalTimelineKind? = nil
    @State private var petFilterOn = true
    @State private var visibleDays = 30
    @State private var allItems: [GlobalTimelineItem] = []
    @State private var results: [GlobalSearchHit] = []
    @State private var searchTask: Task<Void, Never>? = nil
    @State private var voiceTarget: VoiceMemoTarget? = nil

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_Hans_CN")
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_Hans_CN")
        f.dateFormat = "M/d"
        return f
    }()

    private static let dayTitleFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_Hans_CN")
        f.dateFormat = "M月d日 EEE"
        return f
    }()

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearching: Bool { !trimmedQuery.isEmpty }

    private var activePetID: UUID? {
        petFilterOn ? feedingStore.activePet?.id : nil
    }

    private var visibleResults: [GlobalSearchHit] {
        guard let petID = activePetID else { return results }
        return results.filter { $0.item.petID == nil || $0.item.petID == petID }
    }

    private var timelineSections: [GlobalTimelineSection] {
        var items = allItems
        if let kind = selectedKind {
            items = GlobalTimelineBuilder.filterByKinds(items, kinds: [kind])
        }
        if let petID = activePetID {
            items = GlobalTimelineBuilder.filterByPet(items, petID: petID)
        }
        let calendar = Calendar.current
        let end = Date()
        let start = calendar.date(byAdding: .day, value: -(visibleDays - 1), to: calendar.startOfDay(for: end)) ?? end
        return GlobalTimelineBuilder.sections(from: items, from: start, to: end)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    AppSearchBar(text: $query, placeholder: "搜索待办、进食、遛狗、病史、语音…")
                    filterBar
                }
                .padding(.horizontal)
                .padding(.top, 8)
                .padding(.bottom, 10)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if isSearching {
                            searchContent
                        } else {
                            timelineContent
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 24)
                }
                .scrollDismissesKeyboard(.immediately)
            }
            .background(AppTheme.pageBackground.ignoresSafeArea())
            .navigationTitle("搜索与时间线")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear { rebuildItems() }
            .onChange(of: query) { _, newValue in
                scheduleSearch(newValue)
            }
            .onChange(of: selectedKind) { _, _ in
                if isSearching { scheduleSearch(query) }
            }
            .onChange(of: reminders.count) { _, _ in
                rebuildItems()
                if isSearching { scheduleSearch(query) }
            }
            .onDisappear { searchTask?.cancel() }
            .sheet(item: $voiceTarget) { target in
                NavigationStack {
                    VoiceMemoDetailView(store: voiceMemoStore, memoID: target.id)
                }
            }
        }
    }

    // MARK: - Filters

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                filterChip(title: "全部", icon: nil, isOn: selectedKind == nil, tint: AppTheme.brand) {
                    selectedKind = nil
                }
                ForEach(GlobalTimelineKind.allCases) { kind in
                    filterChip(title: kind.title, icon: kind.systemImage, isOn: selectedKind == kind, tint: tint(for: kind)) {
                        selectedKind = (selectedKind == kind) ? nil : kind
                    }
                }
                if let pet = feedingStore.activePet, feedingStore.pets.count > 1 {
                    filterChip(
                        title: "只看 \(pet.name)",
                        icon: "pawprint.fill",
                        isOn: petFilterOn,
                        tint: AppTheme.brand
                    ) {
                        petFilterOn.toggle()
                    }
                }
            }
            .padding(.vertical, 1)
        }
    }

    private func filterChip(title: String, icon: String?, isOn: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon {
                    Image(systemName: icon)
                        .appFont(.caption2.weight(.semibold))
                }
                Text(title)
                    .appFont(.caption.weight(.semibold))
            }
            .foregroundStyle(isOn ? tint : Color.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(isOn ? AppTheme.soft(tint, opacity: 0.16) : AppTheme.cardBackground, in: Capsule())
            .overlay(
                Capsule().strokeBorder(isOn ? tint.opacity(0.55) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Search results

    @ViewBuilder
    private var searchContent: some View {
        let hits = visibleResults
        if hits.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .appFont(.title2)
                    .foregroundStyle(.secondary)
                Text("没有找到「\(trimmedQuery)」")
                    .appFont(.subheadline.weight(.semibold))
                Text("试试更短的关键词，或切换上方分类")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
        } else {
            Text("找到 \(hits.count) 条")
                .appFont(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            ForEach(hits) { hit in
                rowView(hit.item)
            }
        }
    }

    // MARK: - Timeline

    @ViewBuilder
    private var timelineContent: some View {
        let sections = timelineSections
        if sections.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .appFont(.title2)
                    .foregroundStyle(.secondary)
                Text("这段时间还没有记录")
                    .appFont(.subheadline.weight(.semibold))
                Text("进食、体重、遛狗、病史、语音和今日待办会按天汇总到这里")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
        } else {
            ForEach(sections) { section in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text(dayTitle(for: section))
                            .appFont(.subheadline.weight(.bold))
                        Text("\(section.items.count) 条")
                            .appFont(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.top, 4)

                    ForEach(section.items) { item in
                        rowView(item)
                    }
                }
            }

            if !sections.isEmpty {
                Button {
                    visibleDays += 30
                } label: {
                    Text("加载更早的 30 天")
                        .appFont(.footnote.weight(.semibold))
                        .foregroundStyle(AppTheme.brand)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func dayTitle(for section: GlobalTimelineSection) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(section.date) { return "今天" }
        if calendar.isDateInYesterday(section.date) { return "昨天" }
        return Self.dayTitleFormatter.string(from: section.date)
    }

    // MARK: - Row

    private func rowView(_ item: GlobalTimelineItem) -> some View {
        let color = tint(for: item.kind)
        return Button {
            handleTap(item)
        } label: {
            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    Circle()
                        .fill(AppTheme.soft(color, opacity: 0.16))
                        .frame(width: 34, height: 34)
                    Image(systemName: item.kind.systemImage)
                        .appFont(.system(size: 14, weight: .semibold))
                        .foregroundStyle(color)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(item.title)
                            .appFont(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if let badge = item.badge, !badge.isEmpty {
                            Text(badge)
                                .appFont(.caption2.weight(.semibold))
                                .foregroundStyle(color)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(AppTheme.soft(color, opacity: 0.12), in: Capsule())
                                .lineLimit(1)
                        }
                    }
                    Text(item.subtitle)
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                VStack(alignment: .trailing, spacing: 1) {
                    Text(Self.timeFormatter.string(from: item.date))
                        .appFont(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(Self.shortDateFormatter.string(from: item.date))
                        .appFont(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func tint(for kind: GlobalTimelineKind) -> Color {
        switch kind {
        case .reminder: return AppTheme.brand
        case .feeding: return AppTheme.warning
        case .weight: return AppTheme.success
        case .walk: return AppTheme.walkTeal
        case .medical: return AppTheme.medical
        case .voice: return Color(hex: "#DB2777")
        }
    }

    // MARK: - Data & actions

    private func rebuildItems() {
        let input = GlobalTimelineInput(
            feedingLogs: feedingStore.logs,
            weightLogs: feedingStore.weightLogs,
            walkSessions: feedingStore.walkSessions,
            visits: medicalStore.visits,
            reports: medicalStore.reports,
            voiceMemos: voiceMemoStore.memos,
            reminders: reminders,
            pets: feedingStore.pets,
            petFilter: nil
        )
        allItems = GlobalTimelineBuilder.allItems(input: input)
    }

    private func scheduleSearch(_ text: String) {
        searchTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            results = []
            return
        }
        let kinds: Set<GlobalTimelineKind> = selectedKind.map { [$0] } ?? []
        let items = allItems
        searchTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let hits = GlobalTimelineBuilder.search(trimmed, in: items, kinds: kinds)
            guard !Task.isCancelled else { return }
            results = hits
        }
    }

    private func handleTap(_ item: GlobalTimelineItem) {
        switch item.kind {
        case .voice:
            if let id = item.referenceID {
                voiceTarget = VoiceMemoTarget(id: id)
            }
        case .reminder:
            dismiss()
        case .feeding, .weight, .walk, .medical:
            if let petID = item.petID, feedingStore.pets.contains(where: { $0.id == petID }) {
                feedingStore.selectPet(id: petID)
            }
            feedingStore.selectedDate = Calendar.current.startOfDay(for: item.date)
            let targetTab: AppTab
            switch item.kind {
            case .walk: targetTab = .walk
            case .medical: targetTab = .medical
            default: targetTab = .feeding
            }
            let router = self.router
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                router.selectedTab = targetTab
            }
        }
    }
}
