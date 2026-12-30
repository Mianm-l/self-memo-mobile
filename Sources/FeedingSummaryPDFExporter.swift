import PDFKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum FeedingPDFExportScope: String, CaseIterable, Identifiable {
    case singlePet
    case allPetsSeparately

    var id: String { rawValue }

    var label: String {
        switch self {
        case .singlePet: return "单只宠物"
        case .allPetsSeparately: return "全部宠物（逐只独立）"
        }
    }
}

enum FeedingPDFTimeRangeMode: String, CaseIterable, Identifiable {
    case all
    case custom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "全量时间"
        case .custom: return "手选时间区间"
        }
    }
}

enum FeedingPDFQuickPreset: String, CaseIterable, Identifiable {
    case last7Days
    case last30Days
    case last90Days
    case thisMonth

    var id: String { rawValue }

    var label: String {
        switch self {
        case .last7Days: return "近 7 天"
        case .last30Days: return "近 30 天"
        case .last90Days: return "近 90 天"
        case .thisMonth: return "本月"
        }
    }

    func dateRange(reference: Date = Date()) -> (start: Date, end: Date) {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: reference)
        switch self {
        case .last7Days:
            let start = calendar.date(byAdding: .day, value: -6, to: today) ?? today
            return (start, today)
        case .last30Days:
            let start = calendar.date(byAdding: .day, value: -29, to: today) ?? today
            return (start, today)
        case .last90Days:
            let start = calendar.date(byAdding: .day, value: -89, to: today) ?? today
            return (start, today)
        case .thisMonth:
            let comps = calendar.dateComponents([.year, .month], from: today)
            let start = calendar.date(from: comps) ?? today
            return (start, today)
        }
    }
}

struct FeedingPDFExportOptions: Equatable {
    var timeRangeMode: FeedingPDFTimeRangeMode = .all
    var startDate: Date = Calendar.current.date(byAdding: .day, value: -29, to: Calendar.current.startOfDay(for: Date()))
        ?? Calendar.current.startOfDay(for: Date())
    var endDate: Date = Calendar.current.startOfDay(for: Date())
    var sortDescending: Bool = true
    var skipEmptyPetsInBatch: Bool = true

    var normalizedDateBounds: (start: Date, end: Date)? {
        guard timeRangeMode == .custom else { return nil }
        let cal = Calendar.current
        let s = cal.startOfDay(for: startDate)
        let e = cal.startOfDay(for: endDate)
        return s <= e ? (s, e) : (e, s)
    }

    var normalizedStartKey: String? {
        normalizedDateBounds.map { PetFeedingStore.dayKey(for: $0.start) }
    }

    var normalizedEndKey: String? {
        normalizedDateBounds.map { PetFeedingStore.dayKey(for: $0.end) }
    }
}

struct FeedingPDFDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.pdf] }

    let data: Data
    let preferredFilename: String?

    init(data: Data, preferredFilename: String? = nil) {
        self.data = data
        self.preferredFilename = preferredFilename
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
        self.preferredFilename = configuration.file.filename
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let wrapper = FileWrapper(regularFileWithContents: data)
        if let preferredFilename, !preferredFilename.isEmpty {
            wrapper.preferredFilename = preferredFilename.hasSuffix(".pdf")
                ? preferredFilename
                : "\(preferredFilename).pdf"
        }
        return wrapper
    }
}

struct FeedingPDFGenerationOutput {
    let data: Data
    let pageCount: Int
    let entryCount: Int
    let dayCount: Int
    let totalKcal: Double
}

struct FeedingPetPDFBundle: Identifiable {
    let pet: PetProfile
    let data: Data
    let shareURL: URL
    let fileBaseName: String
    let pageCount: Int
    let entryCount: Int
    let dayCount: Int
    let totalKcal: Double

    var id: UUID { pet.id }

    var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
    }
}

enum BatchFileExportResult {
    case saved([URL])
    case cancelled
}

/// 调用系统「文件」App 导出多份独立 PDF 文件
struct DocumentExportPicker: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let urls: [URL]
    let onComplete: (BatchFileExportResult) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: urls, asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let parent: DocumentExportPicker

        init(parent: DocumentExportPicker) {
            self.parent = parent
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            parent.onComplete(.saved(urls))
            parent.dismiss()
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.onComplete(.cancelled)
            parent.dismiss()
        }
    }
}

/// 本地生成分宠 A4 喂食记录报告 PDF（含宠物信息、阶段汇总、食物结构统计与每日分餐明细）
enum FeedingSummaryPDFExporter {

    private static let pageWidth: CGFloat = 595.2   // A4 72dpi
    private static let pageHeight: CGFloat = 841.8
    private static let marginX: CGFloat = 36
    private static let topMargin: CGFloat = 40
    private static let bottomMargin: CGFloat = 48
    private static var contentWidth: CGFloat { pageWidth - marginX * 2 } // 523.2

    // UI 4.0 清屿宠记冷调色板（与 AppTheme / MedicalSummaryPDFExporter 保持一致）
    private static let brandBlue = UIColor(red: 0.145, green: 0.388, blue: 0.651, alpha: 1)      // #2563A6
    private static let deepBlue = UIColor(red: 0.118, green: 0.314, blue: 0.525, alpha: 1)       // #1E5086
    private static let softBlueFill = UIColor(red: 0.933, green: 0.957, blue: 0.980, alpha: 1)   // #EEF4FA
    private static let softBlueBorder = UIColor(red: 0.765, green: 0.839, blue: 0.918, alpha: 1) // #C3D6EA
    private static let badgeBlueFill = UIColor(red: 0.863, green: 0.910, blue: 0.961, alpha: 1)  // #DCE8F5

    private static let mintGreen = UIColor(red: 0.145, green: 0.541, blue: 0.455, alpha: 1)      // #258A74
    private static let softGreenFill = UIColor(red: 0.925, green: 0.965, blue: 0.953, alpha: 1)  // #ECF6F3

    private static let amberAccent = UIColor(red: 0.561, green: 0.384, blue: 0.118, alpha: 1)    // #8F621E
    private static let amberStrip = UIColor(red: 0.722, green: 0.510, blue: 0.188, alpha: 1)     // #B88230
    private static let softAmberFill = UIColor(red: 0.984, green: 0.965, blue: 0.925, alpha: 1)  // #FBF6EC
    private static let softAmberBorder = UIColor(red: 0.922, green: 0.843, blue: 0.698, alpha: 1)// #EBD7B2

    private static let purpleAccent = UIColor(red: 0.231, green: 0.427, blue: 0.549, alpha: 1)   // #3B6D8C 深海钢蓝（统一冷色系）

    private static let inkDark = UIColor(red: 0.059, green: 0.090, blue: 0.165, alpha: 1)        // #0F172A
    private static let inkBody = UIColor(red: 0.118, green: 0.161, blue: 0.231, alpha: 1)        // #1E293B
    private static let inkSecondary = UIColor(red: 0.278, green: 0.333, blue: 0.412, alpha: 1)   // #475569
    private static let inkMuted = UIColor(red: 0.392, green: 0.455, blue: 0.545, alpha: 1)       // #64748B

    private static let slateHeaderFill = UIColor(red: 0.945, green: 0.961, blue: 0.976, alpha: 1)// #F1F5F9
    private static let zebraFill = UIColor(red: 0.973, green: 0.980, blue: 0.988, alpha: 1)      // #F8FAFC
    private static let lineLight = UIColor(red: 0.886, green: 0.910, blue: 0.941, alpha: 1)      // #E2E8F0
    private static let lineStrong = UIColor(red: 0.796, green: 0.835, blue: 0.882, alpha: 1)     // #CBD5E1

    private static let dayBannerFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd  EEE"
        return formatter
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    private final class PDFPageCursor {
        let context: UIGraphicsPDFRendererContext
        let petName: String
        let totalPages: Int?
        var pageNumber: Int = 0
        var y: CGFloat = FeedingSummaryPDFExporter.topMargin

        var cg: CGContext { context.cgContext }

        var usablePageHeight: CGFloat {
            FeedingSummaryPDFExporter.pageHeight - FeedingSummaryPDFExporter.topMargin - FeedingSummaryPDFExporter.bottomMargin
        }

        init(context: UIGraphicsPDFRendererContext, petName: String, totalPages: Int?) {
            self.context = context
            self.petName = petName
            self.totalPages = totalPages
        }

        func beginPage() {
            context.beginPage()
            pageNumber += 1
            y = FeedingSummaryPDFExporter.topMargin
            if pageNumber > 1 {
                FeedingSummaryPDFExporter.drawRunningHeader(in: cg, petName: petName)
            }
            FeedingSummaryPDFExporter.drawRunningFooter(
                in: cg,
                pageNumber: pageNumber,
                totalPages: totalPages,
                petName: petName
            )
        }

        @discardableResult
        func ensureSpace(_ requiredHeight: CGFloat) -> Bool {
            if y + requiredHeight > FeedingSummaryPDFExporter.pageHeight - FeedingSummaryPDFExporter.bottomMargin {
                beginPage()
                return true
            }
            return false
        }
    }

    private struct DailyGroup {
        let dayKey: String
        let date: Date?
        let summary: DailyFeedingSummary
    }

    private struct FoodAggregate {
        let foodName: String
        let category: FoodCategory
        let mode: FoodCalculationMode
        let count: Int
        let totalGrams: Double
        let totalKcal: Double
        let proteinG: Double
        let fatG: Double
        let carbG: Double
    }

    private struct PeriodMetrics {
        let entryCount: Int
        let recordedDays: Int
        let spanDays: Int
        let totalKcal: Double
        let totalGrams: Double
        let totalProteinG: Double
        let totalFatG: Double
        let totalCarbG: Double
        let totalRatioKcal: Double
        let totalSingleKcal: Double
        let onTargetDays: Int
        let underDays: Int
        let overDays: Int
        let earliestDayKey: String?
        let latestDayKey: String?
    }

