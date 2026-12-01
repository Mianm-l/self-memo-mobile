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

/// 本地生成供宠物医生阅览的 A4 病历摘要 PDF（纯 UIKit UIGraphicsPDFRenderer 绘制，无第三方依赖）
enum MedicalSummaryPDFExporter {

    private static let pageWidth: CGFloat = 595.2   // A4 72dpi
    private static let pageHeight: CGFloat = 841.8
    private static let marginX: CGFloat = 38
    private static let topMargin: CGFloat = 44
    private static let bottomMargin: CGFloat = 44
    private static var contentWidth: CGFloat { pageWidth - marginX * 2 }

    private static let primaryBlue = UIColor(red: 0.145, green: 0.388, blue: 0.922, alpha: 1) // #2563EB
    private static let coralRed = UIColor(red: 0.937, green: 0.267, blue: 0.267, alpha: 1)    // #EF4444
    private static let amberOrange = UIColor(red: 0.851, green: 0.467, blue: 0.024, alpha: 1) // #D97706
    private static let darkText = UIColor(white: 0.12, alpha: 1)
    private static let mutedText = UIColor(white: 0.42, alpha: 1)
    private static let borderColor = UIColor(white: 0.86, alpha: 1)
    private static let lightFill = UIColor(white: 0.96, alpha: 1)

    private final class PDFPageCursor {
        let context: UIGraphicsPDFRendererContext
        let petName: String
        var pageNumber: Int = 0
        var y: CGFloat = MedicalSummaryPDFExporter.topMargin

        var cg: CGContext { context.cgContext }

        init(context: UIGraphicsPDFRendererContext, petName: String) {
            self.context = context
            self.petName = petName
        }

        func beginPage() {
            context.beginPage()
            pageNumber += 1
            y = MedicalSummaryPDFExporter.topMargin
            MedicalSummaryPDFExporter.drawRunningFooter(in: cg, pageNumber: pageNumber, petName: petName)
        }

        func ensureSpace(_ requiredHeight: CGFloat) {
            if y + requiredHeight > MedicalSummaryPDFExporter.pageHeight - MedicalSummaryPDFExporter.bottomMargin {
                beginPage()
            }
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

        let pageRect = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: "\(pet.name) 宠物病历摘要",
            kCGPDFContextAuthor as String: "随手备忘 MouseMemo"
        ]
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect, format: format)

        let data = renderer.pdfData { ctx in
            let cursor = PDFPageCursor(context: ctx, petName: pet.name)
            cursor.beginPage()

            // 1. 封面页头：宠物档案摘要块
            cursor.y = drawPetHeaderBanner(
                in: cursor.cg,
                pet: pet,
                options: options,
                visitCount: filteredVisits.count,
                reportCount: filteredVisits.reduce(0) { $0 + medicalStore.reports(forVisit: $1.id).count } + standaloneReports.count,
                startY: cursor.y
            )
            cursor.y += 14

            // 2. 慢性关注、过敏史、当前在用药物与待办提醒汇总
            let activeMeds = medicalStore.activeMedications(for: pet.id)
            let upcoming = medicalStore.upcomingRemindersSummary(for: pet.id)
            if !pet.chronicConditions.isEmpty || !pet.allergies.isEmpty || !activeMeds.isEmpty || !upcoming.isEmpty {
                let overviewLines = buildOverviewLines(
                    pet: pet,
                    activeMeds: activeMeds,
                    upcoming: upcoming
                )
                let boxHeight = measureBoxedListHeight(title: "长期健康关注与近期安排", lines: overviewLines)
                cursor.ensureSpace(boxHeight + 10)
                cursor.y = drawBoxedList(
                    in: cursor.cg,
                    title: "长期健康关注与近期安排",
                    lines: overviewLines,
                    accentColor: amberOrange,
                    startY: cursor.y
                )
                cursor.y += 14
            }

            // 3. 近期异常指标跨时间对比汇总
            let multiPointAbnormal = medicalStore.labTrendSeries(for: pet.id).filter {
                $0.hasAbnormalLatest || $0.hasMultiplePoints
            }
            if !multiPointAbnormal.isEmpty {
                let topSeries = Array(multiPointAbnormal.prefix(12))
                cursor.ensureSpace(64)
                cursor.y = drawSectionHeading(in: cursor.cg, title: "重点检验指标汇总", startY: cursor.y)
                for series in topSeries {
                    let rowHeight = measureTrendSummaryRowHeight(series)
                    cursor.ensureSpace(rowHeight + 4)
                    cursor.y = drawTrendSummaryRow(in: cursor.cg, series: series, startY: cursor.y)
                }
                cursor.y += 12
            }

            // 4. 按时间倒序的就诊与检测报告明细
            if filteredVisits.isEmpty && standaloneReports.isEmpty {
                cursor.ensureSpace(44)
                cursor.y = drawParagraph(
                    in: cursor.cg,
                    text: "所选时间范围内暂无就诊或检测报告记录。",
                    font: .systemFont(ofSize: 10.5),
                    color: mutedText,
                    x: marginX,
                    width: contentWidth,
                    startY: cursor.y
                )
            } else {
                cursor.ensureSpace(40)
                cursor.y = drawSectionHeading(in: cursor.cg, title: "就诊与检测报告时间线", startY: cursor.y)

                for visit in filteredVisits {
                    let attachedReports = medicalStore.reports(forVisit: visit.id)
                    let headerHeight = measureVisitHeaderHeight(visit)
                    cursor.ensureSpace(headerHeight + 24)
                    drawVisitBlock(visit: visit, cursor: cursor)

                    for report in attachedReports {
                        drawReportBlock(report: report, options: options, cursor: cursor)
                    }
                    cursor.y += 10
                }

                for report in standaloneReports {
                    drawReportBlock(report: report, options: options, cursor: cursor)
                    cursor.y += 8
                }
            }
        }

