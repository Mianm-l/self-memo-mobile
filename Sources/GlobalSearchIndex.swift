import Foundation

/// 统一时间线的条目类型
enum GlobalTimelineKind: String, CaseIterable, Identifiable, Hashable {
    case reminder
    case feeding
    case weight
    case walk
    case medical
    case voice

    var id: String { rawValue }

    var title: String {
        switch self {
        case .reminder: return "待办"
        case .feeding: return "进食"
        case .weight: return "体重"
        case .walk: return "遛狗"
        case .medical: return "病史"
        case .voice: return "语音"
        }
    }

    var systemImage: String {
        switch self {
        case .reminder: return "checklist"
        case .feeding: return "pawprint.fill"
        case .weight: return "scalemass.fill"
        case .walk: return "figure.walk"
        case .medical: return "cross.case.fill"
        case .voice: return "mic.fill"
        }
    }
}

/// 时间线 / 搜索结果里的一条记录
struct GlobalTimelineItem: Identifiable, Equatable {
    let id: String
    let kind: GlobalTimelineKind
    let date: Date
    let dayKey: String
    let title: String
    let subtitle: String
    let petID: UUID?
    let badge: String?
    /// 归一化后的小写检索文本
    let searchText: String
    /// 对应业务实体的 id（语音备忘 id / 就诊 id / 遛狗 id 等）
    let referenceID: UUID?
}

struct GlobalTimelineSection: Identifiable, Equatable {
    let dayKey: String
    let date: Date
    let items: [GlobalTimelineItem]

    var id: String { dayKey }
}

struct GlobalSearchHit: Identifiable, Equatable {
    let item: GlobalTimelineItem
    let score: Int

    var id: String { item.id }
}

/// 构建统一时间线与跨模块搜索的输入
struct GlobalTimelineInput {
    var feedingLogs: [FeedingLogEntry] = []
    var weightLogs: [PetWeightEntry] = []
    var walkSessions: [WalkSession] = []
    var visits: [MedicalVisit] = []
    var reports: [MedicalReport] = []
    var voiceMemos: [VoiceMemoRecord] = []
    var reminders: [ReminderItem] = []
    var pets: [PetProfile] = []
    /// 非空时只保留该宠物（以及不带宠物归属的待办 / 语音）
    var petFilter: UUID? = nil
}

/// 纯逻辑：不依赖 UI 与存储，便于单测
enum GlobalTimelineBuilder {

    // MARK: - Text normalization

    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Items