    // MARK: - Public Generation & File APIs

    static func generatePDF(
        pet: PetProfile,
        store: PetFeedingStore,
        options: FeedingPDFExportOptions
    ) -> FeedingPDFGenerationOutput {
        let bounds = options.normalizedDateBounds
        let scopedEntries = store.entries(for: pet.id, from: bounds?.start, to: bounds?.end)
        let dailyGroups = buildDailyGroups(entries: scopedEntries, sortDescending: options.sortDescending)
        let metrics = buildPeriodMetrics(pet: pet, dailyGroups: dailyGroups, options: options)
        let foodAggregates = buildFoodAggregates(entries: scopedEntries)
        let rangeDescription = formattedRangeDescription(options: options, metrics: metrics)

        // 双遍渲染：第一遍计算总页数，第二遍写入带总页码的页脚
        let firstPass = renderPDF(
            pet: pet,
            dailyGroups: dailyGroups,
            metrics: metrics,
            foodAggregates: foodAggregates,
            rangeDescription: rangeDescription,
            options: options,
            totalPages: nil
        )
        let finalPass = renderPDF(
            pet: pet,
            dailyGroups: dailyGroups,
            metrics: metrics,
            foodAggregates: foodAggregates,
            rangeDescription: rangeDescription,
            options: options,
            totalPages: firstPass.pageCount
        )

        return FeedingPDFGenerationOutput(
            data: finalPass.data,
            pageCount: finalPass.pageCount,
            entryCount: metrics.entryCount,
            dayCount: metrics.recordedDays,
            totalKcal: metrics.totalKcal
        )
    }

    static func generateBatchBundles(
        store: PetFeedingStore,
        options: FeedingPDFExportOptions
    ) -> [FeedingPetPDFBundle] {
        clearTemporaryExportDirectory()
        var usedBaseNames = Set<String>()
        var results: [FeedingPetPDFBundle] = []

        for pet in store.pets {
            let output = generatePDF(pet: pet, store: store, options: options)
            if options.skipEmptyPetsInBatch && output.entryCount == 0 {
                continue
            }

            let rawBase = defaultFilename(for: pet, options: options)
            var uniqueBase = rawBase
            var suffix = 2
            while !usedBaseNames.insert(uniqueBase).inserted {
                uniqueBase = "\(rawBase)-\(suffix)"
                suffix += 1
            }

            guard let url = makeTemporaryPDFURL(fileBaseName: uniqueBase, data: output.data, clearDirectory: false) else {
                continue
            }

            results.append(
                FeedingPetPDFBundle(
                    pet: pet,
                    data: output.data,
                    shareURL: url,
                    fileBaseName: uniqueBase,
                    pageCount: output.pageCount,
                    entryCount: output.entryCount,
                    dayCount: output.dayCount,
                    totalKcal: output.totalKcal
                )
            )
        }

        return results
    }

    static func defaultFilename(for pet: PetProfile, options: FeedingPDFExportOptions) -> String {
        let safePetName = sanitizedFilenameComponent(pet.name)
        let baseName = safePetName.isEmpty ? "宠物" : safePetName
        if let startKey = options.normalizedStartKey, let endKey = options.normalizedEndKey {
            if startKey == endKey {
                return "\(baseName)-喂食记录-\(startKey)"
            }
            return "\(baseName)-喂食记录-\(startKey)_至_\(endKey)"
        }
        return "\(baseName)-喂食记录-全量-\(PetFeedingStore.dayKey(for: Date()))"
    }