        return data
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

    // MARK: - Drawing Blocks

    private static func drawPetHeaderBanner(
        in cg: CGContext,
        pet: PetProfile,
        options: MedicalPDFExportOptions,
        visitCount: Int,
        reportCount: Int,
        startY: CGFloat
    ) -> CGFloat {
        var metaParts: [String] = [pet.species.label]
        if pet.sex != .unknown { metaParts.append(pet.sex.label) }
        if let age = pet.displayAgeText { metaParts.append("年龄 \(age)") }
        if !pet.breed.isEmpty { metaParts.append(pet.breed) }
        metaParts.append("体重 \(PetFeedingStore.formatDecimal(pet.weightKg)) kg")

        let titleStr = "\(pet.name) · 宠物病历与检验摘要"
        let subStr = metaParts.joined(separator: "  |  ")
        let statsStr = "范围：\(options.timeRange.label)   共 \(visitCount) 次就诊记录 / \(reportCount) 份检测报告   生成时间：\(PetMedicalStore.formatDateTime(Date()))"

        let boxRect = CGRect(x: marginX, y: startY, width: contentWidth, height: 74)
        cg.saveGState()
        let path = UIBezierPath(roundedRect: boxRect, cornerRadius: 8)
        primaryBlue.withAlphaComponent(0.08).setFill()
        path.fill()
        primaryBlue.withAlphaComponent(0.28).setStroke()
        path.lineWidth = 1
        path.stroke()
        cg.restoreGState()

        var y = startY + 11
        y = drawParagraph(
            in: cg,
            text: titleStr,
            font: .boldSystemFont(ofSize: 15),
            color: primaryBlue,
            x: marginX + 12,
            width: contentWidth - 24,
            startY: y
        )
        y += 3
        y = drawParagraph(
            in: cg,
            text: subStr,
            font: .systemFont(ofSize: 10, weight: .medium),
            color: darkText,
            x: marginX + 12,
            width: contentWidth - 24,
            startY: y
        )
        y += 2
        _ = drawParagraph(
            in: cg,
            text: statsStr,
            font: .systemFont(ofSize: 8.5),
            color: mutedText,
            x: marginX + 12,
            width: contentWidth - 24,
            startY: y
        )
        return boxRect.maxY
    }

