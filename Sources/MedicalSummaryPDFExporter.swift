import PDFKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum MedicalPDFTimeRange: String, CaseIterable, Identifiable {
    case all
    case lastYear
    case last90Days
    case last30Days

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "全部病史"
        case .lastYear: return "近 1 年"
        case .last90Days: return "近 3 个月"
        case .last30Days: return "近 30 天"
        }
    }

    var cutoffDate: Date? {
        let cal = Calendar.current
        let now = Date()
        switch self {
        case .all: return nil
        case .lastYear: return cal.date(byAdding: .year, value: -1, to: now)
        case .last90Days: return cal.date(byAdding: .day, value: -90, to: now)
        case .last30Days: return cal.date(byAdding: .day, value: -30, to: now)
        }
    }
}

struct MedicalPDFExportOptions: Equatable {
    var timeRange: MedicalPDFTimeRange = .all
    var includeNormalLabItems: Bool = false
    var includeClinicalHints: Bool = false
}

struct MedicalPDFDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.pdf] }

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// 本地生成供宠物医生阅览的 A4 病历摘要 PDF（纯 UIKit UIGraphicsPDFRenderer 双遍精确排版，无第三方依赖）
enum MedicalSummaryPDFExporter {

    private static let pageWidth: CGFloat = 595.2   // A4 72dpi
    private static let pageHeight: CGFloat = 841.8
    private static let marginX: CGFloat = 36
    private static let topMargin: CGFloat = 40
    private static let bottomMargin: CGFloat = 48
    private static var contentWidth: CGFloat { pageWidth - marginX * 2 } // 523.2

    // UI 4.0 清屿宠记冷调色板（与 AppTheme / FeedingSummaryPDFExporter 保持一致）
    private static let brandBlue = UIColor(red: 0.145, green: 0.388, blue: 0.651, alpha: 1)      // #2563A6
    private static let softBlueFill = UIColor(red: 0.933, green: 0.957, blue: 0.980, alpha: 1)   // #EEF4FA
    private static let softBlueBorder = UIColor(red: 0.765, green: 0.839, blue: 0.918, alpha: 1) // #C3D6EA
    private static let badgeBlueFill = UIColor(red: 0.863, green: 0.910, blue: 0.961, alpha: 1)  // #DCE8F5

    private static let abnormalRed = UIColor(red: 0.788, green: 0.302, blue: 0.349, alpha: 1)    // #C94D59
    private static let softRedFill = UIColor(red: 0.980, green: 0.933, blue: 0.941, alpha: 1)    // #FAEEF0
    private static let softRedAccent = UIColor(red: 0.788, green: 0.302, blue: 0.349, alpha: 1)  // #C94D59

    private static let amberAccent = UIColor(red: 0.561, green: 0.384, blue: 0.118, alpha: 1)    // #8F621E
    private static let amberStrip = UIColor(red: 0.722, green: 0.510, blue: 0.188, alpha: 1)     // #B88230
    private static let softAmberFill = UIColor(red: 0.984, green: 0.965, blue: 0.925, alpha: 1)  // #FBF6EC
    private static let softAmberBorder = UIColor(red: 0.922, green: 0.843, blue: 0.698, alpha: 1)// #EBD7B2

    private static let normalGreen = UIColor(red: 0.145, green: 0.541, blue: 0.455, alpha: 1)    // #258A74
    private static let softGreenFill = UIColor(red: 0.925, green: 0.965, blue: 0.953, alpha: 1)  // #ECF6F3

    private static let inkDark = UIColor(red: 0.059, green: 0.090, blue: 0.165, alpha: 1)        // #0F172A
    private static let inkBody = UIColor(red: 0.118, green: 0.161, blue: 0.231, alpha: 1)        // #1E293B
    private static let inkSecondary = UIColor(red: 0.278, green: 0.333, blue: 0.412, alpha: 1)   // #475569
    private static let inkMuted = UIColor(red: 0.392, green: 0.455, blue: 0.545, alpha: 1)       // #64748B

    private static let slateHeaderFill = UIColor(red: 0.945, green: 0.961, blue: 0.976, alpha: 1)// #F1F5F9
    private static let zebraFill = UIColor(red: 0.973, green: 0.980, blue: 0.988, alpha: 1)      // #F8FAFC
    private static let lineLight = UIColor(red: 0.886, green: 0.910, blue: 0.941, alpha: 1)      // #E2E8F0
    private static let lineStrong = UIColor(red: 0.796, green: 0.835, blue: 0.882, alpha: 1)     // #CBD5E1

    private final class PDFPageCursor {
        let context: UIGraphicsPDFRendererContext
        let petName: String
        let totalPages: Int?
        var pageNumber: Int = 0
        var y: CGFloat = MedicalSummaryPDFExporter.topMargin

        var cg: CGContext { context.cgContext }

        var remainingHeight: CGFloat {
            MedicalSummaryPDFExporter.pageHeight - MedicalSummaryPDFExporter.bottomMargin - y
        }

        var usablePageHeight: CGFloat {
            MedicalSummaryPDFExporter.pageHeight - MedicalSummaryPDFExporter.topMargin - MedicalSummaryPDFExporter.bottomMargin
        }

        init(context: UIGraphicsPDFRendererContext, petName: String, totalPages: Int?) {
            self.context = context
            self.petName = petName
            self.totalPages = totalPages
        }

        func beginPage() {
            context.beginPage()
            pageNumber += 1
            y = MedicalSummaryPDFExporter.topMargin
            if pageNumber > 1 {
                MedicalSummaryPDFExporter.drawRunningHeader(in: cg, petName: petName)
            }
            MedicalSummaryPDFExporter.drawRunningFooter(
                in: cg,
                pageNumber: pageNumber,
                totalPages: totalPages,
                petName: petName
            )
        }

        @discardableResult
        func ensureSpace(_ requiredHeight: CGFloat) -> Bool {
            if y + requiredHeight > MedicalSummaryPDFExporter.pageHeight - MedicalSummaryPDFExporter.bottomMargin {
                beginPage()
                return true
            }
            return false
        }
    }

    static func generatePDFData(
        pet: PetProfile,
        visits: [MedicalVisit],
        medicalStore: PetMedicalStore,
        options: MedicalPDFExportOptions
    ) -> Data {
        let cutoff = options.timeRange.cutoffDate
        let filteredVisits = visits.filter { visit in
            guard let cutoff else { return true }
            return visit.visitDate >= cutoff
        }
        let standaloneReports = medicalStore.standaloneReports(for: pet.id).filter { report in
            guard let cutoff else { return true }
            return report.reportDate >= cutoff
        }

        // 第一遍计算总页数，第二遍输出带「第 X / Y 页」页脚的最终 PDF
        let firstPass = renderPDF(
            pet: pet,
            filteredVisits: filteredVisits,
            standaloneReports: standaloneReports,
            medicalStore: medicalStore,
            options: options,
            totalPages: nil
        )
        let finalPass = renderPDF(
            pet: pet,
            filteredVisits: filteredVisits,
            standaloneReports: standaloneReports,
            medicalStore: medicalStore,
            options: options,
            totalPages: firstPass.pageCount
        )
        return finalPass.data
    }