    static func allItems(input: GlobalTimelineInput) -> [GlobalTimelineItem] {
        let petNames = Dictionary(uniqueKeysWithValues: input.pets.map { ($0.id, $0.name) })
        var items: [GlobalTimelineItem] = []

        // 进食
        for log in input.feedingLogs {
            let gramsText = String(format: "%.0f g", log.grams)
            let kcalText = "\(Int(log.kcal.rounded())) kcal"
            let title = "\(log.foodName) \(gramsText)"
            let subtitle = "\(log.mealSlot.label) · \(kcalText)"
            let searchBlob = [log.foodName, log.note, log.mealSlot.label, gramsText, kcalText].joined(separator: " ")
            items.append(GlobalTimelineItem(
                id: "feeding-\(log.id.uuidString)",
                kind: .feeding,
                date: log.createdAt,
                dayKey: log.dayKey,
                title: title,
                subtitle: subtitle,
                petID: log.petID,
                badge: petNames[log.petID],
                searchText: normalize(searchBlob),
                referenceID: log.id
            ))
        }

        // 体重
        for weight in input.weightLogs {
            let valueText = String(format: "%.2f kg", weight.weightKg)
            let title = "体重 \(valueText)"
            let subtitle = weight.note.isEmpty ? (petNames[weight.petID] ?? "") : weight.note
            let searchBlob = [title, weight.note, petNames[weight.petID] ?? ""].joined(separator: " ")
            items.append(GlobalTimelineItem(
                id: "weight-\(weight.id.uuidString)",
                kind: .weight,
                date: weight.measuredAt,
                dayKey: PetFeedingStore.dayKey(for: weight.measuredAt),
                title: title,
                subtitle: subtitle,
                petID: weight.petID,
                badge: petNames[weight.petID],
                searchText: normalize(searchBlob),
                referenceID: weight.id
            ))
        }

        // 遛狗（只收已结束的记录）
        for session in input.walkSessions where session.endedAt != nil {
            let distance = WalkWidgetSnapshot.distanceText(session.effectiveDistanceM)
            let duration = WalkWidgetSnapshot.durationText(session.durationSeconds())
            let title = "遛狗 \(distance) · \(duration)"
            var parts: [String] = []
            let pee = session.events.filter { $0.kind == .pee }.count
            let poop = session.events.filter { $0.kind == .poop }.count
            if pee > 0 { parts.append("尿 \(pee) 次") }
            if poop > 0 { parts.append("便 \(poop) 次") }
            if !session.photoIDs.isEmpty { parts.append("照片 \(session.photoIDs.count) 张") }
            if !session.note.isEmpty { parts.append(session.note) }
            let subtitle = parts.isEmpty ? "遛狗记录" : parts.joined(separator: " · ")
            let searchBlob = [title, session.note, parts.joined(separator: " "), petNames[session.petID] ?? ""].joined(separator: " ")
            items.append(GlobalTimelineItem(
                id: "walk-\(session.id.uuidString)",
                kind: .walk,
                date: session.endedAt ?? session.startedAt,
                dayKey: session.dayKey,
                title: title,
                subtitle: subtitle,
                petID: session.petID,
                badge: petNames[session.petID],
                searchText: normalize(searchBlob),
                referenceID: session.id
            ))
        }

        // 病史：就诊 / 用药 / 疫苗等
        for visit in input.visits {
            let title = visit.title.isEmpty ? visit.eventType.label : visit.title
            var subParts: [String] = [visit.eventType.label]
            if !visit.hospitalName.isEmpty { subParts.append(visit.hospitalName) }
            let medNames = visit.medications.map(\.name).filter { !$0.isEmpty }
            if !medNames.isEmpty { subParts.append(medNames.joined(separator: "、")) }
            let subtitle = subParts.joined(separator: " · ")
            var searchParts: [String] = [title, visit.eventType.label, visit.hospitalName, visit.doctorName, visit.symptoms, visit.diagnosis, visit.treatmentPlan, visit.note, petNames[visit.petID] ?? ""]
            searchParts.append(contentsOf: medNames)
            if let preventive = visit.preventive {
                searchParts.append(contentsOf: [preventive.brand, preventive.productName, preventive.category.label])
            }
            items.append(GlobalTimelineItem(
                id: "visit-\(visit.id.uuidString)",
                kind: .medical,
                date: visit.visitDate,
                dayKey: visit.dayKey,
                title: title,
                subtitle: subtitle,
                petID: visit.petID,
                badge: petNames[visit.petID],
                searchText: normalize(searchParts.joined(separator: " ")),
                referenceID: visit.id
            ))
        }

        // 病史：独立报告
        for report in input.reports where report.visitID == nil {
            let title = report.title.isEmpty ? report.category.label : report.title
            let subtitle = report.hospitalName.isEmpty ? "检查报告" : "检查报告 · \(report.hospitalName)"
            var searchParts: [String] = [title, report.hospitalName, report.doctorName, report.note, report.rawOCRText, petNames[report.petID] ?? ""]
            searchParts.append(contentsOf: report.impressions)
            searchParts.append(contentsOf: report.findings.map(\.content))
            searchParts.append(contentsOf: report.labItems.map(\.name))
            items.append(GlobalTimelineItem(
                id: "report-\(report.id.uuidString)",
                kind: .medical,
                date: report.reportDate,
                dayKey: PetFeedingStore.dayKey(for: report.reportDate),
                title: title,
                subtitle: subtitle,
                petID: report.petID,
                badge: petNames[report.petID],
                searchText: normalize(searchParts.joined(separator: " ")),
                referenceID: report.id
            ))
        }

        // 语音备忘
        for memo in input.voiceMemos {
            let title = memo.title.isEmpty ? "未命名语音" : memo.title
            let subtitle = "语音 \(memo.formattedDuration()) · 要点 \(memo.keyPoints.count) 条"
            var searchParts: [String] = [title, memo.resolvedFullTranscript, memo.keywords.joined(separator: " ")]
            searchParts.append(contentsOf: memo.keyPoints.map(\.text))
            searchParts.append(contentsOf: memo.actionItems.map(\.title))
            searchParts.append(contentsOf: memo.speakers.map(\.name))
            items.append(GlobalTimelineItem(
                id: "voice-\(memo.id.uuidString)",
                kind: .voice,
                date: memo.createdAt,
                dayKey: PetFeedingStore.dayKey(for: memo.createdAt),
                title: title,
                subtitle: subtitle,
                petID: nil,
                badge: nil,
                searchText: normalize(searchParts.joined(separator: " ")),
                referenceID: memo.id
            ))
        }

        // 今日待办（来自提醒事项）
        let todayKey = PetFeedingStore.dayKey(for: Date())
        for reminder in input.reminders {
            let date = reminder.dueDate ?? Date()
            let subtitle = reminder.listName.isEmpty ? "待办" : "待办 · \(reminder.listName)"
            let searchBlob = [reminder.title, reminder.notes ?? "", reminder.listName].joined(separator: " ")
            items.append(GlobalTimelineItem(
                id: "reminder-\(reminder.itemID)",
                kind: .reminder,
                date: date,
                dayKey: reminder.dueDate.map { PetFeedingStore.dayKey(for: $0) } ?? todayKey,
                title: reminder.title,
                subtitle: subtitle,
                petID: nil,
                badge: nil,
                searchText: normalize(searchBlob),
                referenceID: nil
            ))
        }

        return items.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            return lhs.id < rhs.id
        }
    }

    // MARK: - Filtering

    /// 宠物过滤：不带宠物归属的条目（待办 / 语音）始终保留
    static func filterByPet(_ items: [GlobalTimelineItem], petID: UUID?) -> [GlobalTimelineItem] {
        guard let petID else { return items }
        return items.filter { $0.petID == nil || $0.petID == petID }
    }

    static func filterByKinds(_ items: [GlobalTimelineItem], kinds: Set<GlobalTimelineKind>) -> [GlobalTimelineItem] {
        guard !kinds.isEmpty else { return items }
        return items.filter { kinds.contains($0.kind) }
    }

    // MARK: - Timeline sections

    /// 按天分组，天与天内条目都按时间倒序
    static func sections(from items: [GlobalTimelineItem], from start: Date, to end: Date) -> [GlobalTimelineSection] {
        let startKey = PetFeedingStore.dayKey(for: start)
        let endKey = PetFeedingStore.dayKey(for: end)
        var buckets: [String: [GlobalTimelineItem]] = [:]
        var dayDates: [String: Date] = [:]
        for item in items {
            guard item.dayKey >= startKey, item.dayKey <= endKey else { continue }
            buckets[item.dayKey, default: []].append(item)
            if dayDates[item.dayKey] == nil {
                dayDates[item.dayKey] = item.date
            }
        }
        return buckets.keys.sorted(by: >).compactMap { key in
            guard let dayItems = buckets[key] else { return nil }
            let sorted = dayItems.sorted { lhs, rhs in
                if lhs.date != rhs.date { return lhs.date > rhs.date }
                return lhs.id < rhs.id
            }
            return GlobalTimelineSection(dayKey: key, date: dayDates[key] ?? sorted.first?.date ?? Date(), items: sorted)
        }
    }

    // MARK: - Search

    /// 跨模块搜索：空白分词、多词 AND、标题命中权重更高；空查询返回空数组
    static func search(_ query: String, in items: [GlobalTimelineItem], kinds: Set<GlobalTimelineKind> = []) -> [GlobalSearchHit] {
        let normalized = normalize(query)
        guard !normalized.isEmpty else { return [] }
        let terms = normalized.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !terms.isEmpty else { return [] }

        let candidates = filterByKinds(items, kinds: kinds)
        var hits: [GlobalSearchHit] = []
        for item in candidates {
            let titleText = normalize(item.title)
            var score = 0
            var matchedAll = true
            for term in terms {
                let inTitle = titleText.contains(term)
                let inBody = item.searchText.contains(term)
                if !inTitle && !inBody {
                    matchedAll = false
                    break
                }
                score += inTitle ? 10 : 3
            }
            if matchedAll {
                hits.append(GlobalSearchHit(item: item, score: score))
            }
        }
        return hits.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.item.date != rhs.item.date { return lhs.item.date > rhs.item.date }
            return lhs.item.id < rhs.item.id
        }
    }
}