    private static func buildOverviewLines(
        pet: PetProfile,
        activeMeds: [MedicationEntry],
        upcoming: [(visitID: UUID, title: String, date: Date, linkedReminderID: String?)]
    ) -> [String] {
        var lines: [String] = []
        if !pet.allergies.isEmpty {
            lines.append("过敏 / 忌口：\(pet.allergies.joined(separator: "、"))")
        }
        if !pet.chronicConditions.isEmpty {
            lines.append("慢性关注 / 既往史：\(pet.chronicConditions.joined(separator: "、"))")
        }
        if !activeMeds.isEmpty {
            let medTexts = activeMeds.map { med in
                med.summaryLine.isEmpty ? med.displayNameWithBrand : "\(med.displayNameWithBrand)（\(med.summaryLine)）"
            }
            lines.append("当前在用药物：\(medTexts.joined(separator: "；"))")
        }
        if !upcoming.isEmpty {
            let planTexts = upcoming.prefix(4).map {
                "\(PetMedicalStore.formatDate($0.date)) \($0.title)"
            }
            lines.append("近期复诊 / 预防计划：\(planTexts.joined(separator: "；"))")
        }
        return lines
    }

    private static func measureBoxedListHeight(title: String, lines: [String]) -> CGFloat {
        var total: CGFloat = 28
        for line in lines {
            total += measureTextHeight(line, font: .systemFont(ofSize: 9.5), width: contentWidth - 24) + 3
        }
        return total + 8
    }

    private static func drawBoxedList(
        in cg: CGContext,
        title: String,
        lines: [String],
        accentColor: UIColor,
        startY: CGFloat
    ) -> CGFloat {
        let height = measureBoxedListHeight(title: title, lines: lines)
        let boxRect = CGRect(x: marginX, y: startY, width: contentWidth, height: height)

        cg.saveGState()
        let path = UIBezierPath(roundedRect: boxRect, cornerRadius: 6)
        accentColor.withAlphaComponent(0.06).setFill()
        path.fill()
        accentColor.withAlphaComponent(0.25).setStroke()
        path.lineWidth = 0.8
        path.stroke()
        cg.restoreGState()

        var y = startY + 8
        y = drawParagraph(
            in: cg,
            text: title,
            font: .boldSystemFont(ofSize: 10.5),
            color: accentColor,
            x: marginX + 12,
            width: contentWidth - 24,
            startY: y
        )
        y += 4
        for line in lines {
            y = drawParagraph(
                in: cg,
                text: "• \(line)",
                font: .systemFont(ofSize: 9.5),
                color: darkText,
                x: marginX + 12,
                width: contentWidth - 24,
                startY: y
            )
            y += 3
        }
        return boxRect.maxY
    }

    private static func drawSectionHeading(in cg: CGContext, title: String, startY: CGFloat) -> CGFloat {
        let y = drawParagraph(
            in: cg,
            text: title,
            font: .boldSystemFont(ofSize: 12),
            color: primaryBlue,
            x: marginX,
            width: contentWidth,
            startY: startY
        )
        cg.saveGState()
        cg.setStrokeColor(primaryBlue.withAlphaComponent(0.35).cgColor)
        cg.setLineWidth(1)
        cg.move(to: CGPoint(x: marginX, y: y + 3))
        cg.addLine(to: CGPoint(x: marginX + contentWidth, y: y + 3))
        cg.strokePath()
        cg.restoreGState()
        return y + 10
    }

    private static func measureTrendSummaryRowHeight(_ series: LabTrendSeries) -> CGFloat {
        let summary = trendRowSummaryText(series)
        return Swift.max(18, measureTextHeight(summary, font: .systemFont(ofSize: 9), width: contentWidth - 150) + 6)
    }

    private static func trendRowSummaryText(_ series: LabTrendSeries) -> String {
        let recentPoints = series.points.suffix(4).map { pt -> String in
            let flagSuffix = pt.flag == .high ? "↑" : (pt.flag == .low ? "↓" : "")
            return "\(PetMedicalStore.formatShortDate(pt.date)): \(pt.valueText)\(flagSuffix)"
        }
        let unitText = series.unit.isEmpty ? "" : " (\(series.unit))"
        let refText = series.latestPoint?.referenceText.isEmpty == false ? "  [参考 \(series.latestPoint?.referenceText ?? "")]" : ""
        return recentPoints.joined(separator: "  →  ") + unitText + refText
    }