    private static func renderPDF(
        pet: PetProfile,
        filteredVisits: [MedicalVisit],
        standaloneReports: [MedicalReport],
        medicalStore: PetMedicalStore,
        options: MedicalPDFExportOptions,
        totalPages: Int?
    ) -> (data: Data, pageCount: Int) {
        let cutoff = options.timeRange.cutoffDate
        let pageRect = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: "\(pet.name) 宠物病历摘要",
            kCGPDFContextAuthor as String: "随手备忘 MouseMemo"
        ]
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect, format: format)

        var renderedPages = 0
        let data = renderer.pdfData { ctx in
            let cursor = PDFPageCursor(context: ctx, petName: pet.name, totalPages: totalPages)
            cursor.beginPage()

            // 1. 封面页头：宠物档案与导出范围摘要卡
            let totalReports = filteredVisits.reduce(0) { $0 + medicalStore.reports(forVisit: $1.id).count } + standaloneReports.count
            cursor.y = drawPetHeaderBanner(
                in: cursor.cg,
                pet: pet,
                options: options,
                visitCount: filteredVisits.count,
                reportCount: totalReports,
                startY: cursor.y
            )
            cursor.y += 14

            // 2. 慢性关注、过敏史、当前在用药物与待办提醒汇总
            let activeMeds = medicalStore.activeMedications(for: pet.id)
            let upcoming = medicalStore.upcomingRemindersSummary(for: pet.id)
            let overviewRows = buildOverviewRows(pet: pet, activeMeds: activeMeds, upcoming: upcoming)
            if !overviewRows.isEmpty {
                drawOverviewSection(rows: overviewRows, cursor: cursor)
                cursor.y += 14
            }

            // 3. 重点检验指标汇总表（异常或多次复查）
            let scopedSeries: [LabTrendSeries] = medicalStore.labTrendSeries(for: pet.id).compactMap { series in
                let pts = cutoff.map { cut in series.points.filter { $0.date >= cut } } ?? series.points
                guard !pts.isEmpty else { return nil }
                return LabTrendSeries(
                    id: series.id,
                    canonicalCode: series.canonicalCode,
                    specimenKey: series.specimenKey,
                    specimenLabel: series.specimenLabel,
                    displayName: series.displayName,
                    unit: pts.last?.unit ?? series.unit,
                    points: pts
                )
            }
            let highlightedSeries = scopedSeries.filter { $0.hasAbnormalLatest || $0.hasMultiplePoints }
            if !highlightedSeries.isEmpty {
                let topSeries = Array(highlightedSeries.prefix(16))
                drawTrendSummaryTable(seriesList: topSeries, cursor: cursor)
                cursor.y += 14
            }

            // 4. 按时间倒序的就诊与检测报告明细
            if filteredVisits.isEmpty && standaloneReports.isEmpty {
                cursor.ensureSpace(50)
                cursor.y = drawSectionHeading(
                    in: cursor.cg,
                    title: "就诊与检测报告时间线",
                    subtitle: nil,
                    startY: cursor.y
                )
                cursor.y = drawText(
                    in: cursor.cg,
                    text: "所选时间范围内暂无就诊或检测报告记录。",
                    font: .systemFont(ofSize: 10),
                    color: inkMuted,
                    x: marginX,
                    width: contentWidth,
                    startY: cursor.y
                )
            } else {
                // 预留标题 + 首张就诊/报告头部最小高度，避免孤立标题留在页尾
                cursor.ensureSpace(78)
                cursor.y = drawSectionHeading(
                    in: cursor.cg,
                    title: "就诊与检测报告时间线",
                    subtitle: "共 \(filteredVisits.count) 次就诊 · \(totalReports) 份报告",
                    startY: cursor.y
                )

                for visit in filteredVisits {
                    let attachedReports = medicalStore.reports(forVisit: visit.id)
                    drawVisitBlock(
                        visit: visit,
                        attachedReports: attachedReports,
                        medicalStore: medicalStore,
                        cursor: cursor
                    )

                    for report in attachedReports {
                        drawReportBlock(
                            report: report,
                            isNestedUnderVisit: true,
                            options: options,
                            cursor: cursor
                        )
                    }
                    cursor.y += 10
                }

                for report in standaloneReports {
                    drawReportBlock(
                        report: report,
                        isNestedUnderVisit: false,
                        options: options,
                        cursor: cursor
                    )
                    cursor.y += 10
                }
            }

            renderedPages = cursor.pageNumber
        }

        return (data, renderedPages)
    }

    static func makeTemporaryPDFURL(petName: String, data: Data) -> URL? {
        let safePetName = petName
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: " ", with: "")
        let fileName = "\(safePetName.isEmpty ? "宠物" : safePetName)-病历摘要-\(PetFeedingStore.dayKey(for: Date())).pdf"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    // MARK: - Block 1: Pet Header Banner

    private static func drawPetHeaderBanner(
        in cg: CGContext,
        pet: PetProfile,
        options: MedicalPDFExportOptions,
        visitCount: Int,
        reportCount: Int,
        startY: CGFloat
    ) -> CGFloat {
        let titleFont = UIFont.systemFont(ofSize: 15, weight: .bold)
        let metaFont = UIFont.systemFont(ofSize: 9.5, weight: .medium)
        let statsFont = UIFont.systemFont(ofSize: 8.3, weight: .regular)
        let badgeFont = UIFont.systemFont(ofSize: 8.2, weight: .semibold)

        let titleStr = "\(pet.name) · 宠物病历与检验摘要"
        let badgeStr = "\(visitCount) 次就诊 · \(reportCount) 份报告"

        var metaParts: [String] = [pet.species.label]
        if pet.sex != .unknown { metaParts.append(pet.sex.label) }
        if let age = pet.displayAgeText { metaParts.append("年龄 \(age)") }
        if !pet.breed.isEmpty { metaParts.append(pet.breed) }
        metaParts.append("体重 \(PetFeedingStore.formatDecimal(pet.weightKg)) kg")
        let subStr = metaParts.joined(separator: "  ·  ")

        let leftStats = "统计范围：\(options.timeRange.label)"
        let rightStats = "生成时间：\(PetMedicalStore.formatDateTime(Date()))"

        let innerLeftX = marginX + 16
        let innerWidth = contentWidth - 28
        let badgeSize = measureSingleLineSize(badgeStr, font: badgeFont)
        let badgePillWidth = badgeSize.width + 14
        let titleMaxWidth = Swift.max(120, innerWidth - badgePillWidth - 10)

        let titleH = measureTextHeight(titleStr, font: titleFont, width: titleMaxWidth, lineSpacing: 1.5)
        let subH = measureTextHeight(subStr, font: metaFont, width: innerWidth, lineSpacing: 1.8)
        let statsH = measureTextHeight(leftStats, font: statsFont, width: innerWidth, lineSpacing: 1.2)

        let totalHeight = 12 + Swift.max(titleH, 18) + 6 + subH + 8 + 1 + 6 + statsH + 11
        let boxRect = CGRect(x: marginX, y: startY, width: contentWidth, height: totalHeight)

        drawRoundedCardWithLeftAccent(
            in: cg,
            rect: boxRect,
            cornerRadius: 9,
            fillColor: softBlueFill,
            borderColor: softBlueBorder,
            borderWidth: 0.9,
            accentColor: brandBlue,
            accentWidth: 4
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
            textColor: brandBlue,
            fillColor: badgeBlueFill
        )

        y = titleBottom + 6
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
            width: innerWidth * 0.5,
            startY: y,
            lineSpacing: 1.2
        )
        _ = drawText(
            in: cg,
            text: rightStats,
            font: statsFont,
            color: inkMuted,
            x: innerLeftX + innerWidth * 0.5,
            width: innerWidth * 0.5,
            startY: y,
            lineSpacing: 1.2,
            alignment: .right
        )

        return boxRect.maxY
    }

    // MARK: - Block 2: Overview Callout

    private struct OverviewRow {
        let label: String
        let value: String
        let labelColor: UIColor
    }

    private static func buildOverviewRows(
        pet: PetProfile,
        activeMeds: [MedicationEntry],
        upcoming: [(visitID: UUID, title: String, date: Date, linkedReminderID: String?)]
    ) -> [OverviewRow] {
        var rows: [OverviewRow] = []
        if !pet.allergies.isEmpty {
            rows.append(OverviewRow(
                label: "过敏 / 忌口",
                value: pet.allergies.joined(separator: "、"),
                labelColor: abnormalRed
            ))
        }
        if !pet.chronicConditions.isEmpty {
            rows.append(OverviewRow(
                label: "慢性关注",
                value: pet.chronicConditions.joined(separator: "、"),
                labelColor: amberAccent
            ))
        }
        if !activeMeds.isEmpty {
            let medTexts = activeMeds.map { med in
                med.summaryLine.isEmpty ? med.displayNameWithBrand : "\(med.displayNameWithBrand)（\(med.summaryLine)）"
            }
            rows.append(OverviewRow(
                label: "当前用药",
                value: medTexts.joined(separator: "；"),
                labelColor: brandBlue
            ))
        }
        if !upcoming.isEmpty {
            let planTexts = upcoming.prefix(4).map {
                "\(PetMedicalStore.formatDate($0.date)) \($0.title)"
            }
            rows.append(OverviewRow(
                label: "近期安排",
                value: planTexts.joined(separator: "；"),
                labelColor: normalGreen
            ))
        }
        return rows
    }

    private static func drawOverviewSection(rows: [OverviewRow], cursor: PDFPageCursor) {
        guard !rows.isEmpty else { return }
        let titleFont = UIFont.systemFont(ofSize: 10, weight: .bold)
        let labelFont = UIFont.systemFont(ofSize: 8.8, weight: .semibold)
        let valueFont = UIFont.systemFont(ofSize: 9, weight: .regular)
        let labelWidth: CGFloat = 68
        let valueWidth = contentWidth - 28 - labelWidth - 8

        let rowHeights: [CGFloat] = rows.map { row in
            let lh = measureTextHeight(row.label, font: labelFont, width: labelWidth, lineSpacing: 1.6)
            let vh = measureTextHeight(row.value, font: valueFont, width: valueWidth, lineSpacing: 2.0)
            return Swift.max(lh, vh)
        }
        let totalBoxHeight = 10 + 15 + 6 + rowHeights.reduce(0, +) + CGFloat(Swift.max(0, rows.count - 1)) * 4 + 10

        // 若单页能完整放下则整体不拆页
        if totalBoxHeight <= cursor.usablePageHeight {
            cursor.ensureSpace(totalBoxHeight)
            let boxRect = CGRect(x: marginX, y: cursor.y, width: contentWidth, height: totalBoxHeight)
            drawRoundedCardWithLeftAccent(
                in: cursor.cg,
                rect: boxRect,
                cornerRadius: 7,
                fillColor: softAmberFill,
                borderColor: softAmberBorder,
                borderWidth: 0.8,
                accentColor: amberStrip,
                accentWidth: 3.5
            )
            var y = cursor.y + 10
            y = drawText(
                in: cursor.cg,
                text: "长期健康关注与近期安排",
                font: titleFont,
                color: amberAccent,
                x: marginX + 14,
                width: contentWidth - 26,
                startY: y,
                lineSpacing: 1.4
            )
            y += 6
            for (idx, row) in rows.enumerated() {
                _ = drawText(
                    in: cursor.cg,
                    text: row.label,
                    font: labelFont,
                    color: row.labelColor,
                    x: marginX + 14,
                    width: labelWidth,
                    startY: y,
                    lineSpacing: 1.6
                )
                _ = drawText(
                    in: cursor.cg,
                    text: row.value,
                    font: valueFont,
                    color: inkBody,
                    x: marginX + 14 + labelWidth + 8,
                    width: valueWidth,
                    startY: y,
                    lineSpacing: 2.0
                )
                y += rowHeights[idx] + 4
            }
            cursor.y = boxRect.maxY
        } else {
            cursor.ensureSpace(36)
            cursor.y = drawText(
                in: cursor.cg,
                text: "长期健康关注与近期安排",
                font: titleFont,
                color: amberAccent,
                x: marginX,
                width: contentWidth,
                startY: cursor.y,
                lineSpacing: 1.4
            )
            cursor.y += 5
            for (idx, row) in rows.enumerated() {
                let h = rowHeights[idx] + 8
                cursor.ensureSpace(h)
                let rowRect = CGRect(x: marginX, y: cursor.y, width: contentWidth, height: h)
                drawRoundedCardWithLeftAccent(
                    in: cursor.cg,
                    rect: rowRect,
                    cornerRadius: 5,
                    fillColor: softAmberFill,
                    borderColor: softAmberBorder,
                    borderWidth: 0.6,
                    accentColor: amberStrip,
                    accentWidth: 3
                )
                _ = drawText(
                    in: cursor.cg,
                    text: row.label,
                    font: labelFont,
                    color: row.labelColor,
                    x: marginX + 12,
                    width: labelWidth,
                    startY: cursor.y + 4,
                    lineSpacing: 1.6
                )
                _ = drawText(
                    in: cursor.cg,
                    text: row.value,
                    font: valueFont,
                    color: inkBody,
                    x: marginX + 12 + labelWidth + 8,
                    width: valueWidth,
                    startY: cursor.y + 4,
                    lineSpacing: 2.0
                )
                cursor.y = rowRect.maxY + 4
            }
        }
    }

    // MARK: - Block 3: Key Lab Indicators Summary Table

    private static func drawTrendSummaryTable(seriesList: [LabTrendSeries], cursor: PDFPageCursor) {
        guard !seriesList.isEmpty else { return }
        let nameFont = UIFont.systemFont(ofSize: 8.8, weight: .semibold)
        let valFont = UIFont.monospacedDigitSystemFont(ofSize: 8.8, weight: .bold)
        let normalValFont = UIFont.monospacedDigitSystemFont(ofSize: 8.8, weight: .medium)
        let cellFont = UIFont.monospacedDigitSystemFont(ofSize: 8.4, weight: .regular)
        let headerFont = UIFont.systemFont(ofSize: 8.2, weight: .bold)
        let badgeFont = UIFont.systemFont(ofSize: 7.5, weight: .bold)

        let colW1: CGFloat = 166
        let colW2: CGFloat = 94
        let colW3: CGFloat = 56
        let colW4: CGFloat = 78
        let colW5: CGFloat = contentWidth - (colW1 + colW2 + colW3 + colW4) // 129.2

        let colX1 = marginX
        let colX2 = colX1 + colW1
        let colX3 = colX2 + colW2
        let colX4 = colX3 + colW3
        let colX5 = colX4 + colW4

        let tableHeaderHeight: CGFloat = 22

        func drawHeader(at y: CGFloat) -> CGFloat {
            let headerRect = drawTableHeaderBackground(in: cursor.cg, x: marginX, y: y, width: contentWidth, height: tableHeaderHeight, cornerRadius: 6)

            let textY = y + 5.5
            _ = drawText(in: cursor.cg, text: "检验指标", font: headerFont, color: inkSecondary, x: colX1 + 8, width: colW1 - 12, startY: textY)
            _ = drawText(in: cursor.cg, text: "最新结果", font: headerFont, color: inkSecondary, x: colX2 + 4, width: colW2 - 8, startY: textY)
            _ = drawText(in: cursor.cg, text: "状态", font: headerFont, color: inkSecondary, x: colX3 + 2, width: colW3 - 4, startY: textY, alignment: .center)
            _ = drawText(in: cursor.cg, text: "参考范围", font: headerFont, color: inkSecondary, x: colX4 + 4, width: colW4 - 8, startY: textY)
            _ = drawText(in: cursor.cg, text: "日期 / 变化趋势", font: headerFont, color: inkSecondary, x: colX5 + 4, width: colW5 - 12, startY: textY)
            return headerRect.maxY
        }

        // 确保标题 + 表头 + 第一行不拆散
        let firstRowH = measureTrendRowHeight(
            seriesList[0],
            colW1: colW1,
            colW2: colW2,
            colW4: colW4,
            colW5: colW5,
            nameFont: nameFont,
            valFont: valFont,
            cellFont: cellFont
        )
        cursor.ensureSpace(28 + tableHeaderHeight + firstRowH)
        cursor.y = drawSectionHeading(
            in: cursor.cg,
            title: "重点检验指标汇总",
            subtitle: "异常或多次复查共 \(seriesList.count) 项",
            startY: cursor.y
        )
        cursor.y = drawHeader(at: cursor.y)

        for (index, series) in seriesList.enumerated() {
            let rowH = measureTrendRowHeight(
                series,
                colW1: colW1,
                colW2: colW2,
                colW4: colW4,
                colW5: colW5,
                nameFont: nameFont,
                valFont: valFont,
                cellFont: cellFont
            )
            if cursor.ensureSpace(rowH) {
                cursor.y = drawHeader(at: cursor.y)
            }

            let rowRect = CGRect(x: marginX, y: cursor.y, width: contentWidth, height: rowH)
            let latest = series.latestPoint
            let flag = latest?.flag ?? .normal
            let rowBg = tableRowBackgroundColor(flag: flag, rowIndex: index)

            cursor.cg.saveGState()
            rowBg.setFill()
            UIRectFill(rowRect)
            cursor.cg.restoreGState()

            let textTopY = cursor.y + 5.5
            let unitSuffix = series.unit.isEmpty ? "" : " \(series.unit)"
            let latestValStr = (latest?.valueText ?? "—") + unitSuffix
            let refStr = (latest?.referenceText.isEmpty == false) ? (latest?.referenceText ?? "—") : "—"
            let trendStr = trendDatesText(series)

            _ = drawText(
                in: cursor.cg,
                text: series.formattedDisplayNameWithSpecimen,
                font: nameFont,
                color: inkDark,
                x: colX1 + 8,
                width: colW1 - 12,
                startY: textTopY,
                lineSpacing: 1.6
            )
            _ = drawText(
                in: cursor.cg,
                text: latestValStr,
                font: flag.isAbnormal ? valFont : normalValFont,
                color: flag.isAbnormal ? flag.pdfTextColor : inkDark,
                x: colX2 + 4,
                width: colW2 - 8,
                startY: textTopY,
                lineSpacing: 1.5
            )

            let pillRect = CGRect(
                x: colX3 + 5,
                y: textTopY - 1,
                width: colW3 - 10,
                height: 15
            )
            drawPillBadge(
                in: cursor.cg,
                rect: pillRect,
                text: flag.pdfBadgeLabel,
                font: badgeFont,
                textColor: flag.pdfTextColor,
                fillColor: flag.pdfBadgeFillColor
            )

            _ = drawText(
                in: cursor.cg,
                text: refStr,
                font: cellFont,
                color: inkSecondary,
                x: colX4 + 4,
                width: colW4 - 8,
                startY: textTopY,
                lineSpacing: 1.5
            )
            _ = drawText(
                in: cursor.cg,
                text: trendStr,
                font: cellFont,
                color: inkSecondary,
                x: colX5 + 4,
                width: colW5 - 12,
                startY: textTopY,
                lineSpacing: 1.6
            )

            drawHairline(
                in: cursor.cg,
                x: marginX,
                y: rowRect.maxY,
                width: contentWidth,
                color: index == seriesList.count - 1 ? lineStrong : lineLight,
                lineWidth: index == seriesList.count - 1 ? 0.8 : 0.5
            )
            cursor.y = rowRect.maxY
        }
    }

    private static func measureTrendRowHeight(
        _ series: LabTrendSeries,
        colW1: CGFloat,
        colW2: CGFloat,
        colW4: CGFloat,
        colW5: CGFloat,
        nameFont: UIFont,
        valFont: UIFont,
        cellFont: UIFont
    ) -> CGFloat {
        let latest = series.latestPoint
        let unitSuffix = series.unit.isEmpty ? "" : " \(series.unit)"
        let latestValStr = (latest?.valueText ?? "—") + unitSuffix
        let refStr = (latest?.referenceText.isEmpty == false) ? (latest?.referenceText ?? "—") : "—"
        let trendStr = trendDatesText(series)

        let h1 = measureTextHeight(series.formattedDisplayNameWithSpecimen, font: nameFont, width: colW1 - 12, lineSpacing: 1.6)
        let h2 = measureTextHeight(latestValStr, font: valFont, width: colW2 - 8, lineSpacing: 1.5)
        let h4 = measureTextHeight(refStr, font: cellFont, width: colW4 - 8, lineSpacing: 1.5)
        let h5 = measureTextHeight(trendStr, font: cellFont, width: colW5 - 12, lineSpacing: 1.6)
        return Swift.max(24, Swift.max(Swift.max(h1, h2), Swift.max(h4, h5)) + 11)
    }

    private static func trendDatesText(_ series: LabTrendSeries) -> String {
        if series.points.count <= 1 {
            guard let pt = series.latestPoint else { return "—" }
            return PetMedicalStore.formatShortDate(pt.date)
        }
        let recentPoints = series.points.suffix(3).map { pt -> String in
            let flagSuffix = pt.flag == .high ? "↑" : (pt.flag == .low ? "↓" : "")
            return "\(PetMedicalStore.formatShortDate(pt.date)) \(pt.valueText)\(flagSuffix)"
        }
        return recentPoints.joined(separator: " → ")
    }

    // MARK: - Block 4: Visit & Report Timeline

    private static func drawVisitBlock(
        visit: MedicalVisit,
        attachedReports: [MedicalReport],
        medicalStore: PetMedicalStore,
        cursor: PDFPageCursor
    ) {
        let badgeFont = UIFont.systemFont(ofSize: 8, weight: .bold)
        let dateFont = UIFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
        let titleFont = UIFont.systemFont(ofSize: 10.8, weight: .bold)
        let metaFont = UIFont.systemFont(ofSize: 8.6, weight: .regular)

        let cleanDoc = PetMedicalStore.sanitizedDoctorName(visit.doctorName)
        let metaText = [
            visit.hospitalName.isEmpty ? nil : "医院：\(visit.hospitalName)",
            cleanDoc.isEmpty ? nil : "医生：\(cleanDoc)"
        ].compactMap { $0 }.joined(separator: "   ·   ")

        let innerX = marginX + 14
        let innerW = contentWidth - 24
        let typeText = visit.eventType.label
        let dateText = PetMedicalStore.formatDate(visit.visitDate)

        let typeBadgeW = measureSingleLineSize(typeText, font: badgeFont).width + 12
        let dateW = measureSingleLineSize(dateText, font: dateFont).width + 8
        let titleX = innerX + typeBadgeW + dateW + 8
        let titleW = Swift.max(100, marginX + contentWidth - 12 - titleX)

        let titleH = measureTextHeight(visit.title, font: titleFont, width: titleW, lineSpacing: 1.5)
        let metaH = metaText.isEmpty ? 0 : measureTextHeight(metaText, font: metaFont, width: innerW, lineSpacing: 1.5) + 4
        let cardH = 9 + Swift.max(titleH, 16) + metaH + 8

        cursor.ensureSpace(cardH + 22)

        let bannerRect = CGRect(x: marginX, y: cursor.y, width: contentWidth, height: cardH)
        drawRoundedCardWithLeftAccent(
            in: cursor.cg,
            rect: bannerRect,
            cornerRadius: 6,
            fillColor: slateHeaderFill,
            borderColor: lineLight,
            borderWidth: 0.7,
            accentColor: visit.eventType.uiColor,
            accentWidth: 3.5
        )

        let topRowY = cursor.y + 9
        drawPillBadge(
            in: cursor.cg,
            rect: CGRect(x: innerX, y: topRowY, width: typeBadgeW, height: 15),
            text: typeText,
            font: badgeFont,
            textColor: visit.eventType.uiColor,
            fillColor: visit.eventType.uiColor.withAlphaComponent(0.14)
        )
        _ = drawText(
            in: cursor.cg,
            text: dateText,
            font: dateFont,
            color: inkSecondary,
            x: innerX + typeBadgeW + 6,
            width: dateW,
            startY: topRowY + 1.5,
            lineSpacing: 1.2
        )
        let titleBottom = drawText(
            in: cursor.cg,
            text: visit.title,
            font: titleFont,
            color: inkDark,
            x: titleX,
            width: titleW,
            startY: topRowY,
            lineSpacing: 1.5
        )

        if !metaText.isEmpty {
            _ = drawText(
                in: cursor.cg,
                text: metaText,
                font: metaFont,
                color: inkMuted,
                x: innerX,
                width: innerW,
                startY: Swift.max(titleBottom, topRowY + 16) + 4,
                lineSpacing: 1.5
            )
        }

        cursor.y = bannerRect.maxY + 7

        // 智能去重：当就诊「诊断结论」只是由关联报告的「检查印象」自动拼出时，避免紧接着重复印两遍
        let shouldShowDiagnosis = !isDiagnosisRedundantWithReports(visit.diagnosis, reports: attachedReports)

        let detailPairs: [(String, String)] = [
            ("主诉症状", visit.symptoms),
            ("诊断结论", shouldShowDiagnosis ? visit.diagnosis : ""),
            ("医嘱处置", visit.treatmentPlan),
            ("用药方案", visit.medications.map { m in
                let detail = m.summaryLine.isEmpty ? "" : "（\(m.summaryLine)）"
                return "\(m.displayNameWithBrand)\(detail)\(m.isOngoing ? " [在用]" : "")"
            }.joined(separator: "；")),
            ("预防记录", visit.preventive.map { prev in
                let meta = prev.detailMetaSummary.isEmpty ? "" : "（\(prev.detailMetaSummary)）"
                let nextStr = prev.nextDueDate.map { "，下次 \(PetMedicalStore.formatDate($0))" } ?? ""
                return "\(prev.displayHeadline)\(meta)\(nextStr)"
            } ?? ""),
            ("复诊计划", visit.followUpDate.map {
                let notePart = visit.followUpNote.trimmingCharacters(in: .whitespacesAndNewlines)
                return notePart.isEmpty ? PetMedicalStore.formatDate($0) : "\(PetMedicalStore.formatDate($0)) · \(notePart)"
            } ?? ""),
            ("备注", visit.note)
        ]

        let labelFont = UIFont.systemFont(ofSize: 8.8, weight: .semibold)
        let valueFont = UIFont.systemFont(ofSize: 9.2, weight: .regular)
        let labelW: CGFloat = 56
        let valX = marginX + 10 + labelW + 8
        let valW = contentWidth - 18 - labelW

        for (label, value) in detailPairs {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lh = measureTextHeight(label, font: labelFont, width: labelW, lineSpacing: 1.6)
            let vh = measureTextHeight(trimmed, font: valueFont, width: valW, lineSpacing: 2.0)
            let rowH = Swift.max(lh, vh)
            cursor.ensureSpace(rowH + 4)

            _ = drawText(
                in: cursor.cg,
                text: label,
                font: labelFont,
                color: inkSecondary,
                x: marginX + 10,
                width: labelW,
                startY: cursor.y,
                lineSpacing: 1.6
            )
            _ = drawText(
                in: cursor.cg,
                text: trimmed,
                font: valueFont,
                color: inkBody,
                x: valX,
                width: valW,
                startY: cursor.y,
                lineSpacing: 2.0
            )
            cursor.y += rowH + 4
        }

        let symptomAttachments = visit.symptomAttachments
        if !symptomAttachments.isEmpty {
            drawVisitSymptomPhotos(
                attachments: symptomAttachments,
                visitID: visit.id,
                medicalStore: medicalStore,
                cursor: cursor
            )
        }
    }

    private static func drawVisitSymptomPhotos(
        attachments: [MedicalAttachment],
        visitID: UUID,
        medicalStore: PetMedicalStore,
        cursor: PDFPageCursor
    ) {
        let labelFont = UIFont.systemFont(ofSize: 8.8, weight: .semibold)
        let captionFont = UIFont.systemFont(ofSize: 7.8, weight: .regular)
        let loaded: [(image: UIImage, caption: String)] = attachments.compactMap { att in
            guard let img = medicalStore.loadAttachmentThumbnail(att, ownerID: visitID, maxDimension: 520) else {
                return nil
            }
            return (img, att.caption.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        if loaded.isEmpty {
            let notes = attachments.map { $0.caption.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            let summary = notes.isEmpty
                ? "共 \(attachments.count) 张（原图未保存在当前设备）"
                : "共 \(attachments.count) 张：\(notes.joined(separator: "；"))"
            let rowH = measureTextHeight(summary, font: captionFont, width: contentWidth - 82, lineSpacing: 1.6)
            cursor.ensureSpace(rowH + 6)
            _ = drawText(
                in: cursor.cg,
                text: "症状图片",
                font: labelFont,
                color: inkSecondary,
                x: marginX + 10,
                width: 56,
                startY: cursor.y,
                lineSpacing: 1.6
            )
            _ = drawText(
                in: cursor.cg,
                text: summary,
                font: captionFont,
                color: inkMuted,
                x: marginX + 74,
                width: contentWidth - 82,
                startY: cursor.y,
                lineSpacing: 1.6
            )
            cursor.y += rowH + 6
            return
        }

        cursor.ensureSpace(24)
        _ = drawText(
            in: cursor.cg,
            text: "症状图片（\(loaded.count) 张）",
            font: labelFont,
            color: inkSecondary,
            x: marginX + 10,
            width: contentWidth - 20,
            startY: cursor.y,
            lineSpacing: 1.4
        )
        cursor.y += 15

        let cols = 3
        let spacing: CGFloat = 8
        let gridX = marginX + 10
        let gridW = contentWidth - 20
        let cellW = (gridW - spacing * CGFloat(cols - 1)) / CGFloat(cols)
        let imageH: CGFloat = 88

        var startIdx = 0
        while startIdx < loaded.count {
            let endIdx = Swift.min(loaded.count, startIdx + cols)
            let rowItems = Array(loaded[startIdx..<endIdx])
            let maxCaptionH = rowItems.map { item -> CGFloat in
                guard !item.caption.isEmpty else { return 0 }
                return measureTextHeight(item.caption, font: captionFont, width: cellW, lineSpacing: 1.3)
            }.max() ?? 0
            let rowTotalH = imageH + (maxCaptionH > 0 ? maxCaptionH + 4 : 0)

            cursor.ensureSpace(rowTotalH + 6)

            for (colIdx, item) in rowItems.enumerated() {
                let cellX = gridX + CGFloat(colIdx) * (cellW + spacing)
                let imgRect = CGRect(x: cellX, y: cursor.y, width: cellW, height: imageH)

                let cg = cursor.cg
                cg.saveGState()
                let clipPath = UIBezierPath(roundedRect: imgRect, cornerRadius: 4)
                clipPath.addClip()
                UIColor(red: 0.94, green: 0.95, blue: 0.97, alpha: 1).setFill()
                cg.fill(imgRect)

                // 等比铺满裁剪绘制
                let imgSize = item.image.size
                if imgSize.width > 0 && imgSize.height > 0 {
                    let scale = Swift.max(imgRect.width / imgSize.width, imgRect.height / imgSize.height)
                    let drawW = imgSize.width * scale
                    let drawH = imgSize.height * scale
                    let drawRect = CGRect(
                        x: imgRect.midX - drawW * 0.5,
                        y: imgRect.midY - drawH * 0.5,
                        width: drawW,
                        height: drawH
                    )
                    item.image.draw(in: drawRect)
                }
                cg.restoreGState()

                cg.saveGState()
                cg.setStrokeColor(lineLight.cgColor)
                cg.setLineWidth(0.6)
                cg.addPath(UIBezierPath(roundedRect: imgRect, cornerRadius: 4).cgPath)
                cg.strokePath()
                cg.restoreGState()

                if !item.caption.isEmpty {
                    _ = drawText(
                        in: cursor.cg,
                        text: item.caption,
                        font: captionFont,
                        color: inkMuted,
                        x: cellX,
                        width: cellW,
                        startY: imgRect.maxY + 3,
                        lineSpacing: 1.3
                    )
                }
            }

            cursor.y += rowTotalH + 6
            startIdx = endIdx
        }
    }

    private static func isDiagnosisRedundantWithReports(_ diagnosis: String, reports: [MedicalReport]) -> Bool {
        let trimmedDiag = diagnosis.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDiag.isEmpty else { return true }
        let reportImpressions = reports
            .flatMap(\.impressions)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !reportImpressions.isEmpty else { return false }

        let diagParts = trimmedDiag
            .replacingOccurrences(of: ";", with: "；")
            .components(separatedBy: "；")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !diagParts.isEmpty else { return true }

        return diagParts.allSatisfy { part in
            reportImpressions.contains { imp in
                imp == part || imp.contains(part)
            }
        }
    }

    private static func drawReportBlock(
        report: MedicalReport,
        isNestedUnderVisit: Bool,
        options: MedicalPDFExportOptions,
        cursor: PDFPageCursor
    ) {
        let blockX = isNestedUnderVisit ? (marginX + 6) : marginX
        let blockW = isNestedUnderVisit ? (contentWidth - 6) : contentWidth

        cursor.y += 4
        drawReportHeaderStrip(report: report, x: blockX, width: blockW, cursor: cursor)

        // 检查印象 / 诊断结论
        if !report.impressions.isEmpty {
            drawImpressionsBox(report.impressions, x: blockX, width: blockW, cursor: cursor)
            cursor.y += 6
        }

        // 定量 / 定性检验指标表
        if !report.labItems.isEmpty {
            drawReportLabTable(report: report, options: options, x: blockX, width: blockW, cursor: cursor)
            cursor.y += 6
        }

        // 检查所见（如超声各器官分段描述）
        let cleanedFindings = ReportFindingItem.cleanedForDisplay(report.findings)
        if !cleanedFindings.isEmpty {
            drawFindingsList(cleanedFindings, x: blockX, width: blockW, cursor: cursor)
            cursor.y += 4
        }

        // 临床意义 / 诊断提示原文
        if options.includeClinicalHints && !report.clinicalHints.isEmpty {
            drawClinicalHintsBox(report.clinicalHints, x: blockX, width: blockW, cursor: cursor)
            cursor.y += 4
        }

        cursor.y += 4
    }

    private static func drawReportHeaderStrip(
        report: MedicalReport,
        x: CGFloat,
        width: CGFloat,
        cursor: PDFPageCursor
    ) {
        let catFont = UIFont.systemFont(ofSize: 7.8, weight: .bold)
        let titleFont = UIFont.systemFont(ofSize: 10, weight: .bold)
        let dateFont = UIFont.monospacedDigitSystemFont(ofSize: 8.2, weight: .regular)
        let badgeFont = UIFont.systemFont(ofSize: 7.8, weight: .semibold)
        let subFont = UIFont.systemFont(ofSize: 8, weight: .regular)

        let catLabel = report.category.shortLabel
        let catW = measureSingleLineSize(catLabel, font: catFont).width + 12
        let statusStr = report.summaryBadgeText
        let statusW = measureSingleLineSize(statusStr, font: badgeFont).width + 12
        let dateStr = PetMedicalStore.formatDateTime(report.reportDate)
        let dateW = measureSingleLineSize(dateStr, font: dateFont).width + 4

        let rightClusterW = statusW + dateW + 10
        let titleX = x + 10 + catW + 6
        let titleW = Swift.max(90, x + width - 10 - rightClusterW - titleX)
        let titleH = measureTextHeight(report.title, font: titleFont, width: titleW, lineSpacing: 1.4)

        let cleanDoc = PetMedicalStore.sanitizedDoctorName(report.doctorName)
        let subParts = [
            report.sampleType.isEmpty ? nil : "样本：\(report.sampleType)",
            report.reportNumber.isEmpty ? nil : "单号：\(report.reportNumber)",
            cleanDoc.isEmpty ? nil : "报告医生：\(cleanDoc)"
        ].compactMap { $0 }
        let subLine = subParts.joined(separator: "   ·   ")
        let subH = subLine.isEmpty ? 0 : measureTextHeight(subLine, font: subFont, width: width - 20, lineSpacing: 1.4) + 3

        let stripH = 8 + Swift.max(titleH, 15) + subH + 7
        cursor.ensureSpace(stripH + 24)

        let stripRect = CGRect(x: x, y: cursor.y, width: width, height: stripH)
        cursor.cg.saveGState()
        let path = UIBezierPath(roundedRect: stripRect, cornerRadius: 6)
        softBlueFill.setFill()
        path.fill()
        softBlueBorder.setStroke()
        path.lineWidth = 0.7
        path.stroke()
        cursor.cg.restoreGState()

        let topY = cursor.y + 8
        let catColor = report.category.uiColor
        drawPillBadge(
            in: cursor.cg,
            rect: CGRect(x: x + 10, y: topY, width: catW, height: 15),
            text: catLabel,
            font: catFont,
            textColor: catColor,
            fillColor: catColor.withAlphaComponent(0.14)
        )

        let titleBottom = drawText(
            in: cursor.cg,
            text: report.title,
            font: titleFont,
            color: inkDark,
            x: titleX,
            width: titleW,
            startY: topY,
            lineSpacing: 1.4
        )

        let statusColor = report.hasAnyAbnormality ? abnormalRed : normalGreen
        let statusFill = report.hasAnyAbnormality ? softRedFill : softGreenFill
        let statusRect = CGRect(
            x: x + width - 10 - statusW,
            y: topY,
            width: statusW,
            height: 15
        )
        drawPillBadge(
            in: cursor.cg,
            rect: statusRect,
            text: statusStr,
            font: badgeFont,
            textColor: statusColor,
            fillColor: statusFill
        )

        _ = drawText(
            in: cursor.cg,
            text: dateStr,
            font: dateFont,
            color: inkMuted,
            x: statusRect.minX - dateW - 6,
            width: dateW,
            startY: topY + 1.5,
            lineSpacing: 1.2,
            alignment: .right
        )

        if !subLine.isEmpty {
            _ = drawText(
                in: cursor.cg,
                text: subLine,
                font: subFont,
                color: inkMuted,
                x: x + 10,
                width: width - 20,
                startY: Swift.max(titleBottom, topY + 15) + 3,
                lineSpacing: 1.4
            )
        }

        cursor.y = stripRect.maxY + 6
    }

    private static func drawImpressionsBox(
        _ impressions: [String],
        x: CGFloat,
        width: CGFloat,
        cursor: PDFPageCursor
    ) {
        guard !impressions.isEmpty else { return }
        let headingFont = UIFont.systemFont(ofSize: 8.8, weight: .bold)
        let idxFont = UIFont.monospacedDigitSystemFont(ofSize: 9, weight: .bold)
        let bodyFont = UIFont.systemFont(ofSize: 9, weight: .medium)

        let innerX = x + 12
        let idxW: CGFloat = 16
        let bodyX = innerX + idxW + 2
        let bodyW = width - 24 - idxW - 2

        let itemHeights = impressions.map { imp in
            measureTextHeight(imp, font: bodyFont, width: bodyW, lineSpacing: 2.0)
        }
        let headingH = measureTextHeight("检查印象 / 诊断提示", font: headingFont, width: width - 24, lineSpacing: 1.3)
        let totalBoxH = 8 + headingH + 5 + itemHeights.reduce(0, +) + CGFloat(Swift.max(0, impressions.count - 1)) * 4 + 8

        if totalBoxH <= cursor.usablePageHeight {
            cursor.ensureSpace(totalBoxH)
            let boxRect = CGRect(x: x, y: cursor.y, width: width, height: totalBoxH)
            drawRoundedCardWithLeftAccent(
                in: cursor.cg,
                rect: boxRect,
                cornerRadius: 5,
                fillColor: softAmberFill,
                borderColor: softAmberBorder,
                borderWidth: 0.7,
                accentColor: amberStrip,
                accentWidth: 3
            )
            var y = cursor.y + 8
            y = drawText(
                in: cursor.cg,
                text: "检查印象 / 诊断提示",
                font: headingFont,
                color: amberAccent,
                x: innerX,
                width: width - 24,
                startY: y,
                lineSpacing: 1.3
            )
            y += 5
            for (idx, imp) in impressions.enumerated() {
                _ = drawText(
                    in: cursor.cg,
                    text: "\(idx + 1).",
                    font: idxFont,
                    color: amberAccent,
                    x: innerX,
                    width: idxW,
                    startY: y,
                    lineSpacing: 1.5
                )
                _ = drawText(
                    in: cursor.cg,
                    text: imp,
                    font: bodyFont,
                    color: inkDark,
                    x: bodyX,
                    width: bodyW,
                    startY: y,
                    lineSpacing: 2.0
                )
                y += itemHeights[idx] + 4
            }
            cursor.y = boxRect.maxY
        } else {
            cursor.ensureSpace(headingH + 26)
            cursor.y = drawText(
                in: cursor.cg,
                text: "检查印象 / 诊断提示",
                font: headingFont,
                color: amberAccent,
                x: innerX,
                width: width - 24,
                startY: cursor.y,
                lineSpacing: 1.3
            )
            cursor.y += 4
            for (idx, imp) in impressions.enumerated() {
                let rowH = itemHeights[idx] + 8
                cursor.ensureSpace(rowH)
                let rect = CGRect(x: x, y: cursor.y, width: width, height: rowH)
                drawRoundedCardWithLeftAccent(
                    in: cursor.cg,
                    rect: rect,
                    cornerRadius: 4,
                    fillColor: softAmberFill,
                    borderColor: softAmberBorder,
                    borderWidth: 0.5,
                    accentColor: amberStrip,
                    accentWidth: 3
                )
                _ = drawText(
                    in: cursor.cg,
                    text: "\(idx + 1).",
                    font: idxFont,
                    color: amberAccent,
                    x: innerX,
                    width: idxW,
                    startY: cursor.y + 4,
                    lineSpacing: 1.5
                )
                _ = drawText(
                    in: cursor.cg,
                    text: imp,
                    font: bodyFont,
                    color: inkDark,
                    x: bodyX,
                    width: bodyW,
                    startY: cursor.y + 4,
                    lineSpacing: 2.0
                )
                cursor.y = rect.maxY + 3
            }
        }
    }

    private static func drawReportLabTable(
        report: MedicalReport,
        options: MedicalPDFExportOptions,
        x: CGFloat,
        width: CGFloat,
        cursor: PDFPageCursor
    ) {
        let itemsToPrint: [LabIndicatorItem]
        let filterNote: String?
        let noteColor: UIColor

        if options.includeNormalLabItems {
            itemsToPrint = report.labItems
            filterNote = "完整检验明细（共 \(report.labItems.count) 项）"
            noteColor = inkMuted
        } else if !report.abnormalLabItems.isEmpty {
            itemsToPrint = report.abnormalLabItems
            if report.labItems.count > report.abnormalLabItems.count {
                filterNote = "已筛选 \(report.abnormalLabItems.count) 项异常指标（总计 \(report.labItems.count) 项，其余正常）"
            } else {
                filterNote = nil
            }
            noteColor = inkMuted
        } else {
            itemsToPrint = Array(report.labItems.prefix(6))
            if report.labItems.count > 6 {
                filterNote = "全部 \(report.labItems.count) 项指标均在参考范围内（以下节选前 6 项）"
            } else {
                filterNote = "全部 \(report.labItems.count) 项指标均在参考范围内"
            }
            noteColor = normalGreen
        }

        guard !itemsToPrint.isEmpty else { return }

        let noteFont = UIFont.systemFont(ofSize: 8.2, weight: .medium)
        let headerFont = UIFont.systemFont(ofSize: 8, weight: .bold)
        let nameFont = UIFont.systemFont(ofSize: 8.6, weight: .medium)
        let valFont = UIFont.monospacedDigitSystemFont(ofSize: 8.6, weight: .bold)
        let normalValFont = UIFont.monospacedDigitSystemFont(ofSize: 8.6, weight: .regular)
        let cellFont = UIFont.monospacedDigitSystemFont(ofSize: 8.2, weight: .regular)
        let badgeFont = UIFont.systemFont(ofSize: 7.4, weight: .bold)

        let hasConclusions = itemsToPrint.contains { !$0.conclusion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        let colW1: CGFloat = hasConclusions ? 162 : 206
        let colW2: CGFloat = hasConclusions ? 64 : 74
        let colW3: CGFloat = hasConclusions ? 54 : 66
        let colW4: CGFloat = hasConclusions ? 52 : 58
        let colW5: CGFloat = hasConclusions ? 76 : (width - (206 + 74 + 66 + 58))
        let colW6: CGFloat = hasConclusions ? (width - (162 + 64 + 54 + 52 + 76)) : 0

        let colX1 = x
        let colX2 = colX1 + colW1
        let colX3 = colX2 + colW2
        let colX4 = colX3 + colW3
        let colX5 = colX4 + colW4
        let colX6 = colX5 + colW5

        let headerH: CGFloat = 20

        func drawTableHeader(at y: CGFloat) -> CGFloat {
            let rect = drawTableHeaderBackground(in: cursor.cg, x: x, y: y, width: width, height: headerH, cornerRadius: 5)

            let ty = y + 4.5
            _ = drawText(in: cursor.cg, text: "检验项目", font: headerFont, color: inkSecondary, x: colX1 + 8, width: colW1 - 12, startY: ty)
            _ = drawText(in: cursor.cg, text: "结果", font: headerFont, color: inkSecondary, x: colX2 + 4, width: colW2 - 8, startY: ty)
            _ = drawText(in: cursor.cg, text: "单位", font: headerFont, color: inkSecondary, x: colX3 + 4, width: colW3 - 8, startY: ty)
            _ = drawText(in: cursor.cg, text: "状态", font: headerFont, color: inkSecondary, x: colX4 + 2, width: colW4 - 4, startY: ty, alignment: .center)
            _ = drawText(in: cursor.cg, text: "参考范围", font: headerFont, color: inkSecondary, x: colX5 + 4, width: colW5 - 8, startY: ty)
            if hasConclusions {
                _ = drawText(in: cursor.cg, text: "提示", font: headerFont, color: inkSecondary, x: colX6 + 4, width: colW6 - 10, startY: ty)
            }
            return rect.maxY
        }

        let firstItemH = measureLabTableRowHeight(
            itemsToPrint[0],
            colW1: colW1,
            colW2: colW2,
            colW3: colW3,
            colW5: colW5,
            colW6: colW6,
            hasConclusions: hasConclusions,
            nameFont: nameFont,
            valFont: valFont,
            cellFont: cellFont
        )
        let noteReserve: CGFloat = filterNote == nil ? 0 : 16
        cursor.ensureSpace(noteReserve + headerH + firstItemH)

        if let filterNote {
            cursor.y = drawText(
                in: cursor.cg,
                text: filterNote,
                font: noteFont,
                color: noteColor,
                x: x + 2,
                width: width - 4,
                startY: cursor.y,
                lineSpacing: 1.3
            )
            cursor.y += 4
        }

        cursor.y = drawTableHeader(at: cursor.y)

        for (index, item) in itemsToPrint.enumerated() {
            let rowH = measureLabTableRowHeight(
                item,
                colW1: colW1,
                colW2: colW2,
                colW3: colW3,
                colW5: colW5,
                colW6: colW6,
                hasConclusions: hasConclusions,
                nameFont: nameFont,
                valFont: valFont,
                cellFont: cellFont
            )
            if cursor.ensureSpace(rowH) {
                cursor.y = drawTableHeader(at: cursor.y)
            }

            let rowRect = CGRect(x: x, y: cursor.y, width: width, height: rowH)
            let bg = tableRowBackgroundColor(flag: item.flag, rowIndex: index)

            cursor.cg.saveGState()
            bg.setFill()
            UIRectFill(rowRect)
            cursor.cg.restoreGState()

            let ty = cursor.y + 4.5
            _ = drawText(
                in: cursor.cg,
                text: item.displayTitle,
                font: nameFont,
                color: inkDark,
                x: colX1 + 8,
                width: colW1 - 12,
                startY: ty,
                lineSpacing: 1.5
            )
            _ = drawText(
                in: cursor.cg,
                text: item.valueText.isEmpty ? "—" : item.valueText,
                font: item.flag.isAbnormal ? valFont : normalValFont,
                color: item.flag.isAbnormal ? item.flag.pdfTextColor : inkDark,
                x: colX2 + 4,
                width: colW2 - 8,
                startY: ty,
                lineSpacing: 1.4
            )
            _ = drawText(
                in: cursor.cg,
                text: item.unit.isEmpty ? "—" : item.unit,
                font: cellFont,
                color: inkSecondary,
                x: colX3 + 4,
                width: colW3 - 8,
                startY: ty,
                lineSpacing: 1.4
            )
            drawPillBadge(
                in: cursor.cg,
                rect: CGRect(x: colX4 + 4, y: ty - 1, width: colW4 - 8, height: 14),
                text: item.flag.pdfBadgeLabel,
                font: badgeFont,
                textColor: item.flag.pdfTextColor,
                fillColor: item.flag.pdfBadgeFillColor
            )
            _ = drawText(
                in: cursor.cg,
                text: item.referenceText.isEmpty ? "—" : item.referenceText,
                font: cellFont,
                color: inkSecondary,
                x: colX5 + 4,
                width: colW5 - 8,
                startY: ty,
                lineSpacing: 1.4
            )
            if hasConclusions {
                _ = drawText(
                    in: cursor.cg,
                    text: item.conclusion.isEmpty ? "—" : item.conclusion,
                    font: cellFont,
                    color: item.flag.isAbnormal ? item.flag.pdfTextColor : inkMuted,
                    x: colX6 + 4,
                    width: colW6 - 10,
                    startY: ty,
                    lineSpacing: 1.4
                )
            }

            drawHairline(
                in: cursor.cg,
                x: x,
                y: rowRect.maxY,
                width: width,
                color: index == itemsToPrint.count - 1 ? lineStrong : lineLight,
                lineWidth: index == itemsToPrint.count - 1 ? 0.7 : 0.45
            )
            cursor.y = rowRect.maxY
        }
    }

    private static func measureLabTableRowHeight(
        _ item: LabIndicatorItem,
        colW1: CGFloat,
        colW2: CGFloat,
        colW3: CGFloat,
        colW5: CGFloat,
        colW6: CGFloat,
        hasConclusions: Bool,
        nameFont: UIFont,
        valFont: UIFont,
        cellFont: UIFont
    ) -> CGFloat {
        let h1 = measureTextHeight(item.displayTitle, font: nameFont, width: colW1 - 12, lineSpacing: 1.5)
        let h2 = measureTextHeight(item.valueText.isEmpty ? "—" : item.valueText, font: valFont, width: colW2 - 8, lineSpacing: 1.4)
        let h3 = measureTextHeight(item.unit.isEmpty ? "—" : item.unit, font: cellFont, width: colW3 - 8, lineSpacing: 1.4)
        let h5 = measureTextHeight(item.referenceText.isEmpty ? "—" : item.referenceText, font: cellFont, width: colW5 - 8, lineSpacing: 1.4)
        let h6 = hasConclusions
            ? measureTextHeight(item.conclusion.isEmpty ? "—" : item.conclusion, font: cellFont, width: colW6 - 10, lineSpacing: 1.4)
            : 0
        return Swift.max(22, Swift.max(Swift.max(h1, h2), Swift.max(h3, Swift.max(h5, h6))) + 9)
    }

    private static func drawFindingsList(
        _ findings: [ReportFindingItem],
        x: CGFloat,
        width: CGFloat,
        cursor: PDFPageCursor
    ) {
        guard !findings.isEmpty else { return }
        let headerFont = UIFont.systemFont(ofSize: 8.6, weight: .bold)
        let idxFont = UIFont.monospacedDigitSystemFont(ofSize: 8.6, weight: .bold)
        let bodyFont = UIFont.systemFont(ofSize: 8.8, weight: .regular)
        let tagFont = UIFont.systemFont(ofSize: 8, weight: .bold)

        let idxW: CGFloat = 18
        let bodyX = x + 8 + idxW + 4
        let bodyW = width - 16 - idxW - 4

        let firstAttr = makeFindingAttributedString(findings[0], tagFont: tagFont, bodyFont: bodyFont)
        let firstH = measureAttributedHeight(firstAttr, width: bodyW)
        cursor.ensureSpace(18 + firstH + 8)

        cursor.y = drawText(
            in: cursor.cg,
            text: "检查所见（共 \(findings.count) 项）",
            font: headerFont,
            color: inkSecondary,
            x: x + 2,
            width: width - 4,
            startY: cursor.y,
            lineSpacing: 1.3
        )
        cursor.y += 4

        for (idx, finding) in findings.enumerated() {
            let attr = makeFindingAttributedString(finding, tagFont: tagFont, bodyFont: bodyFont)
            let textH = measureAttributedHeight(attr, width: bodyW)
            let rowH = textH + 7
            cursor.ensureSpace(rowH + 2)

            let rowRect = CGRect(x: x, y: cursor.y, width: width, height: rowH)
            if finding.isAbnormal {
                drawRoundedCardWithLeftAccent(
                    in: cursor.cg,
                    rect: rowRect,
                    cornerRadius: 4,
                    fillColor: softRedFill.withAlphaComponent(0.65),
                    borderColor: nil,
                    borderWidth: 0,
                    accentColor: softRedAccent.withAlphaComponent(0.75),
                    accentWidth: 2.2
                )
            }

            let idxStr = finding.indexNumber.isEmpty ? "•" : "\(finding.indexNumber)."
            _ = drawText(
                in: cursor.cg,
                text: idxStr,
                font: idxFont,
                color: finding.isAbnormal ? abnormalRed : inkMuted,
                x: x + 7,
                width: idxW,
                startY: cursor.y + 3.5,
                lineSpacing: 1.4
            )
            _ = drawAttributedString(
                attr,
                x: bodyX,
                width: bodyW,
                startY: cursor.y + 3.5
            )

            cursor.y = rowRect.maxY
            if idx < findings.count - 1 && !finding.isAbnormal {
                drawHairline(
                    in: cursor.cg,
                    x: x + 6,
                    y: cursor.y,
                    width: width - 12,
                    color: lineLight,
                    lineWidth: 0.4
                )
            }
            cursor.y += 2
        }
    }

    private static func makeFindingAttributedString(
        _ finding: ReportFindingItem,
        tagFont: UIFont,
        bodyFont: UIFont
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2.0

        let result = NSMutableAttributedString()
        if finding.isAbnormal {
            let tagAttr = NSAttributedString(
                string: "[关注] ",
                attributes: [
                    .font: tagFont,
                    .foregroundColor: abnormalRed,
                    .paragraphStyle: paragraph
                ]
            )
            result.append(tagAttr)
        }
        let bodyAttr = NSAttributedString(
            string: finding.content,
            attributes: [
                .font: bodyFont,
                .foregroundColor: inkBody,
                .paragraphStyle: paragraph
            ]
        )
        result.append(bodyAttr)
        return result
    }

    private static func drawClinicalHintsBox(
        _ hints: [String],
        x: CGFloat,
        width: CGFloat,
        cursor: PDFPageCursor
    ) {
        let titleFont = UIFont.systemFont(ofSize: 8.2, weight: .bold)
        let bodyFont = UIFont.systemFont(ofSize: 8.2, weight: .regular)
        let innerW = width - 20

        cursor.ensureSpace(28)
        cursor.y = drawText(
            in: cursor.cg,
            text: "临床意义与诊断提示原文",
            font: titleFont,
            color: inkMuted,
            x: x + 4,
            width: width - 8,
            startY: cursor.y,
            lineSpacing: 1.3
        )
        cursor.y += 3

        for hint in hints {
            let h = measureTextHeight(hint, font: bodyFont, width: innerW, lineSpacing: 1.8)
            cursor.ensureSpace(h + 8)
            let boxRect = CGRect(x: x, y: cursor.y, width: width, height: h + 8)
            cursor.cg.saveGState()
            let path = UIBezierPath(roundedRect: boxRect, cornerRadius: 4)
            zebraFill.setFill()
            path.fill()
            lineLight.setStroke()
            path.lineWidth = 0.6
            path.stroke()
            cursor.cg.restoreGState()

            _ = drawText(
                in: cursor.cg,
                text: hint,
                font: bodyFont,
                color: inkSecondary,
                x: x + 10,
                width: innerW,
                startY: cursor.y + 4,
                lineSpacing: 1.8
            )
            cursor.y = boxRect.maxY + 3
        }
    }

    // MARK: - Running Header & Footer

    private static func drawRunningHeader(in cg: CGContext, petName: String) {
        let headerY: CGFloat = 18
        _ = drawText(
            in: cg,
            text: "\(petName) · 宠物病历与检验摘要（续）",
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
            text: "\(petName) · 宠物病历摘要（随手备忘本地生成，供就诊参考）",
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

    // MARK: - Section Heading & Drawing Primitives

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

        let subW: CGFloat = subtitle == nil ? 0 : 170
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

    private static func drawRoundedCardWithLeftAccent(
        in cg: CGContext,
        rect: CGRect,
        cornerRadius: CGFloat,
        fillColor: UIColor,
        borderColor: UIColor?,
        borderWidth: CGFloat,
        accentColor: UIColor,
        accentWidth: CGFloat
    ) {
        let path = UIBezierPath(roundedRect: rect, cornerRadius: cornerRadius)
        cg.saveGState()
        fillColor.setFill()
        path.fill()
        path.addClip()
        accentColor.setFill()
        UIRectFill(CGRect(x: rect.minX, y: rect.minY, width: accentWidth, height: rect.height))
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

    private static func tableRowBackgroundColor(flag: IndicatorFlag, rowIndex: Int) -> UIColor {
        switch flag {
        case .high:
            return softRedFill.withAlphaComponent(0.65)
        case .low:
            return softBlueFill.withAlphaComponent(0.65)
        case .abnormal:
            return softAmberFill.withAlphaComponent(0.7)
        case .normal, .needsReview, .unknown:
            return rowIndex % 2 == 1 ? zebraFill : .white
        }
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

    // MARK: - Unified Text Measurement & Drawing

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
        lineSpacing: CGFloat = 1.8
    ) -> CGFloat {
        let attr = makeAttributedString(text: text, font: font, color: inkDark, lineSpacing: lineSpacing)
        return measureAttributedHeight(attr, width: width)
    }

    private static func measureAttributedHeight(_ attr: NSAttributedString, width: CGFloat) -> CGFloat {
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
        lineSpacing: CGFloat = 1.8,
        alignment: NSTextAlignment = .left
    ) -> CGFloat {
        let attr = makeAttributedString(
            text: text,
            font: font,
            color: color,
            lineSpacing: lineSpacing,
            alignment: alignment
        )
        return drawAttributedString(attr, x: x, width: width, startY: startY)
    }

    @discardableResult
    private static func drawAttributedString(
        _ attr: NSAttributedString,
        x: CGFloat,
        width: CGFloat,
        startY: CGFloat
    ) -> CGFloat {
        let safeWidth = Swift.max(10, width)
        let h = measureAttributedHeight(attr, width: safeWidth)
        let drawRect = CGRect(x: x, y: startY, width: safeWidth, height: h + 2)
        attr.draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        return startY + h
    }
}

private extension IndicatorFlag {
    var pdfBadgeLabel: String {
        switch self {
        case .normal: return "正常"
        case .high: return "↑ 偏高"
        case .low: return "↓ 偏低"
        case .abnormal: return "异常"
        case .needsReview: return "待核对"
        case .unknown: return "—"
        }
    }

    var pdfTextColor: UIColor {
        switch self {
        case .normal: return UIColor(red: 0.020, green: 0.588, blue: 0.412, alpha: 1)
        case .high: return UIColor(red: 0.863, green: 0.149, blue: 0.149, alpha: 1)
        case .low: return UIColor(red: 0.114, green: 0.306, blue: 0.847, alpha: 1)
        case .abnormal: return UIColor(red: 0.706, green: 0.325, blue: 0.035, alpha: 1)
        case .needsReview: return UIColor(red: 0.761, green: 0.255, blue: 0.047, alpha: 1)
        case .unknown: return UIColor(red: 0.392, green: 0.455, blue: 0.545, alpha: 1)
        }
    }

    var pdfBadgeFillColor: UIColor {
        switch self {
        case .normal: return UIColor(red: 0.925, green: 0.992, blue: 0.961, alpha: 1)
        case .high: return UIColor(red: 0.996, green: 0.886, blue: 0.886, alpha: 1)
        case .low: return UIColor(red: 0.859, green: 0.918, blue: 0.996, alpha: 1)
        case .abnormal: return UIColor(red: 0.996, green: 0.953, blue: 0.780, alpha: 1)
        case .needsReview: return UIColor(red: 1.0, green: 0.929, blue: 0.835, alpha: 1)
        case .unknown: return UIColor(red: 0.945, green: 0.961, blue: 0.976, alpha: 1)
        }
    }
}

private extension MedicalEventType {
    var uiColor: UIColor {
        switch self {
        case .visit: return UIColor(red: 0.145, green: 0.388, blue: 0.922, alpha: 1)
        case .checkup: return UIColor(red: 0.055, green: 0.647, blue: 0.914, alpha: 1)
        case .medication: return UIColor(red: 0.545, green: 0.361, blue: 0.965, alpha: 1)
        case .vaccineDeworm: return UIColor(red: 0.063, green: 0.725, blue: 0.506, alpha: 1)
        case .symptom: return UIColor(red: 0.961, green: 0.620, blue: 0.043, alpha: 1)
        }
    }
}

private extension MedicalReportCategory {
    var uiColor: UIColor {
        switch self {
        case .bloodMorphology: return UIColor(red: 0.863, green: 0.149, blue: 0.149, alpha: 1)
        case .immunoassay: return UIColor(red: 0.851, green: 0.467, blue: 0.024, alpha: 1)
        case .biochemistry: return UIColor(red: 0.545, green: 0.361, blue: 0.965, alpha: 1)
        case .ultrasound: return UIColor(red: 0.114, green: 0.306, blue: 0.847, alpha: 1)
        case .radiology: return UIColor(red: 0.055, green: 0.647, blue: 0.914, alpha: 1)
        case .urinalysis: return UIColor(red: 0.020, green: 0.588, blue: 0.412, alpha: 1)
        case .other: return UIColor(red: 0.392, green: 0.455, blue: 0.545, alpha: 1)
        }
    }
}

/// 一键生成与分享「PDF 病历摘要」视图
struct MedicalSummaryExportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var feedingStore: PetFeedingStore
    @ObservedObject var medicalStore: PetMedicalStore
    let petID: UUID

    @State private var options = MedicalPDFExportOptions()
    @State private var generatedData: Data? = nil
    @State private var shareURL: URL? = nil
    @State private var pdfPageCount: Int = 1
    @State private var pdfRevision: Int = 0
    /// 延迟触发的 PDF 重新生成；选项连续变化时取消上一次
    @State private var renderTask: Task<Void, Never>?
    @State private var showingFileExporter = false
    @State private var showingFullPreview = false
    @State private var statusMessage: String? = nil

    private var pet: PetProfile? {
        feedingStore.pets.first(where: { $0.id == petID })
    }

    private var defaultFilename: String {
        let name = pet?.name ?? "宠物"
        return "\(name)-病历摘要-\(PetFeedingStore.dayKey(for: Date()))"
    }

    private var formattedFileSize: String {
        guard let count = generatedData?.count else { return "" }
        return ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("摘要范围与详略") {
                    Picker("时间范围", selection: $options.timeRange) {
                        ForEach(MedicalPDFTimeRange.allCases) { item in
                            Text(item.label).tag(item)
                        }
                    }

                    Toggle("化验单包含全部正常指标", isOn: $options.includeNormalLabItems)
                    Toggle("附带临床意义 / 诊断提示原文", isOn: $options.includeClinicalHints)
                }
                .listRowBackground(AppTheme.cardBackground)

                if let shareURL {
                    Section("PDF 预览与发送") {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label("共 \(pdfPageCount) 页 · A4 病历摘要", systemImage: "doc.richtext")
                                    .appFont(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.brand)
                                Spacer()
                                if !formattedFileSize.isEmpty {
                                    Text(formattedFileSize)
                                        .appFont(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }

                            PDFKitRepresentableView(url: shareURL)
                                .id(pdfRevision)
                                .frame(height: 380)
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
                            showingFullPreview = true
                        } label: {
                            Label("全屏预览病历 PDF（共 \(pdfPageCount) 页）", systemImage: "arrow.up.left.and.arrow.down.right")
                        }

                        ShareLink(item: shareURL) {
                            Label("一键发送给医生（微信 / 隔空投送）", systemImage: "square.and.arrow.up")
                        }

                        Button {
                            showingFileExporter = true
                        } label: {
                            Label("保存到「文件」App", systemImage: "folder.badge.plus")
                        }
                    }
                    .listRowBackground(AppTheme.cardBackground)
                }

                if let statusMessage {
                    Section {
                        Text(statusMessage)
                            .appFont(.footnote)
                            .foregroundStyle(AppTheme.success)
                    }
                    .listRowBackground(AppTheme.cardBackground)
                }
            }
            .appFormSurface()
            .navigationTitle("\(pet?.name ?? "宠物") · 生成病历 PDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                regeneratePDF()
            }
            .onDisappear {
                renderTask?.cancel()
            }
            .onChange(of: options) { _, _ in
                scheduleRegeneration()
            }
            .sheet(isPresented: $showingFullPreview) {
                if let shareURL {
                    AttachmentPreviewGallerySheet(
                        title: "\(pet?.name ?? "宠物") · 病历摘要 PDF",
                        images: [],
                        pdfURL: shareURL
                    )
                }
            }
            .fileExporter(
                isPresented: $showingFileExporter,
                document: generatedData.map { MedicalPDFDocument(data: $0) },
                contentType: .pdf,
                defaultFilename: defaultFilename
            ) { result in
                if case .success = result {
                    statusMessage = "已保存 PDF 病历摘要到「文件」"
                }
            }
        }
    }

    /// 同喂食报告导出页：选项一变就整篇重画两遍会卡住界面。
    /// 改为延迟 250 毫秒再生成，期间选项再变就取消上一次
    private func scheduleRegeneration() {
        renderTask?.cancel()
        renderTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            regeneratePDF()
        }
    }

    private func regeneratePDF() {
        guard let pet else { return }
        let visits = medicalStore.visits(for: pet.id)
        let data = MedicalSummaryPDFExporter.generatePDFData(
            pet: pet,
            visits: visits,
            medicalStore: medicalStore,
            options: options
        )
        generatedData = data
        pdfPageCount = PDFDocument(data: data)?.pageCount ?? 1
        shareURL = MedicalSummaryPDFExporter.makeTemporaryPDFURL(petName: pet.name, data: data)
        pdfRevision += 1
    }
}