    static func makeTemporaryPDFURL(
        fileBaseName: String,
        data: Data,
        clearDirectory: Bool = true
    ) -> URL? {
        if clearDirectory {
            clearTemporaryExportDirectory()
        }
        guard let dir = temporaryExportDirectoryURL() else { return nil }
        let safeBase = sanitizedFilenameComponent(fileBaseName)
        let finalBase = safeBase.isEmpty ? "宠物喂食记录" : safeBase
        let url = dir.appendingPathComponent("\(finalBase).pdf")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    private static func temporaryExportDirectoryURL() -> URL? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MouseMemoFeedingPDF", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        } catch {
            return nil
        }
    }

    private static func clearTemporaryExportDirectory() {
        guard let dir = temporaryExportDirectoryURL(),
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return
        }
        for file in files {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func sanitizedFilenameComponent(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let cleaned = raw
            .components(separatedBy: forbidden)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
        return cleaned
    }

    // MARK: - Aggregation

    private static func buildDailyGroups(
        entries: [FeedingLogEntry],
        sortDescending: Bool
    ) -> [DailyGroup] {
        let grouped = Dictionary(grouping: entries, by: \.dayKey)
        let groups: [DailyGroup] = grouped.map { dayKey, dayLogs in
            let sortedLogs = dayLogs.sorted { lhs, rhs in
                if lhs.mealSlot.sortOrder != rhs.mealSlot.sortOrder {
                    return lhs.mealSlot.sortOrder < rhs.mealSlot.sortOrder
                }
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt < rhs.createdAt
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            let summary = PetFeedingStore.summarize(sortedLogs)
            return DailyGroup(
                dayKey: dayKey,
                date: PetFeedingStore.date(fromDayKey: dayKey),
                summary: summary
            )
        }

        return groups.sorted { lhs, rhs in
            sortDescending ? (lhs.dayKey > rhs.dayKey) : (lhs.dayKey < rhs.dayKey)
        }
    }

    private static func buildPeriodMetrics(
        pet: PetProfile,
        dailyGroups: [DailyGroup],
        options: FeedingPDFExportOptions
    ) -> PeriodMetrics {
        let target = Swift.max(1.0, pet.dailyTargetKcal)
        var entryCount = 0
        var totalKcal = 0.0
        var totalGrams = 0.0
        var totalProtein = 0.0
        var totalFat = 0.0
        var totalCarb = 0.0
        var totalRatioKcal = 0.0
        var totalSingleKcal = 0.0
        var onTargetDays = 0
        var underDays = 0
        var overDays = 0

        for group in dailyGroups {
            let s = group.summary
            entryCount += s.entries.count
            totalKcal += s.totalKcal
            totalGrams += s.totalGrams
            totalProtein += s.proteinG
            totalFat += s.fatG
            totalCarb += s.carbG
            totalRatioKcal += s.ratioKcal
            totalSingleKcal += s.singleKcal

            let ratio = s.totalKcal / target
            if ratio >= 0.90 && ratio <= 1.10 {
                onTargetDays += 1
            } else if ratio > 1.10 {
                overDays += 1
            } else {
                underDays += 1
            }
        }

        let earliestKey = dailyGroups.map(\.dayKey).min()
        let latestKey = dailyGroups.map(\.dayKey).max()

        let spanStart: Date?
        let spanEnd: Date?
        if let bounds = options.normalizedDateBounds {
            spanStart = bounds.start
            spanEnd = bounds.end
        } else {
            spanStart = earliestKey.flatMap { PetFeedingStore.date(fromDayKey: $0) }
            spanEnd = latestKey.flatMap { PetFeedingStore.date(fromDayKey: $0) }
        }

        let spanDays: Int
        if let spanStart, let spanEnd {
            let cal = Calendar(identifier: .gregorian)
            let diff = cal.dateComponents([.day], from: spanStart, to: spanEnd).day ?? 0
            spanDays = Swift.max(1, abs(diff) + 1)
        } else {
            spanDays = 0
        }

        return PeriodMetrics(
            entryCount: entryCount,
            recordedDays: dailyGroups.count,
            spanDays: spanDays,
            totalKcal: totalKcal,
            totalGrams: totalGrams,
            totalProteinG: totalProtein,
            totalFatG: totalFat,
            totalCarbG: totalCarb,
            totalRatioKcal: totalRatioKcal,
            totalSingleKcal: totalSingleKcal,
            onTargetDays: onTargetDays,
            underDays: underDays,
            overDays: overDays,
            earliestDayKey: earliestKey,
            latestDayKey: latestKey
        )
    }

    private static func buildFoodAggregates(entries: [FeedingLogEntry]) -> [FoodAggregate] {
        struct Key: Hashable {
            let name: String
            let category: FoodCategory
            let mode: FoodCalculationMode
        }

        var buckets: [Key: (count: Int, grams: Double, kcal: Double, protein: Double, fat: Double, carb: Double)] = [:]
        for entry in entries {
            let key = Key(name: entry.foodName, category: entry.category, mode: entry.mode)
            var current = buckets[key] ?? (0, 0, 0, 0, 0, 0)
            current.count += 1
            current.grams += entry.grams
            current.kcal += entry.kcal
            current.protein += entry.proteinG
            current.fat += entry.fatG
            current.carb += entry.carbG
            buckets[key] = current
        }

        return buckets.map { key, val in
            FoodAggregate(
                foodName: key.name,
                category: key.category,
                mode: key.mode,
                count: val.count,
                totalGrams: val.grams,
                totalKcal: val.kcal,
                proteinG: val.protein,
                fatG: val.fat,
                carbG: val.carb
            )
        }.sorted { lhs, rhs in
            if abs(lhs.totalKcal - rhs.totalKcal) > 0.1 {
                return lhs.totalKcal > rhs.totalKcal
            }
            return lhs.totalGrams > rhs.totalGrams
        }
    }

    private static func formattedRangeDescription(
        options: FeedingPDFExportOptions,
        metrics: PeriodMetrics
    ) -> String {
        if let startKey = options.normalizedStartKey, let endKey = options.normalizedEndKey {
            return startKey == endKey ? "\(startKey)（单日）" : "\(startKey) 至 \(endKey)"
        }
        if let earliest = metrics.earliestDayKey, let latest = metrics.latestDayKey {
            return earliest == latest
                ? "全量时间（\(earliest)）"
                : "全量时间（\(earliest) 至 \(latest)）"
        }
        return "全量时间（暂无记录）"
    }

    // MARK: - PDF Rendering

    private static func renderPDF(
        pet: PetProfile,
        dailyGroups: [DailyGroup],
        metrics: PeriodMetrics,
        foodAggregates: [FoodAggregate],
        rangeDescription: String,
        options: FeedingPDFExportOptions,
        totalPages: Int?
    ) -> (data: Data, pageCount: Int) {
        let pageRect = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: "\(pet.name) 宠物喂食记录报告",
            kCGPDFContextAuthor as String: "随手备忘 MouseMemo"
        ]
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect, format: format)

        var renderedPages = 0
        let data = renderer.pdfData { ctx in
            let cursor = PDFPageCursor(context: ctx, petName: pet.name, totalPages: totalPages)
            cursor.beginPage()

            // 1. 宠物档案与统计范围页头
            cursor.y = drawPetHeaderBanner(
                in: cursor.cg,
                pet: pet,
                metrics: metrics,
                rangeDescription: rangeDescription,
                startY: cursor.y
            )
            cursor.y += 14

            // 2. 阶段汇总（KPI 卡片 + 食物结构统计）
            if metrics.entryCount > 0 {
                drawPeriodSummarySection(
                    pet: pet,
                    metrics: metrics,
                    foodAggregates: foodAggregates,
                    cursor: cursor
                )
                cursor.y += 14
            }

            // 3. 每日分餐明细
            drawDailyTimelineSection(
                pet: pet,
                dailyGroups: dailyGroups,
                metrics: metrics,
                options: options,
                cursor: cursor
            )

            renderedPages = cursor.pageNumber
        }

        return (data, renderedPages)
    }

    // MARK: - Block 1: Pet Header Banner

    private static func drawPetHeaderBanner(
        in cg: CGContext,
        pet: PetProfile,
        metrics: PeriodMetrics,
        rangeDescription: String,
        startY: CGFloat
    ) -> CGFloat {
        let titleFont = UIFont.systemFont(ofSize: 15, weight: .bold)
        let metaFont = UIFont.systemFont(ofSize: 9.2, weight: .medium)
        let noteFont = UIFont.systemFont(ofSize: 8.5, weight: .regular)
        let statsFont = UIFont.systemFont(ofSize: 8.3, weight: .regular)
        let badgeFont = UIFont.systemFont(ofSize: 8.2, weight: .semibold)

        let titleStr = "\(pet.name) · 宠物喂食记录报告"
        let badgeStr = "\(metrics.recordedDays) 天 · \(metrics.entryCount) 笔记录"

        let rerKcal = Int(PetSpecies.calculateRER(weightKg: pet.weightKg).rounded())
        let targetKcal = Int(Swift.max(1, pet.dailyTargetKcal).rounded())

        var metaParts: [String] = [pet.species.label]
        if pet.sex != .unknown { metaParts.append(pet.sex.label) }
        if let age = pet.displayAgeText { metaParts.append("年龄 \(age)") }
        if !pet.breed.isEmpty { metaParts.append(pet.breed) }
        metaParts.append("体重 \(PetFeedingStore.formatDecimal(pet.weightKg)) kg")
        metaParts.append("每日目标 \(targetKcal) kcal（MER \(PetFeedingStore.formatDecimal(pet.merFactor))× · RER ≈ \(rerKcal)）")
        let subStr = metaParts.joined(separator: "  ·  ")

        var healthParts: [String] = []
        if !pet.allergies.isEmpty {
            healthParts.append("过敏/忌口：\(pet.allergies.joined(separator: "、"))")
        }
        if !pet.chronicConditions.isEmpty {
            healthParts.append("慢性关注：\(pet.chronicConditions.joined(separator: "、"))")
        }
        let healthStr = healthParts.joined(separator: "   |   ")

        let leftStats = "统计范围：\(rangeDescription)"
        let rightStats = "生成时间：\(dateTimeFormatter.string(from: Date()))"

        let innerLeftX = marginX + 16
        let innerWidth = contentWidth - 28
        let badgeSize = measureSingleLineSize(badgeStr, font: badgeFont)
        let badgePillWidth = badgeSize.width + 14
        let titleMaxWidth = Swift.max(120, innerWidth - badgePillWidth - 10)

        let titleH = measureTextHeight(titleStr, font: titleFont, width: titleMaxWidth, lineSpacing: 1.5)
        let subH = measureTextHeight(subStr, font: metaFont, width: innerWidth, lineSpacing: 1.8)
        let healthH = healthStr.isEmpty ? 0 : measureTextHeight(healthStr, font: noteFont, width: innerWidth, lineSpacing: 1.6) + 4
        let leftStatsH = measureTextHeight(leftStats, font: statsFont, width: innerWidth * 0.58, lineSpacing: 1.2)
        let rightStatsH = measureTextHeight(rightStats, font: statsFont, width: innerWidth * 0.42, lineSpacing: 1.2)
        let statsH = Swift.max(leftStatsH, rightStatsH)

        let totalHeight = 12 + Swift.max(titleH, 18) + 6 + subH + healthH + 8 + 1 + 6 + statsH + 11
        let boxRect = CGRect(x: marginX, y: startY, width: contentWidth, height: totalHeight)

        drawAccentCard(
            in: cg,
            rect: boxRect,
            cornerRadius: 9,
            fillColor: softBlueFill,
            borderColor: softBlueBorder,
            borderWidth: 0.9,
            accentColor: deepBlue,
            accentEdge: .left(4)
        )

        var y = startY + 12
        let titleBottom = drawText(
            in: cg,
            text: titleStr,
            font: titleFont,
            color: inkDark,
            x: innerLeftX,
            width: titleMaxWidth,
            startY: y,
            lineSpacing: 1.5
        )

        let badgeRect = CGRect(
            x: marginX + contentWidth - 12 - badgePillWidth,
            y: y + 1,
            width: badgePillWidth,
            height: 17
        )
        drawPillBadge(
            in: cg,
            rect: badgeRect,
            text: badgeStr,
            font: badgeFont,
            textColor: deepBlue,
            fillColor: badgeBlueFill
        )

        y = Swift.max(titleBottom, y + 18) + 6
        y = drawText(
            in: cg,
            text: subStr,
            font: metaFont,
            color: inkBody,
            x: innerLeftX,
            width: innerWidth,
            startY: y,
            lineSpacing: 1.8
        )

        if !healthStr.isEmpty {
            y += 4
            y = drawText(
                in: cg,
                text: healthStr,
                font: noteFont,
                color: amberAccent,
                x: innerLeftX,
                width: innerWidth,
                startY: y,
                lineSpacing: 1.6
            )
        }

        y += 8
        drawHairline(
            in: cg,
            x: innerLeftX,
            y: y,
            width: innerWidth,
            color: softBlueBorder,
            lineWidth: 0.6
        )
        y += 6

        _ = drawText(
            in: cg,
            text: leftStats,
            font: statsFont,
            color: inkMuted,
            x: innerLeftX,
            width: innerWidth * 0.58,
            startY: y,
            lineSpacing: 1.2
        )
        _ = drawText(
            in: cg,
            text: rightStats,
            font: statsFont,
            color: inkMuted,
            x: innerLeftX + innerWidth * 0.58,
            width: innerWidth * 0.42,
            startY: y,
            lineSpacing: 1.2,
            alignment: .right
        )

        return boxRect.maxY
    }

    // MARK: - Block 2: Period Summary

    private struct KPICardSpec {
        let title: String
        let value: String
        let subtitle: String
        let accentColor: UIColor
        let fillColor: UIColor
        let borderColor: UIColor
    }

    private static func drawPeriodSummarySection(
        pet: PetProfile,
        metrics: PeriodMetrics,
        foodAggregates: [FoodAggregate],
        cursor: PDFPageCursor
    ) {
        let dayCountDouble = Double(Swift.max(1, metrics.recordedDays))
        let target = Swift.max(1.0, pet.dailyTargetKcal)
        let avgKcal = metrics.totalKcal / dayCountDouble
        let avgGrams = metrics.totalGrams / dayCountDouble
        let avgProtein = metrics.totalProteinG / dayCountDouble
        let avgFat = metrics.totalFatG / dayCountDouble
        let avgCarb = metrics.totalCarbG / dayCountDouble
        let avgTargetPct = Int(((avgKcal / target) * 100.0).rounded())

        let ratioSharePct: Int
        if metrics.totalKcal > 0 {
            ratioSharePct = Int(((metrics.totalRatioKcal / metrics.totalKcal) * 100.0).rounded())
        } else {
            ratioSharePct = 0
        }
        let singleSharePct = metrics.totalKcal > 0 ? (100 - ratioSharePct) : 0

        let avgRatio = avgKcal / target
        let kpi1Accent: UIColor
        let kpi1Fill: UIColor
        let kpi1Border: UIColor
        if avgRatio >= 0.90 && avgRatio <= 1.10 {
            kpi1Accent = mintGreen
            kpi1Fill = softGreenFill
            kpi1Border = mintGreen.withAlphaComponent(0.32)
        } else if avgRatio > 1.10 {
            kpi1Accent = amberStrip
            kpi1Fill = softAmberFill
            kpi1Border = softAmberBorder
        } else {
            kpi1Accent = brandBlue
            kpi1Fill = softBlueFill
            kpi1Border = softBlueBorder
        }

        let specs: [KPICardSpec] = [
            KPICardSpec(
                title: "日均热量摄入",
                value: "\(Int(avgKcal.rounded())) kcal",
                subtitle: "目标 \(Int(target.rounded())) · \(avgTargetPct)%",
                accentColor: kpi1Accent,
                fillColor: kpi1Fill,
                borderColor: kpi1Border
            ),
            KPICardSpec(
                title: "记录天数与达标",
                value: "\(metrics.recordedDays) 天 · \(metrics.entryCount) 笔",
                subtitle: "达标 \(metrics.onTargetDays) · 低 \(metrics.underDays) · 超 \(metrics.overDays)",
                accentColor: mintGreen,
                fillColor: zebraFill,
                borderColor: lineLight
            ),
            KPICardSpec(
                title: "日均三大营养",
                value: "蛋\(PetFeedingStore.formatDecimal(avgProtein)) / 脂\(PetFeedingStore.formatDecimal(avgFat))g",
                subtitle: "碳水 \(PetFeedingStore.formatDecimal(avgCarb))g · 总重 \(PetFeedingStore.formatGrams(avgGrams))g",
                accentColor: purpleAccent,
                fillColor: zebraFill,
                borderColor: lineLight
            ),
            KPICardSpec(
                title: "阶段累计摄入",
                value: "\(Int(metrics.totalKcal.rounded())) kcal",
                subtitle: "总重 \(PetFeedingStore.formatGrams(metrics.totalGrams))g · 配方\(ratioSharePct)%/原料\(singleSharePct)%",
                accentColor: deepBlue,
                fillColor: zebraFill,
                borderColor: lineLight
            )
        ]

        let titleFont = UIFont.systemFont(ofSize: 7.8, weight: .semibold)
        let valFont = UIFont.monospacedDigitSystemFont(ofSize: 10.6, weight: .bold)
        let subFont = UIFont.monospacedDigitSystemFont(ofSize: 7.5, weight: .regular)
        let gap: CGFloat = 8
        let cardW = (contentWidth - gap * 3) / 4.0
        let innerW = cardW - 14

        let cardHeights: [CGFloat] = specs.map { spec in
            let th = measureTextHeight(spec.title, font: titleFont, width: innerW, lineSpacing: 1.2)
            let vh = measureTextHeight(spec.value, font: valFont, width: innerW, lineSpacing: 1.2)
            let sh = measureTextHeight(spec.subtitle, font: subFont, width: innerW, lineSpacing: 1.3)
            return 8 + th + 4 + vh + 4 + sh + 8
        }
        let maxCardH = Swift.max(58, cardHeights.max() ?? 58)

        let subtitleText = metrics.spanDays > 0
            ? "区间跨度 \(metrics.spanDays) 天 · 有记录 \(metrics.recordedDays) 天"
            : "有记录 \(metrics.recordedDays) 天"

        cursor.ensureSpace(28 + maxCardH + 10)
        cursor.y = drawSectionHeading(
            in: cursor.cg,
            title: "阶段喂食汇总",
            subtitle: subtitleText,
            startY: cursor.y
        )

        for (index, spec) in specs.enumerated() {
            let x = marginX + CGFloat(index) * (cardW + gap)
            let rect = CGRect(x: x, y: cursor.y, width: cardW, height: maxCardH)
            drawAccentCard(
                in: cursor.cg,
                rect: rect,
                cornerRadius: 6,
                fillColor: spec.fillColor,
                borderColor: spec.borderColor,
                borderWidth: 0.7,
                accentColor: spec.accentColor,
                accentEdge: .top(2.5)
            )

            var ty = cursor.y + 8
            ty = drawText(
                in: cursor.cg,
                text: spec.title,
                font: titleFont,
                color: inkMuted,
                x: x + 7,
                width: innerW,
                startY: ty,
                lineSpacing: 1.2
            )
            ty += 4
            ty = drawText(
                in: cursor.cg,
                text: spec.value,
                font: valFont,
                color: inkDark,
                x: x + 7,
                width: innerW,
                startY: ty,
                lineSpacing: 1.2
            )
            ty += 4
            _ = drawText(
                in: cursor.cg,
                text: spec.subtitle,
                font: subFont,
                color: inkSecondary,
                x: x + 7,
                width: innerW,
                startY: ty,
                lineSpacing: 1.3
            )
        }

        cursor.y += maxCardH

        if !foodAggregates.isEmpty {
            cursor.y += 12
            drawFoodBreakdownTable(
                aggregates: foodAggregates,
                totalKcal: metrics.totalKcal,
                cursor: cursor
            )
        }
    }

    private static func drawFoodBreakdownTable(
        aggregates: [FoodAggregate],
        totalKcal: Double,
        cursor: PDFPageCursor
    ) {
        let displayRows: [FoodAggregate]
        if aggregates.count > 15 {
            let top = Array(aggregates.prefix(14))
            let rest = aggregates.dropFirst(14)
            let restAgg = FoodAggregate(
                foodName: "其余 \(rest.count) 项食物合计",
                category: .treat,
                mode: .ratio,
                count: rest.reduce(0) { $0 + $1.count },
                totalGrams: rest.reduce(0) { $0 + $1.totalGrams },
                totalKcal: rest.reduce(0) { $0 + $1.totalKcal },
                proteinG: rest.reduce(0) { $0 + $1.proteinG },
                fatG: rest.reduce(0) { $0 + $1.fatG },
                carbG: rest.reduce(0) { $0 + $1.carbG }
            )
            displayRows = top + [restAgg]
        } else {
            displayRows = aggregates
        }

        guard !displayRows.isEmpty else { return }

        let subHeadingFont = UIFont.systemFont(ofSize: 9.2, weight: .bold)
        let headerFont = UIFont.systemFont(ofSize: 8.0, weight: .bold)
        let nameFont = UIFont.systemFont(ofSize: 8.6, weight: .semibold)
        let cellFont = UIFont.monospacedDigitSystemFont(ofSize: 8.3, weight: .regular)
        let boldCellFont = UIFont.monospacedDigitSystemFont(ofSize: 8.4, weight: .semibold)

        let colW1: CGFloat = 186
        let colW2: CGFloat = 104
        let colW3: CGFloat = 44
        let colW4: CGFloat = 66
        let colW5: CGFloat = 72
        let colW6: CGFloat = contentWidth - (colW1 + colW2 + colW3 + colW4 + colW5) // 51.2

        let colX1 = marginX
        let colX2 = colX1 + colW1
        let colX3 = colX2 + colW2
        let colX4 = colX3 + colW3
        let colX5 = colX4 + colW4
        let colX6 = colX5 + colW5

        let headerH: CGFloat = 20

        func drawHeader(at y: CGFloat) -> CGFloat {
            let rect = drawTableHeaderBackground(in: cursor.cg, x: marginX, y: y, width: contentWidth, height: headerH, cornerRadius: 5)
            let ty = y + 4.5
            _ = drawText(in: cursor.cg, text: "进食项目", font: headerFont, color: inkSecondary, x: colX1 + 8, width: colW1 - 12, startY: ty)
            _ = drawText(in: cursor.cg, text: "分类 / 计算方式", font: headerFont, color: inkSecondary, x: colX2 + 4, width: colW2 - 8, startY: ty)
            _ = drawText(in: cursor.cg, text: "次数", font: headerFont, color: inkSecondary, x: colX3 + 2, width: colW3 - 6, startY: ty, alignment: .right)
            _ = drawText(in: cursor.cg, text: "累计克重", font: headerFont, color: inkSecondary, x: colX4 + 2, width: colW4 - 6, startY: ty, alignment: .right)
            _ = drawText(in: cursor.cg, text: "累计热量", font: headerFont, color: inkSecondary, x: colX5 + 2, width: colW5 - 6, startY: ty, alignment: .right)
            _ = drawText(in: cursor.cg, text: "占比", font: headerFont, color: inkSecondary, x: colX6 + 2, width: colW6 - 10, startY: ty, alignment: .right)
            return rect.maxY
        }

        let firstRowH = measureFoodAggregateRowHeight(
            displayRows[0],
            colW1: colW1,
            colW2: colW2,
            nameFont: nameFont,
            cellFont: cellFont
        )
        cursor.ensureSpace(18 + headerH + firstRowH)

        cursor.y = drawText(
            in: cursor.cg,
            text: "进食项目结构统计（共 \(aggregates.count) 项）",
            font: subHeadingFont,
            color: inkSecondary,
            x: marginX + 2,
            width: contentWidth - 4,
            startY: cursor.y,
            lineSpacing: 1.3
        )
        cursor.y += 4
        cursor.y = drawHeader(at: cursor.y)

        for (index, item) in displayRows.enumerated() {
            let rowH = measureFoodAggregateRowHeight(
                item,
                colW1: colW1,
                colW2: colW2,
                nameFont: nameFont,
                cellFont: cellFont
            )
            if cursor.ensureSpace(rowH) {
                cursor.y = drawHeader(at: cursor.y)
            }

            let rowRect = CGRect(x: marginX, y: cursor.y, width: contentWidth, height: rowH)
            let bg = index % 2 == 1 ? zebraFill : UIColor.white
            cursor.cg.saveGState()
            bg.setFill()
            UIRectFill(rowRect)
            cursor.cg.restoreGState()

            let isRollupRow = aggregates.count > 15 && index == displayRows.count - 1
            let typeLabel = isRollupRow ? "多项汇总" : "\(item.category.label) · \(item.mode.badgeLabel)"
            let sharePct = totalKcal > 0 ? Int(((item.totalKcal / totalKcal) * 100.0).rounded()) : 0

            let ty = cursor.y + 4.5
            _ = drawText(
                in: cursor.cg,
                text: item.foodName,
                font: nameFont,
                color: isRollupRow ? inkSecondary : inkDark,
                x: colX1 + 8,
                width: colW1 - 12,
                startY: ty,
                lineSpacing: 1.4
            )
            _ = drawText(
                in: cursor.cg,
                text: typeLabel,
                font: cellFont,
                color: inkSecondary,
                x: colX2 + 4,
                width: colW2 - 8,
                startY: ty,
                lineSpacing: 1.4
            )
            _ = drawText(
                in: cursor.cg,
                text: "\(item.count)",
                font: cellFont,
                color: inkBody,
                x: colX3 + 2,
                width: colW3 - 6,
                startY: ty,
                alignment: .right
            )
            _ = drawText(
                in: cursor.cg,
                text: "\(PetFeedingStore.formatGrams(item.totalGrams))g",
                font: cellFont,
                color: inkBody,
                x: colX4 + 2,
                width: colW4 - 6,
                startY: ty,
                alignment: .right
            )
            _ = drawText(
                in: cursor.cg,
                text: "\(Int(item.totalKcal.rounded())) kcal",
                font: boldCellFont,
                color: inkDark,
                x: colX5 + 2,
                width: colW5 - 6,
                startY: ty,
                alignment: .right
            )
            _ = drawText(
                in: cursor.cg,
                text: "\(sharePct)%",
                font: boldCellFont,
                color: deepBlue,
                x: colX6 + 2,
                width: colW6 - 10,
                startY: ty,
                alignment: .right
            )

            drawHairline(
                in: cursor.cg,
                x: marginX,
                y: rowRect.maxY,
                width: contentWidth,
                color: index == displayRows.count - 1 ? lineStrong : lineLight,
                lineWidth: index == displayRows.count - 1 ? 0.75 : 0.45
            )
            cursor.y = rowRect.maxY
        }
    }

    private static func measureFoodAggregateRowHeight(
        _ item: FoodAggregate,
        colW1: CGFloat,
        colW2: CGFloat,
        nameFont: UIFont,
        cellFont: UIFont
    ) -> CGFloat {
        let typeLabel = "\(item.category.label) · \(item.mode.badgeLabel)"
        let h1 = measureTextHeight(item.foodName, font: nameFont, width: colW1 - 12, lineSpacing: 1.4)
        let h2 = measureTextHeight(typeLabel, font: cellFont, width: colW2 - 8, lineSpacing: 1.4)
        return Swift.max(21, Swift.max(h1, h2) + 9)
    }

    // MARK: - Block 3: Daily Meal-by-Meal Details

    private static func drawDailyTimelineSection(
        pet: PetProfile,
        dailyGroups: [DailyGroup],
        metrics: PeriodMetrics,
        options: FeedingPDFExportOptions,
        cursor: PDFPageCursor
    ) {
        if dailyGroups.isEmpty {
            cursor.ensureSpace(56)
            cursor.y = drawSectionHeading(
                in: cursor.cg,
                title: "每日分餐明细",
                subtitle: nil,
                startY: cursor.y
            )
            cursor.y = drawText(
                in: cursor.cg,
                text: "所选时间范围内暂无喂食记录。",
                font: .systemFont(ofSize: 10),
                color: inkMuted,
                x: marginX,
                width: contentWidth,
                startY: cursor.y
            )
            return
        }

        let orderText = options.sortDescending ? "最近日期在前" : "按时间正序"
        cursor.ensureSpace(92)
        cursor.y = drawSectionHeading(
            in: cursor.cg,
            title: "每日分餐明细",
            subtitle: "共 \(dailyGroups.count) 天 · \(metrics.entryCount) 笔（\(orderText)）",
            startY: cursor.y
        )

        for group in dailyGroups {
            drawDayCard(pet: pet, group: group, cursor: cursor)
            cursor.y += 10
        }
    }

    private static func drawDayCard(
        pet: PetProfile,
        group: DailyGroup,
        cursor: PDFPageCursor
    ) {
        let target = Swift.max(1.0, pet.dailyTargetKcal)
        let summary = group.summary
        let entries = summary.entries
        guard !entries.isEmpty else { return }

        let dayTitle = group.date.map { dayBannerFormatter.string(from: $0) } ?? group.dayKey
        let ratio = summary.totalKcal / target
        let pct = Int((ratio * 100.0).rounded())

        let statusText: String
        let statusColor: UIColor
        let statusFill: UIColor
        if ratio >= 0.90 && ratio <= 1.10 {
            statusText = "达标 \(pct)%"
            statusColor = mintGreen
            statusFill = softGreenFill
        } else if ratio > 1.10 {
            statusText = "偏高 \(pct)%"
            statusColor = amberAccent
            statusFill = softAmberFill
        } else {
            statusText = "偏低 \(pct)%"
            statusColor = deepBlue
            statusFill = badgeBlueFill
        }

        let dayTitleFont = UIFont.systemFont(ofSize: 10.2, weight: .bold)
        let kcalFont = UIFont.monospacedDigitSystemFont(ofSize: 9.2, weight: .bold)
        let badgeFont = UIFont.systemFont(ofSize: 7.6, weight: .bold)
        let macroLineFont = UIFont.monospacedDigitSystemFont(ofSize: 8.1, weight: .regular)

        let kcalText = "\(Int(summary.totalKcal.rounded())) / \(Int(target.rounded())) kcal"
        let macroLeft = "总重 \(PetFeedingStore.formatGrams(summary.totalGrams))g · 蛋白 \(PetFeedingStore.formatDecimal(summary.proteinG))g · 脂肪 \(PetFeedingStore.formatDecimal(summary.fatG))g · 碳水 \(PetFeedingStore.formatDecimal(summary.carbG))g"
        let macroRight = "\(entries.count) 笔 · 配方\(summary.ratioSharePct)% / 原料\(summary.singleSharePct)%"

        let innerX = marginX + 13
        let innerW = contentWidth - 23
        let badgeW = measureSingleLineSize(statusText, font: badgeFont).width + 12
        let dayBannerH: CGFloat = 41

        let hasNotes = entries.contains { !$0.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        let colW1: CGFloat = hasNotes ? 50 : 54
        let colW2: CGFloat = hasNotes ? 154 : 216
        let colW3: CGFloat = hasNotes ? 54 : 60
        let colW4: CGFloat = hasNotes ? 62 : 68
        let colW5: CGFloat = hasNotes ? 112 : (contentWidth - (54 + 216 + 60 + 68)) // 125.2
        let colW6: CGFloat = hasNotes ? (contentWidth - (50 + 154 + 54 + 62 + 112)) : 0 // 91.2

        let colX1 = marginX
        let colX2 = colX1 + colW1
        let colX3 = colX2 + colW2
        let colX4 = colX3 + colW3
        let colX5 = colX4 + colW4
        let colX6 = colX5 + colW5

        let tableHeaderH: CGFloat = 19
        let headerFont = UIFont.systemFont(ofSize: 7.9, weight: .bold)
        let slotFont = UIFont.systemFont(ofSize: 8.2, weight: .semibold)
        let foodFont = UIFont.systemFont(ofSize: 8.6, weight: .medium)
        let cellFont = UIFont.monospacedDigitSystemFont(ofSize: 8.3, weight: .regular)
        let boldCellFont = UIFont.monospacedDigitSystemFont(ofSize: 8.4, weight: .semibold)
        let noteFont = UIFont.systemFont(ofSize: 8.0, weight: .regular)

        let firstRowH = measureMealRowHeight(
            entries[0],
            colW2: colW2,
            colW6: colW6,
            hasNotes: hasNotes,
            foodFont: foodFont,
            noteFont: noteFont
        )

        // 保证日头 + 表头 + 第一行不分离跨页
        cursor.ensureSpace(dayBannerH + 3 + tableHeaderH + firstRowH)

        let bannerRect = CGRect(x: marginX, y: cursor.y, width: contentWidth, height: dayBannerH)
        drawAccentCard(
            in: cursor.cg,
            rect: bannerRect,
            cornerRadius: 6,
            fillColor: slateHeaderFill,
            borderColor: lineLight,
            borderWidth: 0.7,
            accentColor: statusColor,
            accentEdge: .left(3.5)
        )

        let row1Y = cursor.y + 7
        _ = drawText(
            in: cursor.cg,
            text: dayTitle,
            font: dayTitleFont,
            color: inkDark,
            x: innerX,
            width: innerW - badgeW - 115,
            startY: row1Y,
            lineSpacing: 1.2
        )

        let badgeRect = CGRect(
            x: marginX + contentWidth - 10 - badgeW,
            y: row1Y - 1,
            width: badgeW,
            height: 15
        )
        drawPillBadge(
            in: cursor.cg,
            rect: badgeRect,
            text: statusText,
            font: badgeFont,
            textColor: statusColor,
            fillColor: statusFill
        )

        _ = drawText(
            in: cursor.cg,
            text: kcalText,
            font: kcalFont,
            color: inkDark,
            x: badgeRect.minX - 112,
            width: 106,
            startY: row1Y + 0.5,
            lineSpacing: 1.2,
            alignment: .right
        )

        let row2Y = cursor.y + 23.5
        let macroRightW: CGFloat = 148
        _ = drawText(
            in: cursor.cg,
            text: macroLeft,
            font: macroLineFont,
            color: inkSecondary,
            x: innerX,
            width: innerW - macroRightW - 6,
            startY: row2Y,
            lineSpacing: 1.2
        )
        _ = drawText(
            in: cursor.cg,
            text: macroRight,
            font: macroLineFont,
            color: inkMuted,
            x: marginX + contentWidth - 10 - macroRightW,
            width: macroRightW,
            startY: row2Y,
            lineSpacing: 1.2,
            alignment: .right
        )

        cursor.y = bannerRect.maxY + 3

        func drawMealTableHeader(at y: CGFloat, isContinuation: Bool) -> CGFloat {
            var currentY = y
            if isContinuation {
                currentY = drawText(
                    in: cursor.cg,
                    text: "\(dayTitle)（续）",
                    font: UIFont.systemFont(ofSize: 8.5, weight: .semibold),
                    color: inkMuted,
                    x: marginX + 2,
                    width: contentWidth - 4,
                    startY: currentY,
                    lineSpacing: 1.2
                )
                currentY += 3
            }

            let rect = drawTableHeaderBackground(
                in: cursor.cg,
                x: marginX,
                y: currentY,
                width: contentWidth,
                height: tableHeaderH,
                cornerRadius: 4
            )
            let ty = currentY + 4
            _ = drawText(in: cursor.cg, text: "餐次", font: headerFont, color: inkSecondary, x: colX1 + 7, width: colW1 - 10, startY: ty)
            _ = drawText(in: cursor.cg, text: "进食项目", font: headerFont, color: inkSecondary, x: colX2 + 4, width: colW2 - 8, startY: ty)
            _ = drawText(in: cursor.cg, text: "食量", font: headerFont, color: inkSecondary, x: colX3 + 2, width: colW3 - 6, startY: ty, alignment: .right)
            _ = drawText(in: cursor.cg, text: "热量", font: headerFont, color: inkSecondary, x: colX4 + 2, width: colW4 - 6, startY: ty, alignment: .right)
            _ = drawText(in: cursor.cg, text: "蛋 / 脂 / 碳 (g)", font: headerFont, color: inkSecondary, x: colX5 + 2, width: colW5 - 10, startY: ty, alignment: .right)
            if hasNotes {
                _ = drawText(in: cursor.cg, text: "备注", font: headerFont, color: inkSecondary, x: colX6 + 4, width: colW6 - 10, startY: ty)
            }
            return rect.maxY
        }

        cursor.y = drawMealTableHeader(at: cursor.y, isContinuation: false)

        for (index, entry) in entries.enumerated() {
            let rowH = measureMealRowHeight(
                entry,
                colW2: colW2,
                colW6: colW6,
                hasNotes: hasNotes,
                foodFont: foodFont,
                noteFont: noteFont
            )
            if cursor.ensureSpace(rowH) {
                cursor.y = drawMealTableHeader(at: cursor.y, isContinuation: true)
            }

            let rowRect = CGRect(x: marginX, y: cursor.y, width: contentWidth, height: rowH)
            let bg = index % 2 == 1 ? zebraFill : UIColor.white
            cursor.cg.saveGState()
            bg.setFill()
            UIRectFill(rowRect)
            cursor.cg.restoreGState()

            let ty = cursor.y + 4.5

            cursor.cg.saveGState()
            entry.mealSlot.uiColor.setFill()
            UIBezierPath(ovalIn: CGRect(x: colX1 + 7, y: ty + 2.8, width: 5.5, height: 5.5)).fill()
            cursor.cg.restoreGState()

            _ = drawText(
                in: cursor.cg,
                text: entry.mealSlot.label,
                font: slotFont,
                color: inkBody,
                x: colX1 + 16,
                width: colW1 - 18,
                startY: ty,
                lineSpacing: 1.2
            )
            _ = drawText(
                in: cursor.cg,
                text: entry.foodName,
                font: foodFont,
                color: inkDark,
                x: colX2 + 4,
                width: colW2 - 8,
                startY: ty,
                lineSpacing: 1.4
            )
            _ = drawText(
                in: cursor.cg,
                text: "\(PetFeedingStore.formatGrams(entry.grams))g",
                font: cellFont,
                color: inkBody,
                x: colX3 + 2,
                width: colW3 - 6,
                startY: ty,
                alignment: .right
            )
            _ = drawText(
                in: cursor.cg,
                text: "\(Int(entry.kcal.rounded())) kcal",
                font: boldCellFont,
                color: deepBlue,
                x: colX4 + 2,
                width: colW4 - 6,
                startY: ty,
                alignment: .right
            )
            let macrosText = "\(PetFeedingStore.formatDecimal(entry.proteinG)) / \(PetFeedingStore.formatDecimal(entry.fatG)) / \(PetFeedingStore.formatDecimal(entry.carbG))"
            _ = drawText(
                in: cursor.cg,
                text: macrosText,
                font: cellFont,
                color: inkSecondary,
                x: colX5 + 2,
                width: colW5 - 10,
                startY: ty,
                alignment: .right
            )
            if hasNotes {
                let noteText = entry.note.trimmingCharacters(in: .whitespacesAndNewlines)
                _ = drawText(
                    in: cursor.cg,
                    text: noteText.isEmpty ? "—" : noteText,
                    font: noteFont,
                    color: noteText.isEmpty ? inkMuted : inkSecondary,
                    x: colX6 + 4,
                    width: colW6 - 10,
                    startY: ty,
                    lineSpacing: 1.4
                )
            }

            drawHairline(
                in: cursor.cg,
                x: marginX,
                y: rowRect.maxY,
                width: contentWidth,
                color: index == entries.count - 1 ? lineStrong : lineLight,
                lineWidth: index == entries.count - 1 ? 0.75 : 0.45
            )
            cursor.y = rowRect.maxY
        }
    }

    private static func measureMealRowHeight(
        _ entry: FeedingLogEntry,
        colW2: CGFloat,
        colW6: CGFloat,
        hasNotes: Bool,
        foodFont: UIFont,
        noteFont: UIFont
    ) -> CGFloat {
        let h2 = measureTextHeight(entry.foodName, font: foodFont, width: colW2 - 8, lineSpacing: 1.4)
        let h6: CGFloat
        if hasNotes {
            let noteText = entry.note.trimmingCharacters(in: .whitespacesAndNewlines)
            h6 = measureTextHeight(noteText.isEmpty ? "—" : noteText, font: noteFont, width: colW6 - 10, lineSpacing: 1.4)
        } else {
            h6 = 0
        }
        return Swift.max(20, Swift.max(h2, h6) + 9)
    }

    // MARK: - Running Header & Footer

    private static func drawRunningHeader(in cg: CGContext, petName: String) {
        let headerY: CGFloat = 18
        _ = drawText(
            in: cg,
            text: "\(petName) · 宠物喂食记录报告（续）",
            font: .systemFont(ofSize: 8, weight: .medium),
            color: inkMuted,
            x: marginX,
            width: contentWidth,
            startY: headerY,
            lineSpacing: 1.2,
            alignment: .right
        )
        drawHairline(
            in: cg,
            x: marginX,
            y: 31,
            width: contentWidth,
            color: lineLight,
            lineWidth: 0.5
        )
    }

    private static func drawRunningFooter(
        in cg: CGContext,
        pageNumber: Int,
        totalPages: Int?,
        petName: String
    ) {
        let footerY = pageHeight - 28
        drawHairline(
            in: cg,
            x: marginX,
            y: footerY - 7,
            width: contentWidth,
            color: lineLight,
            lineWidth: 0.6
        )

        _ = drawText(
            in: cg,
            text: "\(petName) · 宠物喂食记录报告（随手备忘本地生成）",
            font: .systemFont(ofSize: 8),
            color: inkMuted,
            x: marginX,
            width: contentWidth - 80,
            startY: footerY,
            lineSpacing: 1.2
        )

        let pageLabel = totalPages.map { "第 \(pageNumber) / \($0) 页" } ?? "第 \(pageNumber) 页"
        _ = drawText(
            in: cg,
            text: pageLabel,
            font: .monospacedDigitSystemFont(ofSize: 8, weight: .medium),
            color: inkMuted,
            x: marginX + contentWidth - 80,
            width: 80,
            startY: footerY,
            lineSpacing: 1.2,
            alignment: .right
        )
    }

    // MARK: - Drawing Primitives

    private static func drawSectionHeading(
        in cg: CGContext,
        title: String,
        subtitle: String?,
        startY: CGFloat
    ) -> CGFloat {
        let titleFont = UIFont.systemFont(ofSize: 11.5, weight: .bold)
        let subFont = UIFont.systemFont(ofSize: 8.3, weight: .regular)

        cg.saveGState()
        brandBlue.setFill()
        UIBezierPath(roundedRect: CGRect(x: marginX, y: startY + 1.5, width: 3, height: 13), cornerRadius: 1.5).fill()
        cg.restoreGState()

        let subW: CGFloat = subtitle == nil ? 0 : 210
        let bottomY = drawText(
            in: cg,
            text: title,
            font: titleFont,
            color: inkDark,
            x: marginX + 9,
            width: contentWidth - 9 - subW,
            startY: startY,
            lineSpacing: 1.3
        )

        if let subtitle, !subtitle.isEmpty {
            _ = drawText(
                in: cg,
                text: subtitle,
                font: subFont,
                color: inkMuted,
                x: marginX + contentWidth - subW,
                width: subW,
                startY: startY + 2.5,
                lineSpacing: 1.2,
                alignment: .right
            )
        }

        drawHairline(
            in: cg,
            x: marginX,
            y: bottomY + 4,
            width: contentWidth,
            color: softBlueBorder,
            lineWidth: 0.8
        )
        return bottomY + 10
    }

    private enum CardAccentEdge {
        case left(CGFloat)
        case top(CGFloat)
    }

    private static func drawAccentCard(
        in cg: CGContext,
        rect: CGRect,
        cornerRadius: CGFloat,
        fillColor: UIColor,
        borderColor: UIColor?,
        borderWidth: CGFloat,
        accentColor: UIColor,
        accentEdge: CardAccentEdge
    ) {
        let path = UIBezierPath(roundedRect: rect, cornerRadius: cornerRadius)
        cg.saveGState()
        fillColor.setFill()
        path.fill()
        path.addClip()
        accentColor.setFill()
        switch accentEdge {
        case .left(let width):
            UIRectFill(CGRect(x: rect.minX, y: rect.minY, width: width, height: rect.height))
        case .top(let height):
            UIRectFill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: height))
        }
        cg.restoreGState()

        if let borderColor, borderWidth > 0 {
            cg.saveGState()
            borderColor.setStroke()
            path.lineWidth = borderWidth
            path.stroke()
            cg.restoreGState()
        }
    }

    private static func drawPillBadge(
        in cg: CGContext,
        rect: CGRect,
        text: String,
        font: UIFont,
        textColor: UIColor,
        fillColor: UIColor
    ) {
        cg.saveGState()
        fillColor.setFill()
        UIBezierPath(roundedRect: rect, cornerRadius: rect.height / 2).fill()
        cg.restoreGState()

        let attr = makeAttributedString(
            text: text,
            font: font,
            color: textColor,
            lineSpacing: 1.0,
            alignment: .center
        )
        let measured = attr.boundingRect(
            with: CGSize(width: rect.width, height: rect.height),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        let drawY = rect.minY + Swift.max(0, (rect.height - measured.height) / 2)
        attr.draw(
            with: CGRect(x: rect.minX, y: drawY, width: rect.width, height: rect.height),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
    }

    private static func drawTableHeaderBackground(
        in cg: CGContext,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        cornerRadius: CGFloat
    ) -> CGRect {
        let rect = CGRect(x: x, y: y, width: width, height: height)
        cg.saveGState()
        slateHeaderFill.setFill()
        UIBezierPath(
            roundedRect: rect,
            byRoundingCorners: [.topLeft, .topRight],
            cornerRadii: CGSize(width: cornerRadius, height: cornerRadius)
        ).fill()
        cg.restoreGState()
        drawHairline(in: cg, x: x, y: rect.maxY, width: width, color: lineStrong, lineWidth: 0.75)
        return rect
    }

    private static func drawHairline(
        in cg: CGContext,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        color: UIColor,
        lineWidth: CGFloat
    ) {
        cg.saveGState()
        cg.setStrokeColor(color.cgColor)
        cg.setLineWidth(lineWidth)
        cg.move(to: CGPoint(x: x, y: y))
        cg.addLine(to: CGPoint(x: x + width, y: y))
        cg.strokePath()
        cg.restoreGState()
    }

    // MARK: - Text Measurement & Drawing

    private static func makeAttributedString(
        text: String,
        font: UIFont,
        color: UIColor,
        lineSpacing: CGFloat,
        alignment: NSTextAlignment = .left
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.alignment = alignment
        return NSAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: paragraph
            ]
        )
    }

    private static func measureSingleLineSize(_ text: String, font: UIFont) -> CGSize {
        let attr = NSAttributedString(string: text, attributes: [.font: font])
        let size = attr.size()
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }

    private static func measureTextHeight(
        _ text: String,
        font: UIFont,
        width: CGFloat,
        lineSpacing: CGFloat = 1.6
    ) -> CGFloat {
        let attr = makeAttributedString(text: text, font: font, color: inkDark, lineSpacing: lineSpacing)
        let safeWidth = Swift.max(10, width)
        let rect = attr.boundingRect(
            with: CGSize(width: safeWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        return ceil(rect.height)
    }

    @discardableResult
    private static func drawText(
        in cg: CGContext,
        text: String,
        font: UIFont,
        color: UIColor,
        x: CGFloat,
        width: CGFloat,
        startY: CGFloat,
        lineSpacing: CGFloat = 1.6,
        alignment: NSTextAlignment = .left
    ) -> CGFloat {
        let attr = makeAttributedString(
            text: text,
            font: font,
            color: color,
            lineSpacing: lineSpacing,
            alignment: alignment
        )
        let safeWidth = Swift.max(10, width)
        let h = ceil(
            attr.boundingRect(
                with: CGSize(width: safeWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            ).height
        )
        let drawRect = CGRect(x: x, y: startY, width: safeWidth, height: h + 2)
        attr.draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        return startY + h
    }
}

private extension MealSlot {
    var uiColor: UIColor {
        switch self {
        case .breakfast: return UIColor(red: 0.722, green: 0.510, blue: 0.188, alpha: 1) // #B88230
        case .lunch: return UIColor(red: 0.145, green: 0.541, blue: 0.455, alpha: 1)     // #258A74
        case .dinner: return UIColor(red: 0.145, green: 0.388, blue: 0.651, alpha: 1)    // #2563A6
        case .snack: return UIColor(red: 0.141, green: 0.510, blue: 0.600, alpha: 1)     // #248299
        }
    }
}

/// 分宠导出喂食记录 PDF 视图（支持单宠 / 全部宠物逐只独立成档、默认全量时间、手选起止日期）
struct FeedingReportExportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PetFeedingStore
    let initialPetID: UUID?
    var initialTimeRangeMode: FeedingPDFTimeRangeMode = .all
    var initialStartDate: Date? = nil
    var initialEndDate: Date? = nil

    private struct RenderSignature: Equatable {
        let scope: FeedingPDFExportScope
        let petID: UUID?
        let timeRangeMode: FeedingPDFTimeRangeMode
        let startKey: String?
        let endKey: String?
        let sortDescending: Bool
        let skipEmptyPetsInBatch: Bool
    }

    @State private var scope: FeedingPDFExportScope = .singlePet
    @State private var selectedPetID: UUID = UUID()
    @State private var options = FeedingPDFExportOptions()
    @State private var hasEditedCustomDates = false
    @State private var didInitialize = false
    @State private var lastRenderSignature: RenderSignature?

    // Single pet export state
    @State private var singleOutput: FeedingPDFGenerationOutput?
    @State private var singleShareURL: URL?
    @State private var pdfRevision: Int = 0
    /// 延迟触发的 PDF 重新生成；选项连续变化时取消上一次
    @State private var renderTask: Task<Void, Never>?
    @State private var showingSingleFileExporter = false
    @State private var showingSingleFullPreview = false

    // Batch export state
    @State private var batchBundles: [FeedingPetPDFBundle] = []
    @State private var previewingBundle: FeedingPetPDFBundle?
    @State private var showingBatchFilesExporter = false

    @State private var statusMessage: String?
    @State private var statusIsError = false

    private var selectedPet: PetProfile? {
        store.pets.first(where: { $0.id == selectedPetID }) ?? store.activePet ?? store.pets.first
    }

    private var singleFilename: String {
        guard let pet = selectedPet else { return "喂食记录" }
        return FeedingSummaryPDFExporter.defaultFilename(for: pet, options: options)
    }

    private var singleFormattedFileSize: String {
        guard let count = singleOutput?.data.count else { return "" }
        return ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }

    private var skippedBatchPets: [PetProfile] {
        guard options.skipEmptyPetsInBatch else { return [] }
        let includedIDs = Set(batchBundles.map(\.pet.id))
        return store.pets.filter { !includedIDs.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.pets.isEmpty {
                    ContentUnavailableView {
                        Label("还没有添加宠物", systemImage: "pawprint")
                    } description: {
                        Text("先添加宠物并记录每日进食后，即可按宠物导出 A4 喂食报告 PDF。")
                    }
                } else {
                    exportForm
                }
            }
            .navigationTitle("导出喂食报告 PDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                initializeIfNeeded()
            }
            .onDisappear {
                renderTask?.cancel()
            }
            .onChange(of: scope) { _, _ in
                if !hasEditedCustomDates {
                    syncDefaultCustomDatesForCurrentScope()
                }
                scheduleRegeneration()
            }
            .onChange(of: selectedPetID) { _, _ in
                if !hasEditedCustomDates {
                    syncDefaultCustomDatesForCurrentScope()
                }
                scheduleRegeneration()
            }
            .onChange(of: options.timeRangeMode) { _, _ in
                scheduleRegeneration()
            }
            .onChange(of: options.startDate) { _, newStart in
                let normalizedStart = Calendar.current.startOfDay(for: newStart)
                let normalizedEnd = Calendar.current.startOfDay(for: options.endDate)
                if normalizedStart > normalizedEnd {
                    options.endDate = normalizedStart
                }
                guard options.timeRangeMode == .custom else { return }
                scheduleRegeneration()
            }
            .onChange(of: options.endDate) { _, newEnd in
                let normalizedStart = Calendar.current.startOfDay(for: options.startDate)
                let normalizedEnd = Calendar.current.startOfDay(for: newEnd)
                if normalizedEnd < normalizedStart {
                    options.startDate = normalizedEnd
                }
                guard options.timeRangeMode == .custom else { return }
                scheduleRegeneration()
            }
            .onChange(of: options.sortDescending) { _, _ in
                scheduleRegeneration()
            }
            .onChange(of: options.skipEmptyPetsInBatch) { _, _ in
                scheduleRegeneration()
            }
            .onChange(of: store.logs.count) { _, _ in
                lastRenderSignature = nil
                scheduleRegeneration()
            }
            .sheet(isPresented: $showingSingleFullPreview) {
                if let singleShareURL, let pet = selectedPet {
                    AttachmentPreviewGallerySheet(
                        title: "\(pet.name) · 喂食报告 PDF",
                        images: [],
                        pdfURL: singleShareURL
                    )
                }
            }
            .sheet(item: $previewingBundle) { bundle in
                AttachmentPreviewGallerySheet(
                    title: "\(bundle.pet.name) · 喂食报告 PDF",
                    images: [],
                    pdfURL: bundle.shareURL
                )
            }
            .fileExporter(
                isPresented: $showingSingleFileExporter,
                document: singleOutput.map { FeedingPDFDocument(data: $0.data, preferredFilename: singleFilename) },
                contentType: .pdf,
                defaultFilename: singleFilename
            ) { result in
                switch result {
                case .success:
                    statusMessage = "已保存「\(singleFilename).pdf」到「文件」App"
                    statusIsError = false
                case .failure(let error):
                    if (error as? CocoaError)?.code == .userCancelled {
                        return
                    }
                    statusMessage = "保存失败：\(error.localizedDescription)"
                    statusIsError = true
                }
            }
            .sheet(isPresented: $showingBatchFilesExporter) {
                DocumentExportPicker(urls: batchBundles.map(\.shareURL)) { result in
                    switch result {
                    case .saved(let urls):
                        statusMessage = "已保存 \(urls.count) 份独立喂食报告 PDF 到「文件」App"
                        statusIsError = false
                    case .cancelled:
                        break
                    }
                }
            }
        }
    }

    // MARK: - Form Sections

    private var exportForm: some View {
        Form {
            Section {
                Picker("导出范围", selection: $scope) {
                    ForEach(FeedingPDFExportScope.allCases) { item in
                        Text(item.label).tag(item)
                    }
                }
                .pickerStyle(.segmented)

                if scope == .singlePet {
                    Picker("选择宠物", selection: $selectedPetID) {
                        ForEach(store.pets) { pet in
                            Text("\(pet.species.emoji) \(pet.name)").tag(pet.id)
                        }
                    }
                } else {
                    Toggle("跳过所选区间内无记录的宠物", isOn: $options.skipEmptyPetsInBatch)
                    Text("将分别为每只宠物生成各自独立的 A4 PDF 文件，方便分宠发送或归档。")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                SheetStepHeader(step: 1, title: "选择范围与选项", subtitle: "范围、区间与排序")
            }
            .listRowBackground(AppTheme.cardBackground)

            Section {
                Picker("时间范围", selection: $options.timeRangeMode) {
                    ForEach(FeedingPDFTimeRangeMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                if options.timeRangeMode == .all {
                    HStack {
                        Text("包含区间")
                        Spacer()
                        Text(allTimeBoundsSummary)
                            .appFont(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(FeedingPDFQuickPreset.allCases) { preset in
                                Button(preset.label) {
                                    applyQuickPreset(preset)
                                }
                                .buttonStyle(AppTintedCapsuleButtonStyle())
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    DatePicker(
                        "开始日期",
                        selection: Binding(
                            get: { options.startDate },
                            set: { newVal in
                                hasEditedCustomDates = true
                                options.startDate = Calendar.current.startOfDay(for: newVal)
                            }
                        ),
                        displayedComponents: .date
                    )

                    DatePicker(
                        "结束日期",
                        selection: Binding(
                            get: { options.endDate },
                            set: { newVal in
                                hasEditedCustomDates = true
                                options.endDate = Calendar.current.startOfDay(for: newVal)
                            }
                        ),
                        displayedComponents: .date
                    )
                }

                Picker("明细排序", selection: $options.sortDescending) {
                    Text("最近日期在前").tag(true)
                    Text("按时间正序").tag(false)
                }
            } header: {
                Text("时间区间与排序")
            } footer: {
                if options.timeRangeMode == .all {
                    Text("默认导出全部历史喂食记录；如需筛选阶段，可切换为「手选时间区间」。")
                } else {
                    Text("起止日期均包含当天（按记录所属日期筛选，支持跨日补录）。")
                }
            }
            .listRowBackground(AppTheme.cardBackground)

            if scope == .singlePet {
                singlePetPreviewSection
            } else {
                batchPetsSection
            }

            if let statusMessage {
                Section {
                    SheetResultBanner(message: statusMessage, isError: statusIsError)
                        .sheetCardRow()
                } header: {
                    Text("结果反馈")
                }
                .listRowBackground(AppTheme.cardBackground)
            }
        }
        .appFormSurface()
        .contentMargins(.bottom, 24, for: .scrollContent)
    }

    @ViewBuilder
    private var singlePetPreviewSection: some View {
        if let pet = selectedPet, let output = singleOutput, let shareURL = singleShareURL {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("共 \(output.pageCount) 页 · A4 喂食报告", systemImage: "doc.richtext")
                            .appFont(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.brand)
                        Spacer()
                        if !singleFormattedFileSize.isEmpty {
                            Text(singleFormattedFileSize)
                                .appFont(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    Text("\(pet.species.emoji) \(pet.name)：\(output.dayCount) 天有记录 · \(output.entryCount) 笔 · 累计 \(Int(output.totalKcal.rounded())) kcal")
                        .appFont(.caption.monospacedDigit())
                        .foregroundStyle(output.entryCount == 0 ? AppTheme.warning : Color.secondary)

                    PDFKitRepresentableView(url: shareURL)
                        .id(pdfRevision)
                        .frame(height: 360)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(Color(uiColor: .separator).opacity(0.4), lineWidth: 0.8)
                        )

                    Text("可上下滑动预览各页，或点击下方「全屏预览」双指缩放细节")
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)

                Button {
                    showingSingleFullPreview = true
                } label: {
                    Label("全屏预览喂食 PDF（共 \(output.pageCount) 页）", systemImage: "arrow.up.left.and.arrow.down.right")
                }

                ShareLink(item: shareURL) {
                    Label("发送 PDF（微信 / 隔空投送）", systemImage: "square.and.arrow.up")
                }

                Button {
                    showingSingleFileExporter = true
                } label: {
                    Label("保存到「文件」App", systemImage: "folder.badge.plus")
                }
            } header: {
                SheetStepHeader(step: 2, title: "预览与导出", subtitle: "确认预览后保存或发送")
            }
            .listRowBackground(AppTheme.cardBackground)
        }
    }

    @ViewBuilder
    private var batchPetsSection: some View {
        Section {
            if batchBundles.isEmpty {
                Label("所选时间范围内，全部宠物均暂无喂食记录。", systemImage: "tray")
                    .appFont(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(batchBundles) { bundle in
                    HStack(spacing: 10) {
                        Button {
                            previewingBundle = bundle
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text("\(bundle.pet.species.emoji) \(bundle.pet.name)")
                                        .appFont(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("\(bundle.pageCount) 页 · \(bundle.formattedFileSize)")
                                        .appFont(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(AppTheme.innerFill, in: Capsule())
                                }
                                Text("\(bundle.dayCount) 天 · \(bundle.entryCount) 笔 · 累计 \(Int(bundle.totalKcal.rounded())) kcal")
                                    .appFont(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Text("\(bundle.fileBaseName).pdf")
                                    .appFont(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        ShareLink(item: bundle.shareURL) {
                            Image(systemName: "square.and.arrow.up")
                                .appFont(.subheadline)
                                .padding(6)
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 2)
                }

                if !skippedBatchPets.isEmpty {
                    let names = skippedBatchPets.map { "\($0.species.emoji)\($0.name)" }.joined(separator: "、")
                    Text("已跳过无记录宠物：\(names)")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                }

                ShareLink(items: batchBundles.map(\.shareURL)) {
                    Label("批量发送全部 PDF（\(batchBundles.count) 份独立文件）", systemImage: "square.and.arrow.up.on.square")
                }

                Button {
                    showingBatchFilesExporter = true
                } label: {
                    Label("全部保存到「文件」App（\(batchBundles.count) 份独立文件）", systemImage: "folder.badge.plus")
                }
            }
        } header: {
            Text("分宠导出文件列表（\(batchBundles.count) 份）")
        } footer: {
            Text("点击任意宠物行可全屏预览其 PDF；也可点右侧分享按钮单独转发某一只，或使用下方按钮一次性批量导出多份独立 PDF。")
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    // MARK: - Helpers

    private var allTimeBoundsSummary: String {
        let targetID: UUID? = scope == .singlePet ? selectedPet?.id : nil
        guard let bounds = store.feedingDateBounds(for: targetID) else {
            return "暂无喂食记录"
        }
        let startKey = PetFeedingStore.dayKey(for: bounds.earliest)
        let endKey = PetFeedingStore.dayKey(for: bounds.latest)
        return startKey == endKey ? startKey : "\(startKey) 至 \(endKey)"
    }

    private func initializeIfNeeded() {
        guard !didInitialize else { return }
        didInitialize = true
        if let initialPetID, store.pets.contains(where: { $0.id == initialPetID }) {
            selectedPetID = initialPetID
        } else if let activeID = store.activePet?.id {
            selectedPetID = activeID
        } else if let firstID = store.pets.first?.id {
            selectedPetID = firstID
        }
        options.timeRangeMode = initialTimeRangeMode
        if let initialStartDate, let initialEndDate {
            let s = Calendar.current.startOfDay(for: initialStartDate)
            let e = Calendar.current.startOfDay(for: initialEndDate)
            options.startDate = Swift.min(s, e)
            options.endDate = Swift.max(s, e)
            hasEditedCustomDates = true
        } else {
            syncDefaultCustomDatesForCurrentScope()
        }
        regeneratePDFs()
    }

    private func syncDefaultCustomDatesForCurrentScope() {
        let targetID: UUID? = scope == .singlePet ? selectedPet?.id : nil
        let today = Calendar.current.startOfDay(for: Date())
        if let bounds = store.feedingDateBounds(for: targetID) {
            options.startDate = bounds.earliest
            options.endDate = Swift.max(bounds.latest, today)
        } else {
            options.startDate = Calendar.current.date(byAdding: .day, value: -29, to: today) ?? today
            options.endDate = today
        }
    }

    private func applyQuickPreset(_ preset: FeedingPDFQuickPreset) {
        hasEditedCustomDates = true
        let range = preset.dateRange()
        options.startDate = range.start
        options.endDate = range.end
    }

    /// 选项一变就整篇重画两遍，拖动日期时会每一下都重画并卡住界面。
    /// 改为延迟 250 毫秒再生成，期间选项再变就取消上一次
    private func scheduleRegeneration() {
        statusMessage = nil
        renderTask?.cancel()
        renderTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            regeneratePDFs()
        }
    }

    private func regeneratePDFs() {
        guard !store.pets.isEmpty else {
            lastRenderSignature = nil
            singleOutput = nil
            singleShareURL = nil
            batchBundles = []
            return
        }

        let signature = RenderSignature(
            scope: scope,
            petID: scope == .singlePet ? selectedPet?.id : nil,
            timeRangeMode: options.timeRangeMode,
            startKey: options.normalizedStartKey,
            endKey: options.normalizedEndKey,
            sortDescending: options.sortDescending,
            skipEmptyPetsInBatch: options.skipEmptyPetsInBatch
        )
        guard signature != lastRenderSignature else { return }
        lastRenderSignature = signature

        switch scope {
        case .singlePet:
            guard let pet = selectedPet else {
                singleOutput = nil
                singleShareURL = nil
                return
            }
            let output = FeedingSummaryPDFExporter.generatePDF(pet: pet, store: store, options: options)
            let baseName = FeedingSummaryPDFExporter.defaultFilename(for: pet, options: options)
            singleOutput = output
            singleShareURL = FeedingSummaryPDFExporter.makeTemporaryPDFURL(
                fileBaseName: baseName,
                data: output.data,
                clearDirectory: true
            )
            batchBundles = []
            pdfRevision += 1

        case .allPetsSeparately:
            singleOutput = nil
            singleShareURL = nil
            batchBundles = FeedingSummaryPDFExporter.generateBatchBundles(store: store, options: options)
        }
    }
}