    private static func drawTrendSummaryRow(in cg: CGContext, series: LabTrendSeries, startY: CGFloat) -> CGFloat {
        let nameColor = series.hasAbnormalLatest ? coralRed : darkText
        _ = drawParagraph(
            in: cg,
            text: series.displayName,
            font: .systemFont(ofSize: 9, weight: .semibold),
            color: nameColor,
            x: marginX + 4,
            width: 140,
            startY: startY
        )
        let rightY = drawParagraph(
            in: cg,
            text: trendRowSummaryText(series),
            font: .systemFont(ofSize: 9),
            color: darkText,
            x: marginX + 148,
            width: contentWidth - 152,
            startY: startY
        )
        cg.saveGState()
        cg.setStrokeColor(borderColor.cgColor)
        cg.setLineWidth(0.5)
        cg.move(to: CGPoint(x: marginX, y: rightY + 3))
        cg.addLine(to: CGPoint(x: marginX + contentWidth, y: rightY + 3))
        cg.strokePath()
        cg.restoreGState()
        return rightY + 6
    }

    private static func measureVisitHeaderHeight(_ visit: MedicalVisit) -> CGFloat {
        var h: CGFloat = 24
        if !visit.symptoms.isEmpty { h += 14 }
        if !visit.diagnosis.isEmpty { h += 14 }
        return h
    }

