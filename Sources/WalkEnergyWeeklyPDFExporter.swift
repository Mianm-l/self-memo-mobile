import UIKit

/// 本地生成单页 A4 能量结余周报 PDF（纯 UIKit UIGraphicsPDFRenderer，无第三方依赖）
enum WalkEnergyWeeklyPDFExporter {
    private static let pageWidth: CGFloat = 595.2
    private static let pageHeight: CGFloat = 841.8
    private static let marginX: CGFloat = 36
    private static let topMargin: CGFloat = 40
    private static let bottomMargin: CGFloat = 48
    private static var contentWidth: CGFloat { pageWidth - marginX * 2 }

    private static let inkColor = UIColor(red: 0.07, green: 0.09, blue: 0.15, alpha: 1)
    private static let secondaryColor = UIColor(red: 0.39, green: 0.45, blue: 0.55, alpha: 1)
    private static let brandBlue = UIColor(red: 0.145, green: 0.388, blue: 0.922, alpha: 1)
    private static let mintGreen = UIColor(red: 0.063, green: 0.725, blue: 0.506, alpha: 1)
    private static let amberOrange = UIColor(red: 0.961, green: 0.620, blue: 0.043, alpha: 1)
    private static let softFill = UIColor(red: 0.945, green: 0.957, blue: 0.980, alpha: 1)
    private static let borderColor = UIColor(red: 0.86, green: 0.88, blue: 0.92, alpha: 1)

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M/d"
        return formatter
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日 HH:mm"
        return formatter
    }()

    // MARK: - 入口

    static func generate(report: WalkEnergyWeeklyReport) -> Data {
        let pageRect = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: "\(report.petName) 能量结余周报",
            kCGPDFContextAuthor as String: "随手备忘 MouseMemo"
        ]
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect, format: format)
        return renderer.pdfData { ctx in
            ctx.beginPage()
            var y: CGFloat = topMargin
            let cg = ctx.cgContext

            // 标题
            y += drawText(
                "能量结余周报",
                x: marginX, y: y, width: contentWidth,
                font: .systemFont(ofSize: 22, weight: .bold), color: inkColor
            )
            y += 4
            let rangeText = "\(report.petName) · \(dayFormatter.string(from: report.periodStart)) – \(dayFormatter.string(from: report.periodEnd))（不含今天）"
            y += drawText(
                rangeText,
                x: marginX, y: y, width: contentWidth,
                font: .systemFont(ofSize: 11, weight: .regular), color: secondaryColor
            )
            y += 2
            y += drawText(
                "生成时间：\(dateTimeFormatter.string(from: report.generatedAt)) · 数据完整 \(report.validDayCount)/\(report.days.count) 天",
                x: marginX, y: y, width: contentWidth,
                font: .systemFont(ofSize: 9, weight: .regular), color: secondaryColor
            )
            y += 12

            // 结论框
            let conclusionHeight = textHeight(
                report.summarySentence,
                width: contentWidth - 24,
                font: .systemFont(ofSize: 11, weight: .medium)
            ) + 20
            let conclusionRect = CGRect(x: marginX, y: y, width: contentWidth, height: conclusionHeight)
            let conclusionPath = UIBezierPath(roundedRect: conclusionRect, cornerRadius: 8)
            softFill.setFill()
            conclusionPath.fill()
            borderColor.setStroke()
            conclusionPath.lineWidth = 0.6
            conclusionPath.stroke()
            _ = drawText(
                report.summarySentence,
                x: marginX + 12, y: y + 10, width: contentWidth - 24,
                font: .systemFont(ofSize: 11, weight: .medium), color: inkColor
            )
            y += conclusionHeight + 14

            // 摄入与消耗
            y = drawSectionTitle("摄入与消耗", y: y)
            let tileWidth = (contentWidth - 20) / 3
            let tileHeight: CGFloat = 46
            let tiles: [(String, String, UIColor)] = [
                ("累计摄入", report.totalIntakeKcal.map(kcalText) ?? "—", inkColor),
                ("累计消耗", report.totalSpendKcal.map(kcalText) ?? "—", inkColor),
                ("累计结余", report.totalBalanceKcal.map(WalkEnergyWeeklyReport.signedKcal) ?? "—", balanceColor(report.totalBalanceKcal))
            ]
            for (index, tile) in tiles.enumerated() {
                let rect = CGRect(x: marginX + CGFloat(index) * (tileWidth + 10), y: y, width: tileWidth, height: tileHeight)
                let path = UIBezierPath(roundedRect: rect, cornerRadius: 8)
                softFill.setFill()
                path.fill()
                _ = drawText(tile.0, x: rect.minX + 10, y: rect.minY + 8, width: rect.width - 20,
                             font: .systemFont(ofSize: 9, weight: .regular), color: secondaryColor)
                _ = drawText(tile.1, x: rect.minX + 10, y: rect.minY + 22, width: rect.width - 20,
                             font: .systemFont(ofSize: 13, weight: .semibold), color: tile.2)
            }
            y += tileHeight + 10

            if let totalRER = report.totalRERKcal,
               let totalActivity = report.totalActivityKcal,
               let totalWalkDelta = report.totalWalkDeltaKcal {
                y = drawKeyValueRow("静息消耗（RER）", kcalText(totalRER), y: y)
                y = drawKeyValueRow("日常活动（室内低活动与基线遛狗）", kcalText(totalActivity), y: y)
                y = drawKeyValueRow("遛狗偏离基线", WalkEnergyWeeklyReport.signedKcal(totalWalkDelta), y: y)
            }
            y = drawKeyValueRow("折算体重变化", report.estimatedWeightChangeKg.map { "\(WeightFormat.signedKg($0)) kg" } ?? "—", y: y)
            var actualText = report.actualWeightChangeKg.map { "\(WeightFormat.signedKg($0)) kg" } ?? "—"
            if let agree = report.directionsAgree {
                actualText += agree ? "（与结余方向一致）" : "（与结余方向不一致）"
            }
            y = drawKeyValueRow("实际体重变化", actualText, y: y)
            if let maintenance = report.maintenanceIntakeKcal {
                let maintenanceText = report.isCalibrated
                    ? "约 \(Int(maintenance.rounded())) kcal（\(String(format: "%.2f", report.maintenanceFactor))×RER，基准 \(String(format: "%.2f", report.baseMaintenanceFactor)) \(String(format: "%+.2f", report.calibrationK))，已校准）"
                    : "约 \(Int(maintenance.rounded())) kcal（\(String(format: "%.2f", report.maintenanceFactor))×RER，未校准，按档案/默认系数）"
                y = drawKeyValueRow("维持摄入估计", maintenanceText, y: y)
            }
            y = drawKeyValueRow("遛狗系数", report.isCalibrated
                ? String(format: "%.2f（已校准）", report.walkCoefficient)
                : String(format: "%.2f（数据不足，用先验）", report.walkCoefficient), y: y)
            y += 10

            // 遛狗概览
            y = drawSectionTitle("遛狗概览", y: y)
            let walkLines: [String] = [
                "次数：\(report.walkCount) 次 · 总时长：\(WalkFormat.duration(report.walkDurationSeconds)) · 总距离：\(WalkActivityAnalyzer.distanceText(report.walkDistanceM))",
                "上周：\(report.previousWalkCount) 次 · \(WalkActivityAnalyzer.distanceText(report.previousWalkDistanceM)) · \(WalkFormat.duration(report.previousWalkDurationSeconds))"
                    + (report.walkDistanceChangeRatio.map { ratio -> String in
                        let percent = ratio * 100
                        return abs(percent) < 1 ? " · 距离与上周持平" : String(format: " · 距离比上周 %+.0f%%", percent)
                    } ?? ""),
                report.walkKcalLow.flatMap { low in
                    report.walkKcalHigh.map { high in "粗估消耗：≈ \(rangeKcalText(low: low, high: high))" }
                } ?? "粗估消耗：—"
            ]
            for line in walkLines {
                y += drawText(line, x: marginX, y: y, width: contentWidth,
                              font: .systemFont(ofSize: 10, weight: .regular), color: inkColor)
                y += 2
            }
            y += 12

            // 每日明细
            y = drawSectionTitle("每日明细", y: y)
            let columns: [(String, CGFloat, CGFloat)] = [
                ("日期", marginX, 50),
                ("摄入", marginX + 60, 78),
                ("消耗", marginX + 148, 78),
                ("结余", marginX + 236, 90),
                ("遛狗", marginX + 336, 80),
            ]
            for column in columns {
                _ = drawText(column.0, x: column.1, y: y, width: column.2,
                             font: .systemFont(ofSize: 9, weight: .semibold), color: secondaryColor)
            }
            y += 16
            cg.setStrokeColor(borderColor.cgColor)
            cg.setLineWidth(0.5)
            cg.move(to: CGPoint(x: marginX, y: y - 4))
            cg.addLine(to: CGPoint(x: marginX + contentWidth, y: y - 4))
            cg.strokePath()
            for day in report.days {
                if y > pageHeight - bottomMargin - 16 { break }
                let rowColor = balanceColor(day.balanceKcal)
                _ = drawText(dayFormatter.string(from: day.date), x: marginX, y: y, width: 50,
                             font: .systemFont(ofSize: 9, weight: .medium), color: inkColor)
                _ = drawText(day.intakeKcal.map(kcalText) ?? "—", x: marginX + 60, y: y, width: 78,
                             font: .systemFont(ofSize: 9, weight: .regular), color: inkColor)
                _ = drawText(kcalText(day.spendKcal), x: marginX + 148, y: y, width: 78,
                             font: .systemFont(ofSize: 9, weight: .regular), color: inkColor)
                _ = drawText(day.balanceKcal.map(WalkEnergyWeeklyReport.signedKcal) ?? "—", x: marginX + 236, y: y, width: 90,
                             font: .systemFont(ofSize: 9, weight: .semibold), color: rowColor)
                _ = drawText(day.walkDistanceKm.map { String(format: "%.2f km", $0) } ?? "—", x: marginX + 336, y: y, width: 80,
                             font: .systemFont(ofSize: 9, weight: .regular), color: inkColor)
                y += 16
            }

            // 免责说明
            let note = "这是估算，误差可能在 10% 以上，只看趋势不看单日。摄入未记录的日子不参与校准。"
            _ = drawText(note, x: marginX, y: pageHeight - bottomMargin + 6, width: contentWidth,
                         font: .systemFont(ofSize: 8, weight: .regular), color: secondaryColor)
        }
    }

    static func makeTemporaryURL(report: WalkEnergyWeeklyReport, data: Data) -> URL? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MouseMemoWalkEnergyReport", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        let safeName = report.petName
            .components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t"))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = safeName.isEmpty ? "宠物" : safeName
        let endKey = PetFeedingStore.dayKey(for: report.periodEnd)
        let url = dir.appendingPathComponent("\(base)-能量结余周报-\(endKey).pdf")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    // MARK: - 绘制辅助

    @discardableResult
    private static func drawText(
        _ text: String,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        font: UIFont,
        color: UIColor
    ) -> CGFloat {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let height = textHeight(text, width: width, font: font)
        string.draw(
            with: CGRect(x: x, y: y, width: width, height: height),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        return height
    }

    private static func textHeight(_ text: String, width: CGFloat, font: UIFont) -> CGFloat {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: paragraph
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let rect = string.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        return ceil(rect.height)
    }

    private static func drawSectionTitle(_ title: String, y: CGFloat) -> CGFloat {
        let height = drawText(
            title,
            x: marginX, y: y, width: contentWidth,
            font: .systemFont(ofSize: 12, weight: .bold), color: brandBlue
        )
        return y + height + 6
    }

    private static func drawKeyValueRow(_ title: String, _ value: String, y: CGFloat) -> CGFloat {
        _ = drawText(title, x: marginX, y: y, width: 160,
                     font: .systemFont(ofSize: 10, weight: .regular), color: secondaryColor)
        _ = drawText(value, x: marginX + 170, y: y, width: contentWidth - 170,
                     font: .systemFont(ofSize: 10, weight: .semibold), color: inkColor)
        return y + 17
    }

    private static func kcalText(_ value: Double) -> String {
        "\(Int(value.rounded())) kcal"
    }

    private static func rangeKcalText(low: Double, high: Double) -> String {
        let lowInt = Int(low.rounded())
        let highInt = Int(high.rounded())
        return lowInt == highInt ? "\(lowInt) kcal" : "\(lowInt)–\(highInt) kcal"
    }

    private static func balanceColor(_ value: Double?) -> UIColor {
        guard let value else { return secondaryColor }
        if value > 20 { return mintGreen }
        if value < -20 { return amberOrange }
        return inkColor
    }
}