    private static func drawVisitBlock(
        visit: MedicalVisit,
        cursor: PDFPageCursor
    ) {
        let headerText = "\(PetMedicalStore.formatDate(visit.visitDate))  [\(visit.eventType.label)]  \(visit.title)"
        let metaText = [
            visit.hospitalName.isEmpty ? nil : "医院：\(visit.hospitalName)",
            visit.doctorName.isEmpty ? nil : "医生：\(visit.doctorName)"
        ].compactMap { $0 }.joined(separator: "  ·  ")

        let headerH = measureTextHeight(headerText, font: .boldSystemFont(ofSize: 11), width: contentWidth - 16)
        let metaH = metaText.isEmpty ? 0 : measureTextHeight(metaText, font: .systemFont(ofSize: 9), width: contentWidth - 16) + 2
        cursor.ensureSpace(headerH + metaH + 14)

        let bannerRect = CGRect(x: marginX, y: cursor.y, width: contentWidth, height: headerH + metaH + 10)
        cursor.cg.saveGState()
        lightFill.setFill()
        UIBezierPath(roundedRect: bannerRect, cornerRadius: 5).fill()
        cursor.cg.restoreGState()

        cursor.y += 5
        cursor.y = drawParagraph(
            in: cursor.cg,
            text: headerText,
            font: .boldSystemFont(ofSize: 11),
            color: darkText,
            x: marginX + 8,
            width: contentWidth - 16,
            startY: cursor.y
        )
        if !metaText.isEmpty {
            cursor.y += 2
            cursor.y = drawParagraph(
                in: cursor.cg,
                text: metaText,
                font: .systemFont(ofSize: 9),
                color: mutedText,
                x: marginX + 8,
                width: contentWidth - 16,
                startY: cursor.y
            )
        }
        cursor.y = bannerRect.maxY + 5

        let detailPairs: [(String, String)] = [
            ("主诉症状", visit.symptoms),
            ("诊断结论", visit.diagnosis),
            ("医嘱处置", visit.treatmentPlan),
            ("用药方案", visit.medications.map { m in
                let detail = m.summaryLine.isEmpty ? "" : "（\(m.summaryLine)）"
                return "\(m.displayNameWithBrand)\(detail)\(m.isOngoing ? "[在用]" : "")"
            }.joined(separator: "；")),
            ("预防记录", visit.preventive.map { prev in
                let meta = prev.detailMetaSummary.isEmpty ? "" : "（\(prev.detailMetaSummary)）"
                let nextStr = prev.nextDueDate.map { "，下次 \(PetMedicalStore.formatDate($0))" } ?? ""
                return "\(prev.displayHeadline)\(meta)\(nextStr)"
            } ?? ""),
            ("复诊计划", visit.followUpDate.map {
                "\(PetMedicalStore.formatDate($0)) \(visit.followUpNote)"
            } ?? ""),
            ("备注", visit.note)
        ]

        for (label, value) in detailPairs where !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let line = "\(label)：\(value)"
            let h = measureTextHeight(line, font: .systemFont(ofSize: 9.5), width: contentWidth - 12)
            cursor.ensureSpace(h + 4)
            cursor.y = drawParagraph(
                in: cursor.cg,
                text: line,
                font: .systemFont(ofSize: 9.5),
                color: darkText,
                x: marginX + 8,
                width: contentWidth - 12,
                startY: cursor.y
            )
            cursor.y += 3
        }
    }

    private static func drawReportBlock(
        report: MedicalReport,
        options: MedicalPDFExportOptions,
        cursor: PDFPageCursor
    ) {
        cursor.y += 2
        let reportTitle = "▸ \(report.title)（\(PetMedicalStore.formatDateTime(report.reportDate)) · \(report.summaryBadgeText)）"
        let titleH = measureTextHeight(reportTitle, font: .boldSystemFont(ofSize: 10), width: contentWidth - 16)
        cursor.ensureSpace(titleH + 14)

        cursor.y = drawParagraph(
            in: cursor.cg,
            text: reportTitle,
            font: .boldSystemFont(ofSize: 10),
            color: primaryBlue,
            x: marginX + 10,
            width: contentWidth - 16,
            startY: cursor.y
        )
        cursor.y += 3

        // 检查印象
        if !report.impressions.isEmpty {
            for (idx, imp) in report.impressions.enumerated() {
                let text = "检查印象 \(idx + 1)：\(imp)"
                let h = measureTextHeight(text, font: .systemFont(ofSize: 9.2, weight: .semibold), width: contentWidth - 22)
                cursor.ensureSpace(h + 3)
                cursor.y = drawParagraph(
                    in: cursor.cg,
                    text: text,
                    font: .systemFont(ofSize: 9.2, weight: .semibold),
                    color: amberOrange,
                    x: marginX + 16,
                    width: contentWidth - 22,
                    startY: cursor.y
                )
                cursor.y += 2
            }
        }

        // 定量指标表
        if !report.labItems.isEmpty {
            let itemsToPrint = options.includeNormalLabItems
                ? report.labItems
                : (report.abnormalLabItems.isEmpty ? Array(report.labItems.prefix(6)) : report.abnormalLabItems)

            if !options.includeNormalLabItems && !report.abnormalLabItems.isEmpty && report.labItems.count > report.abnormalLabItems.count {
                let hint = "仅列 \(report.abnormalLabItems.count) 项异常指标（总计 \(report.labItems.count) 项，其余正常）"
                cursor.ensureSpace(14)
                cursor.y = drawParagraph(
                    in: cursor.cg,
                    text: hint,
                    font: .systemFont(ofSize: 8.5),
                    color: mutedText,
                    x: marginX + 16,
                    width: contentWidth - 22,
                    startY: cursor.y
                )
                cursor.y += 2
            }

            for item in itemsToPrint {
                let flagTag = item.flag == .high ? "↑偏高" : (item.flag == .low ? "↓偏低" : (item.flag == .abnormal ? "异常" : item.flag.shortBadge))
                let refPart = item.referenceText.isEmpty ? "" : "（参考 \(item.referenceText)）"
                let concPart = item.conclusion.isEmpty ? "" : " · \(item.conclusion)"
                let rowLine = "\(item.displayTitle)：\(item.valueText) \(item.unit) [\(flagTag)]\(refPart)\(concPart)"
                let h = measureTextHeight(rowLine, font: .systemFont(ofSize: 9), width: contentWidth - 24)
                cursor.ensureSpace(h + 3)
                cursor.y = drawParagraph(
                    in: cursor.cg,
                    text: rowLine,
                    font: .systemFont(ofSize: 9, weight: item.flag.isAbnormal ? .semibold : .regular),
                    color: item.flag.isAbnormal ? item.flag.uiColor : darkText,
                    x: marginX + 18,
                    width: contentWidth - 24,
                    startY: cursor.y
                )
                cursor.y += 2
            }
        }

        // 检查所见（如超声各器官所见）
        if !report.findings.isEmpty {
            for finding in report.findings {
                let prefix = finding.indexNumber.isEmpty ? "" : "\(finding.indexNumber). "
                let line = "\(prefix)\(finding.content)"
                let h = measureTextHeight(line, font: .systemFont(ofSize: 8.8), width: contentWidth - 24)
                cursor.ensureSpace(h + 3)
                cursor.y = drawParagraph(
                    in: cursor.cg,
                    text: line,
                    font: .systemFont(ofSize: 8.8, weight: finding.isAbnormal ? .semibold : .regular),
                    color: finding.isAbnormal ? coralRed : darkText,
                    x: marginX + 18,
                    width: contentWidth - 24,
                    startY: cursor.y
                )
                cursor.y += 2
            }
        }

        if options.includeClinicalHints && !report.clinicalHints.isEmpty {
            for hint in report.clinicalHints {
                let h = measureTextHeight(hint, font: .systemFont(ofSize: 8.3), width: contentWidth - 24)
                cursor.ensureSpace(h + 3)
                cursor.y = drawParagraph(
                    in: cursor.cg,
                    text: hint,
                    font: .systemFont(ofSize: 8.3),
                    color: mutedText,
                    x: marginX + 18,
                    width: contentWidth - 24,
                    startY: cursor.y
                )
                cursor.y += 2
            }
        }

        cursor.y += 4
    }

    private static func drawRunningFooter(in cg: CGContext, pageNumber: Int, petName: String) {
        let footerY = pageHeight - 28
        cg.saveGState()
        cg.setStrokeColor(borderColor.cgColor)
        cg.setLineWidth(0.5)
        cg.move(to: CGPoint(x: marginX, y: footerY - 5))
        cg.addLine(to: CGPoint(x: marginX + contentWidth, y: footerY - 5))
        cg.strokePath()
        cg.restoreGState()

        _ = drawParagraph(
            in: cg,
            text: "\(petName) · 宠物病历摘要（本地生成，供就诊参考）",
            font: .systemFont(ofSize: 8),
            color: mutedText,
            x: marginX,
            width: contentWidth - 60,
            startY: footerY
        )
        let pageLabel = "第 \(pageNumber) 页"
        let pAttr = NSAttributedString(
            string: pageLabel,
            attributes: [.font: UIFont.systemFont(ofSize: 8), .foregroundColor: mutedText]
        )
        let pSize = pAttr.size()
        pAttr.draw(at: CGPoint(x: marginX + contentWidth - pSize.width, y: footerY))
    }

    // MARK: - Text Layout Helpers

    private static func measureTextHeight(_ text: String, font: UIFont, width: CGFloat) -> CGFloat {
        let attr = NSAttributedString(string: text, attributes: [.font: font])
        let rect = attr.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        return ceil(rect.height)
    }

    @discardableResult
    private static func drawParagraph(
        in cg: CGContext,
        text: String,
        font: UIFont,
        color: UIColor,
        x: CGFloat,
        width: CGFloat,
        startY: CGFloat
    ) -> CGFloat {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 1.8
        let attr = NSAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: paragraph
            ]
        )
        let measured = attr.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        let drawRect = CGRect(x: x, y: startY, width: width, height: ceil(measured.height) + 1)
        attr.draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        return drawRect.maxY
    }
}

private extension IndicatorFlag {
    var uiColor: UIColor {
        switch self {
        case .normal: return UIColor(red: 0.063, green: 0.725, blue: 0.506, alpha: 1)
        case .high: return UIColor(red: 0.937, green: 0.267, blue: 0.267, alpha: 1)
        case .low: return UIColor(red: 0.145, green: 0.388, blue: 0.922, alpha: 1)
        case .abnormal: return UIColor(red: 0.851, green: 0.467, blue: 0.024, alpha: 1)
        case .needsReview: return UIColor(red: 0.976, green: 0.451, blue: 0.086, alpha: 1)
        case .unknown: return UIColor(white: 0.42, alpha: 1)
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
    @State private var pdfRevision: Int = 0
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

                if let shareURL {
                    Section("PDF 预览与发送") {
                        PDFKitRepresentableView(url: shareURL)
                            .id(pdfRevision)
                            .frame(height: 290)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(Color(uiColor: .separator).opacity(0.4), lineWidth: 0.8)
                            )

                        Button {
                            showingFullPreview = true
                        } label: {
                            Label("全屏预览病历 PDF", systemImage: "arrow.up.left.and.arrow.down.right")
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
                }

                if let statusMessage {
                    Section {
                        Text(statusMessage)
                            .font(.footnote)
                            .foregroundStyle(Color(hex: "#10B981"))
                    }
                }
            }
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
            .onChange(of: options) { _, _ in
                regeneratePDF()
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
        shareURL = MedicalSummaryPDFExporter.makeTemporaryPDFURL(petName: pet.name, data: data)
        pdfRevision += 1
    }
}
