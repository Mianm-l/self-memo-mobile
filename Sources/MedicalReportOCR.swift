import Foundation
import ImageIO
import PDFKit
import SwiftUI
import UIKit
import Vision
import VisionKit

/// 扫描或导入检测报告后得到的草稿结构（供校对工作台确认与编辑后保存）
struct ScannedMedicalReportDraft {
    var title: String = ""
    var category: MedicalReportCategory = .other
    var hospitalName: String = ""
    var reportNumber: String = ""
    var sampleType: String = ""
    var doctorName: String = ""
    var reportDate: Date? = nil
    var detectedPetName: String = ""
    var detectedPetSpecies: PetSpecies? = nil
    var detectedPetAge: String = ""
    var detectedPetSex: PetSex? = nil
    var labItems: [LabIndicatorItem] = []
    var findings: [ReportFindingItem] = []
    var impressions: [String] = []
    var clinicalHints: [String] = []
    var rawText: String = ""
    var sourceImages: [UIImage] = []
    var sourcePDFURL: URL? = nil
    var pdfPageCount: Int = 0

    var hasStructuredContent: Bool {
        !labItems.isEmpty || !findings.isEmpty || !impressions.isEmpty || !clinicalHints.isEmpty
    }

    var detectedPetInfoSummary: String {
        var parts: [String] = []
        if let species = detectedPetSpecies {
            parts.append(species.shortLabel)
        }
        if let sex = detectedPetSex, sex != .unknown {
            parts.append(sex.shortLabel)
        }
        if !detectedPetAge.isEmpty {
            parts.append(detectedPetAge)
        }
        return parts.joined(separator: " · ")
    }
}

/// 基于 Apple Vision + PDFKit 的纯本地离线检测报告识别与解析器
/// 支持：相机文档扫描、相册多图、电子 PDF（含字库错码回退渲染 OCR 与隐藏文本层坐标重排）
enum MedicalReportOCR {

    private struct TextBox {
        let text: String
        let normalized: String
        let box: CGRect
        let confidence: Float
        let isStrip: Bool

        init(text: String, normalized: String, box: CGRect, confidence: Float = 1.0, isStrip: Bool = false) {
            self.text = text
            self.normalized = normalized
            self.box = box
            self.confidence = confidence
            self.isStrip = isStrip
        }

        var midX: CGFloat { box.midX }
        var midY: CGFloat { box.midY }
    }

    private struct PageExtraction {
        let pageIndex: Int
        let boxes: [TextBox]
        let renderedImage: UIImage?
    }

    private struct VisualRow {
        let pageIndex: Int
        let midY: CGFloat
        let boxes: [TextBox]

        var joinedText: String {
            boxes.map(\.normalized).joined(separator: " ")
        }
    }

    // MARK: - Public Entry Points

    static func recognize(images: [UIImage]) async throws -> ScannedMedicalReportDraft {
        let validImages = images.filter { $0.size.width > 0 && $0.size.height > 0 }
        guard !validImages.isEmpty else {
            return ScannedMedicalReportDraft()
        }

        return try await Task.detached(priority: .userInitiated) {
            var pages: [PageExtraction] = []
            for (index, img) in validImages.enumerated() {
                let upright = uprightUIImage(img)
                let (baseBoxes, orientedImage) = try recognizeImageBoxesWithAutoOrientation(upright, isFirstPage: index == 0)
                let enhancedBoxes = enrichDensePortraitBoxesIfNeeded(
                    baseBoxes: baseBoxes,
                    orientedImage: orientedImage
                )
                pages.append(PageExtraction(pageIndex: index, boxes: deduplicateOverlappingBoxes(enhancedBoxes), renderedImage: orientedImage))
            }
            var draft = buildDraft(from: pages)
            draft.sourceImages = validImages
            return draft
        }.value
    }

    static func recognize(pdfURL: URL) async throws -> ScannedMedicalReportDraft {
        let accessed = pdfURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { pdfURL.stopAccessingSecurityScopedResource() }
        }
        guard let document = PDFDocument(url: pdfURL) else {
            throw NSError(
                domain: "MedicalReportOCR",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "无法打开该 PDF 文件，请确认文件未加密或已下载到本地"]
            )
        }

        return try await Task.detached(priority: .userInitiated) {
            let totalPages = document.pageCount
            let maxOCRPages = Swift.min(totalPages, 15)
            var pages: [PageExtraction] = []
            var previewImages: [UIImage] = []

            for pageIndex in 0..<maxOCRPages {
                guard let page = document.page(at: pageIndex) else { continue }
                let pdfBoxes = extractCleanPDFSelectionBoxes(from: page)
                var chosenBoxes: [TextBox] = []
                var firstPageOCRImage: UIImage? = nil

                autoreleasepool {
                    if let preview = renderPDFPage(page, maxDimension: 1800, maxScale: 2.5) {
                        previewImages.append(preview)
                    }
                    // 使用高分辨率（最高 3200px）渲染供 Vision 识别 52 项等密集表格小字
                    if let ocrImage = renderPDFPage(page, maxDimension: 3200, maxScale: 4.2),
                       let cg = normalizedCGImage(from: ocrImage) {
                        let baseBoxes = (try? recognizeTextBoxes(cgImage: cg, orientation: .up)) ?? []
                        let enhanced = enrichDensePortraitBoxesIfNeeded(
                            baseBoxes: baseBoxes,
                            cgImage: cg
                        )
                        chosenBoxes = mergePageBoxes(visionBoxes: enhanced, pdfBoxes: pdfBoxes)
                        if pageIndex == 0 {
                            firstPageOCRImage = ocrImage
                        }
                    } else {
                        chosenBoxes = deduplicateOverlappingBoxes(pdfBoxes)
                    }
                }

                pages.append(PageExtraction(pageIndex: pageIndex, boxes: chosenBoxes, renderedImage: firstPageOCRImage))
            }

            var draft = buildDraft(from: pages)
            draft.sourceImages = previewImages
            draft.sourcePDFURL = pdfURL
            draft.pdfPageCount = totalPages
            return draft
        }.value
    }

    // MARK: - Vision & PDFKit Hybrid Extraction

    private static func recognizeImageBoxesWithAutoOrientation(
        _ uprightImage: UIImage,
        isFirstPage: Bool
    ) throws -> (boxes: [TextBox], orientedImage: UIImage) {
        guard let cgImage = normalizedCGImage(from: uprightImage) else { return ([], uprightImage) }
        var bestBoxes = try recognizeTextBoxes(cgImage: cgImage, orientation: .up)
        var bestImage = uprightImage

        // 若正方向识别不到足够有效中英文医疗关键词，物理旋转图像后重试，确保坐标框与图像始终严格对齐
        if isFirstPage && medicalKeywordScore(boxes: bestBoxes) < 2 {
            let rotations: [CGFloat] = [.pi / 2, -.pi / 2, .pi]
            for radians in rotations {
                let rotated = rotatedUIImage(uprightImage, radians: radians)
                if let rotCG = normalizedCGImage(from: rotated),
                   let candidate = try? recognizeTextBoxes(cgImage: rotCG, orientation: .up),
                   medicalKeywordScore(boxes: candidate) > medicalKeywordScore(boxes: bestBoxes) {
                    bestBoxes = candidate
                    bestImage = rotated
                    if medicalKeywordScore(boxes: bestBoxes) >= 4 {
                        break
                    }
                }
            }
        }
        return (bestBoxes, bestImage)
    }

    private static func recognizeTextBoxes(
        cgImage: CGImage,
        orientation: CGImagePropertyOrientation,
        usesLanguageCorrection: Bool = true,
        minimumTextHeight: Float = 0.0025,
        isStrip: Bool = false
    ) throws -> [TextBox] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = usesLanguageCorrection
        request.customWords = [
            "WBC", "RBC", "HGB", "HCT", "MCV", "MCH", "MCHC", "RDW-SD", "RDW-CV",
            "HDW-SD", "HDW-CV", "RET#", "RET%", "NRBC#", "NRBC/WBC", "ETG#", "ETG%",
            "SPH#", "SPH%", "ACA#", "AGG#", "HEB#", "HEB%", "EPLT", "PLT#", "APLT#",
            "PCT", "MPV", "LPLT#", "LPLT/EPLT", "PDW-SD", "PDW-CV", "NEU#", "NST#",
            "NSG#", "NSH#", "LYM#", "SLYM#", "LLYM#", "MON#", "EOS#", "BAS#", "AWBC#",
            "NST/WBC", "NST/NEU", "NSH/WBC", "NSH/NEU", "cCRP", "fSAA", "SAA", "cPL", "fPL",
            "10^9/L", "10^12/L", "fL", "pg", "g/L", "mg/L", "U/L", "mmol/L", "umol/L"
        ]
        // 52 项血常规表格行高较小，降低最小高度阈值避免漏行
        request.minimumTextHeight = minimumTextHeight

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        try handler.perform([request])

        let observations = request.results ?? []
        return observations.compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            let raw = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return nil }
            return TextBox(
                text: raw,
                normalized: normalizeOCRText(raw),
                box: obs.boundingBox,
                confidence: top.confidence,
                isStrip: isStrip
            )
        }
    }

    private static func enrichDensePortraitBoxesIfNeeded(
        baseBoxes: [TextBox],
        orientedImage: UIImage
    ) -> [TextBox] {
        guard let cg = normalizedCGImage(from: orientedImage) else { return baseBoxes }
        return enrichDensePortraitBoxesIfNeeded(baseBoxes: baseBoxes, cgImage: cg)
    }

    /// 对竖向密集检验表格或临床诊断长文页面进行横向重叠条带切片 OCR，放大相对字高并减少漏行
    private static func enrichDensePortraitBoxesIfNeeded(
        baseBoxes: [TextBox],
        cgImage: CGImage
    ) -> [TextBox] {
        let imgW = cgImage.width
        let imgH = cgImage.height
        guard imgW > 0, imgH > 0, CGFloat(imgH) > CGFloat(imgW) * 1.1, baseBoxes.count >= 6 else {
            return baseBoxes
        }

        let joined = baseBoxes.map(\.normalized).joined(separator: " ")
        let strongTableMarkers = ["检验项目", "项目名称", "测定结果", "参考范围", "参考区间", "参考值", "血液形态学", "52项", "九分类", "五分类"]
        let secondaryTableMarkers = ["WBC", "RBC", "EPLT", "PLT", "ALT", "CREA", "cCRP", "结果", "单位", "血常规", "生化"]
        let narrativeMarkers = ["临床诊断提示", "结果说明", "临床意义", "检查所见", "腹部超声", "检查印象", "超声提示"]

        let strongHits = strongTableMarkers.filter { joined.localizedCaseInsensitiveContains($0) }.count
        let secondaryHits = secondaryTableMarkers.filter { joined.localizedCaseInsensitiveContains($0) }.count
        let isTableDensePage = strongHits >= 1 || secondaryHits >= 3
        let isNarrativeDensePage = narrativeMarkers.contains { joined.localizedCaseInsensitiveContains($0) }

        guard isTableDensePage || isNarrativeDensePage else {
            return baseBoxes
        }

        let targetSpan = Swift.min(0.45, Swift.max(0.22, (CGFloat(imgW) * 0.85) / CGFloat(imgH)))
        let step = targetSpan * 0.68
        var bands: [(minY: CGFloat, maxY: CGFloat)] = []
        var cursor: CGFloat = 0.0
        while cursor + targetSpan < 0.99 {
            bands.append((cursor, cursor + targetSpan))
            cursor += step
        }
        bands.append((Swift.max(0.0, 1.0 - targetSpan), 1.0))

        var stripBoxes: [TextBox] = []
        let useLanguageCorrection = !isTableDensePage
        for band in bands {
            let cgTop = Int(((1.0 - band.maxY) * CGFloat(imgH)).rounded(.down))
            let cgBottom = Int(((1.0 - band.minY) * CGFloat(imgH)).rounded(.up))
            let cropH = cgBottom - cgTop
            guard cropH > 32,
                  let cropped = cgImage.cropping(to: CGRect(x: 0, y: cgTop, width: imgW, height: cropH)) else {
                continue
            }
            let actualMaxY = 1.0 - CGFloat(cgTop) / CGFloat(imgH)
            let actualMinY = 1.0 - CGFloat(cgBottom) / CGFloat(imgH)
            let actualSpan = actualMaxY - actualMinY
            guard actualSpan > 0.01 else { continue }

            let detected = (try? recognizeTextBoxes(
                cgImage: cropped,
                orientation: .up,
                usesLanguageCorrection: useLanguageCorrection,
                minimumTextHeight: 0.004,
                isStrip: true
            )) ?? []

            for box in detected {
                let globalBox = CGRect(
                    x: box.box.minX,
                    y: actualMinY + box.box.minY * actualSpan,
                    width: box.box.width,
                    height: box.box.height * actualSpan
                )
                stripBoxes.append(TextBox(
                    text: box.text,
                    normalized: box.normalized,
                    box: globalBox,
                    confidence: box.confidence,
                    isStrip: true
                ))
            }
        }

        guard !stripBoxes.isEmpty else { return baseBoxes }
        // 高分辨率切片放前优先，再用全页扫描补充条带边缘未覆盖文本
        return deduplicateOverlappingBoxes(stripBoxes + baseBoxes)
    }

    private static func medicalKeywordScore(boxes: [TextBox]) -> Int {
        let joined = boxes.map(\.normalized).joined(separator: " ")
        let anchors = ["报告", "医院", "宠物", "结果", "参考", "单位", "检测", "项目", "检验", "超声", "血液", "印象", "医生"]
        return anchors.reduce(0) { count, kw in
            joined.localizedCaseInsensitiveContains(kw) ? count + 1 : count
        }
    }

    private static func renderPDFPage(_ page: PDFPage, maxDimension: CGFloat, maxScale: CGFloat = 3.5) -> UIImage? {
        let mediaBox = page.bounds(for: .mediaBox)
        guard mediaBox.width > 0, mediaBox.height > 0 else { return nil }
        let longest = Swift.max(mediaBox.width, mediaBox.height)
        let scale = Swift.max(1.5, Swift.min(maxScale, maxDimension / longest))
        let targetSize = CGSize(
            width: (mediaBox.width * scale).rounded(),
            height: (mediaBox.height * scale).rounded()
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setFillColor(UIColor.white.cgColor)
            cg.fill(CGRect(origin: .zero, size: targetSize))
            cg.saveGState()
            cg.translateBy(x: -mediaBox.minX * scale, y: targetSize.height + mediaBox.minY * scale)
            cg.scaleBy(x: scale, y: -scale)
            page.draw(with: .mediaBox, to: cg)
            cg.restoreGState()
        }
    }

    /// 提取 PDF 文本层行坐标框；若发现字体错码/乱码（如 @A^C/L、Ì.ÍA）则判定无效并弃用
    private static func extractCleanPDFSelectionBoxes(from page: PDFPage) -> [TextBox] {
        let rawString = page.string ?? ""
        guard !rawString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        guard !isGarbledPDFText(rawString) else { return [] }

        let mediaBox = page.bounds(for: .mediaBox)
        guard mediaBox.width > 0, mediaBox.height > 0 else { return [] }

        let totalChars = page.numberOfCharacters
        guard totalChars > 0,
              let fullSelection = page.selection(for: NSRange(location: 0, length: totalChars)) else {
            return []
        }

        let lineSelections = fullSelection.selectionsByLine()
        return lineSelections.compactMap { lineSel in
            let text = (lineSel.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !isGarbledPDFText(text) else { return nil }
            let bounds = lineSel.bounds(for: page)
            let normBox = CGRect(
                x: Swift.max(0, Swift.min(1, (bounds.minX - mediaBox.minX) / mediaBox.width)),
                y: Swift.max(0, Swift.min(1, (bounds.minY - mediaBox.minY) / mediaBox.height)),
                width: Swift.max(0.01, Swift.min(1, bounds.width / mediaBox.width)),
                height: Swift.max(0.01, Swift.min(1, bounds.height / mediaBox.height))
            )
            return TextBox(text: text, normalized: normalizeOCRText(text), box: normBox, confidence: 1.0, isStrip: false)
        }
    }

    /// 检测 PDF 子集字体映射错乱（特征：@A^C/L、¤、Ì、Ġ、大量非正常拉丁扩展字符或数字被符号替换）
    private static func isGarbledPDFText(_ text: String) -> Bool {
        let suspiciousScalars: Set<Unicode.Scalar> = ["¤", "Ì", "Ġ", "Í", "ë", "ô", "Ã", "\u{FFFD}"]
        var suspiciousCount = 0
        var atCaretCount = 0
        if text.contains("@A^") || text.contains("^C/L") || text.contains("@o/L") {
            atCaretCount += 5
        }
        for scalar in text.unicodeScalars {
            if suspiciousScalars.contains(scalar) {
                suspiciousCount += 1
            }
        }
        return suspiciousCount >= 3 || atCaretCount >= 5
    }

    /// 当 PDF 文本层干净且比位图渲染识别出显著更多中文正文时（如超声隐藏文本层），以坐标排序后的 PDF 行融合位图文字
    private static func mergePageBoxes(visionBoxes: [TextBox], pdfBoxes: [TextBox]) -> [TextBox] {
        let cleanVision = deduplicateOverlappingBoxes(visionBoxes)
        let cleanPDF = deduplicateOverlappingBoxes(pdfBoxes)
        guard !cleanPDF.isEmpty else { return cleanVision }

        let visionCJK = countCJKCharacters(in: cleanVision.map(\.normalized).joined())
        let pdfCJK = countCJKCharacters(in: cleanPDF.map(\.normalized).joined())

        if pdfCJK > visionCJK + 25 {
            // 保留 PDF 文本行，仅补充位图独有的非重叠短数字/签名行（严格空间 + 紧凑文本去重）
            var merged = cleanPDF
            for vBox in cleanVision {
                let vTrim = vBox.normalized.trimmingCharacters(in: .whitespacesAndNewlines)
                let vCompact = compactComparisonKey(vTrim)
                guard !vCompact.isEmpty else { continue }

                let bandPDFBoxes = cleanPDF.filter { pBox in
                    let bandTol = Swift.max(0.012, Swift.max(vBox.box.height, pBox.box.height) * 1.15)
                    return abs(vBox.midY - pBox.midY) <= bandTol
                }
                let spatialDup = bandPDFBoxes.contains { pBox in
                    boxesSignificantlyOverlap(vBox.box, pBox.box, minYRatio: 0.35, minXRatio: 0.25)
                }
                if spatialDup { continue }

                let textDup = bandPDFBoxes.contains { pBox in
                    let pCompact = compactComparisonKey(pBox.normalized)
                    return pCompact.contains(vCompact) || vCompact.contains(pCompact)
                }
                if textDup { continue }

                let bandJoinedCompact = compactComparisonKey(bandPDFBoxes.map(\.normalized).joined())
                if !bandJoinedCompact.isEmpty && bandJoinedCompact.contains(vCompact) {
                    continue
                }

                merged.append(vBox)
            }
            return deduplicateOverlappingBoxes(merged)
        }
        return cleanVision.isEmpty ? cleanPDF : cleanVision
    }

    private static func deduplicateOverlappingBoxes(_ boxes: [TextBox]) -> [TextBox] {
        guard boxes.count > 1 else { return boxes }

        // 第一轮：去除占据同一物理区域（高 IoU 或宽高重合）的重复/错字重识框
        var pass1: [TextBox] = []
        for candidate in boxes {
            let candCompact = compactComparisonKey(candidate.normalized)
            guard !candCompact.isEmpty else { continue }

            if let existingIdx = pass1.firstIndex(where: { existing in
                let iou = boxIoU(existing.box, candidate.box)
                if iou >= 0.45 {
                    return true
                }
                let widthRatio = Swift.max(existing.box.width, candidate.box.width)
                    / Swift.max(0.001, Swift.min(existing.box.width, candidate.box.width))
                if widthRatio <= 1.35
                    && boxesSignificantlyOverlap(existing.box, candidate.box, minYRatio: 0.60, minXRatio: 0.65) {
                    return true
                }
                if boxesSignificantlyOverlap(existing.box, candidate.box, minYRatio: 0.40, minXRatio: 0.35) {
                    let existCompact = compactComparisonKey(existing.normalized)
                    return existCompact == candCompact
                        || existCompact.contains(candCompact)
                        || candCompact.contains(existCompact)
                }
                return false
            }) {
                if shouldPreferBox(candidate, over: pass1[existingIdx]) {
                    pass1[existingIdx] = candidate
                }
            } else {
                pass1.append(candidate)
            }
        }

        // 第二轮：解决「整行大框」与「单列子框」同时存在的问题，绝不同时保留父框和子框
        var dropIndices = Set<Int>()
        for i in pass1.indices {
            if dropIndices.contains(i) { continue }
            let parent = pass1[i]
            let parentCompact = compactComparisonKey(parent.normalized)
            var childIndices: [Int] = []
            for j in pass1.indices where i != j && !dropIndices.contains(j) {
                let child = pass1[j]
                guard parent.box.width > child.box.width * 1.25,
                      boxesSignificantlyOverlap(parent.box, child.box, minYRatio: 0.50, minXRatio: 0.72) else {
                    continue
                }
                let childCompact = compactComparisonKey(child.normalized)
                if parentCompact.contains(childCompact) || boxIoU(parent.box, child.box) >= 0.20 {
                    childIndices.append(j)
                }
            }
            guard !childIndices.isEmpty else { continue }
            if childIndices.count >= 2 {
                // 父框横跨多个分列子框：优先保留分列子框以保留准确列 X 坐标；若仅为紧邻括号碎片（如 "血液(1" + "x)"）则保留完整父框
                let sortedChildren = childIndices.sorted { pass1[$0].box.minX < pass1[$1].box.minX }
                var hasColumnGap = false
                for k in 1..<sortedChildren.count {
                    let prev = pass1[sortedChildren[k - 1]]
                    let curr = pass1[sortedChildren[k]]
                    if curr.box.minX - prev.box.maxX > 0.012 {
                        hasColumnGap = true
                        break
                    }
                }
                if hasColumnGap {
                    dropIndices.insert(i)
                } else {
                    for cIdx in childIndices { dropIndices.insert(cIdx) }
                }
            } else if let onlyChildIdx = childIndices.first {
                dropIndices.insert(onlyChildIdx)
            }
        }

        return pass1.enumerated().compactMap { dropIndices.contains($0.offset) ? nil : $0.element }
    }

    private static func shouldPreferBox(_ candidate: TextBox, over existing: TextBox) -> Bool {
        let candCompact = compactComparisonKey(candidate.normalized)
        let existCompact = compactComparisonKey(existing.normalized)

        // 若一方严格包含另一方且明显更完整，保留更完整者（排除无意义噪声延伸）
        if candCompact.contains(existCompact) && candCompact.count > existCompact.count + 1 {
            return true
        }
        if existCompact.contains(candCompact) && existCompact.count > candCompact.count + 1 {
            return false
        }
        if candidate.isStrip != existing.isStrip {
            // 高倍切片在等长或含数字/代码时优先于全页缩图
            if candidate.isStrip && candCompact.count >= existCompact.count - 1 {
                return true
            }
            if existing.isStrip && existCompact.count >= candCompact.count - 1 {
                return false
            }
        }
        if abs(candidate.confidence - existing.confidence) >= 0.05 {
            return candidate.confidence > existing.confidence
        }
        return candidate.normalized.count > existing.normalized.count
    }

    private static func boxIoU(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let interW = Swift.min(a.maxX, b.maxX) - Swift.max(a.minX, b.minX)
        let interH = Swift.min(a.maxY, b.maxY) - Swift.max(a.minY, b.minY)
        guard interW > 0 && interH > 0 else { return 0 }
        let interArea = interW * interH
        let unionArea = Swift.max(0.00001, a.width * a.height + b.width * b.height - interArea)
        return interArea / unionArea
    }

    private static func boxesSignificantlyOverlap(
        _ a: CGRect,
        _ b: CGRect,
        minYRatio: CGFloat,
        minXRatio: CGFloat
    ) -> Bool {
        let interW = Swift.min(a.maxX, b.maxX) - Swift.max(a.minX, b.minX)
        let interH = Swift.min(a.maxY, b.maxY) - Swift.max(a.minY, b.minY)
        guard interW > 0 && interH > 0 else { return false }
        let minW = Swift.max(0.001, Swift.min(a.width, b.width))
        let minH = Swift.max(0.001, Swift.min(a.height, b.height))
        return (interW / minW) >= minXRatio && (interH / minH) >= minYRatio
    }

    private static func compactComparisonKey(_ text: String) -> String {
        text.replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .lowercased()
    }

    private static func countCJKCharacters(in text: String) -> Int {
        var count = 0
        for scalar in text.unicodeScalars where (0x4E00...0x9FFF).contains(scalar.value) {
            count += 1
        }
        return count
    }

    // MARK: - Full Document Assembly

    private static func buildDraft(from pages: [PageExtraction]) -> ScannedMedicalReportDraft {
        var draft = ScannedMedicalReportDraft()
        guard !pages.isEmpty else { return draft }

        var allPageRows: [[VisualRow]] = []
        var rawLines: [String] = []

        for page in pages {
            let rows = clusterIntoVisualRows(page.boxes, pageIndex: page.pageIndex)
            allPageRows.append(rows)
            if pages.count > 1 {
                rawLines.append("--- 第 \(page.pageIndex + 1) 页 ---")
            }
            rawLines.append(contentsOf: rows.map { $0.boxes.map(\.text).joined(separator: "  ") })
        }

        draft.rawText = rawLines.joined(separator: "\n")
        let allRows = allPageRows.flatMap { $0 }
        let fullNormalized = allRows.map(\.joinedText).joined(separator: "\n")

        // 1. 提取表头元数据（不限死报告类型，动态提取真实表头标题）
        let firstPageRows = allPageRows.first ?? []
        let firstPageBoxes = pages.first?.boxes ?? []
        let firstPageImage = pages.first?.renderedImage
        let allBoxes = pages.flatMap(\.boxes)
        extractHeaderMetadata(
            from: firstPageRows,
            firstPageBoxes: firstPageBoxes,
            firstPageImage: firstPageImage,
            allRows: allRows,
            allBoxes: allBoxes,
            fullText: fullNormalized,
            into: &draft
        )

        // 2. 识别报告大类（辅助分组与图标，具体标题仍以表头识别结果为准）
        draft.category = inferCategory(title: draft.title, fullText: fullNormalized)

        // 3. 解析定量检验表格（适用于血常规、免疫快检、生化、血气、尿检等任何表格）
        draft.labItems = parseLabTables(from: allPageRows)

        // 4. 解析叙事类段落：检查所见（超声/DR等）、检查印象/诊断结论、临床诊断提示/临床意义
        let narrative = parseNarrativeSections(from: allRows)
        draft.findings = narrative.findings
        draft.impressions = narrative.impressions
        draft.clinicalHints = narrative.clinicalHints

        // 若表头标题仍未抓到，按大类回退一个可读默认标题
        if draft.title.isEmpty {
            draft.title = "\(draft.category.label)报告"
        }

        return draft
    }

    // MARK: - Row Clustering

    private static func clusterIntoVisualRows(_ boxes: [TextBox], pageIndex: Int) -> [VisualRow] {
        guard !boxes.isEmpty else { return [] }
        let sortedByY = boxes.sorted { lhs, rhs in
            if abs(lhs.midY - rhs.midY) > 0.0015 {
                return lhs.midY > rhs.midY
            }
            return lhs.box.minX < rhs.box.minX
        }

        let heights = boxes.map { $0.box.height }.sorted()
        let medianHeight = heights[heights.count / 2]
        let tolerance = Swift.max(0.0038, Swift.min(0.015, medianHeight * 0.52))

        var clusters: [[TextBox]] = []
        for box in sortedByY {
            if var lastCluster = clusters.last,
               let anchor = lastCluster.first {
                let clusterAvgY = lastCluster.map(\.midY).reduce(0, +) / CGFloat(lastCluster.count)
                let withinYBand = abs(clusterAvgY - box.midY) <= tolerance
                    && abs(anchor.midY - box.midY) <= tolerance * 1.25
                let verticallyStackedSameColumn = lastCluster.contains { existing in
                    let interW = Swift.min(existing.box.maxX, box.box.maxX) - Swift.max(existing.box.minX, box.box.minX)
                    let minW = Swift.max(0.001, Swift.min(existing.box.width, box.box.width))
                    let minH = Swift.max(0.001, Swift.min(existing.box.height, box.box.height))
                    return (interW / minW) >= 0.35 && abs(existing.midY - box.midY) > minH * 0.35
                }
                if withinYBand && !verticallyStackedSameColumn {
                    lastCluster.append(box)
                    clusters[clusters.count - 1] = lastCluster
                    continue
                }
            }
            clusters.append([box])
        }

        return clusters.map { group in
            let ordered = group.sorted { $0.box.minX < $1.box.minX }
            let avgY = ordered.map(\.midY).reduce(0, +) / CGFloat(ordered.count)
            return VisualRow(pageIndex: pageIndex, midY: avgY, boxes: ordered)
        }
    }

    // MARK: - Dynamic Header & Metadata Extraction

    private static func extractHeaderMetadata(
        from firstPageRows: [VisualRow],
        firstPageBoxes: [TextBox],
        firstPageImage: UIImage?,
        allRows: [VisualRow],
        allBoxes: [TextBox],
        fullText: String,
        into draft: inout ScannedMedicalReportDraft
    ) {
        let topRows = firstPageRows.filter { $0.midY >= 0.66 }
        let headerScanRows = topRows.isEmpty ? Array(firstPageRows.prefix(12)) : topRows

        // 1. 医院名称（在首页顶部或页尾机构行搜索）
        let hospitalMarkers = ["宠物医院", "动物医院", "宠物诊所", "动物诊疗", "PET HOSPITAL", "ANIMAL HOSPITAL", "总院", "分院"]
        for row in headerScanRows + allRows.suffix(12) {
            for box in row.boxes {
                let candidate = cleanHeaderLine(box.normalized)
                if hospitalMarkers.contains(where: { candidate.localizedCaseInsensitiveContains($0) }),
                   !candidate.contains("仅供"), !candidate.contains("负责"), candidate.count <= 34 {
                    // 优先保留包含中文的医院名
                    if draft.hospitalName.isEmpty || (countCJKCharacters(in: candidate) > countCJKCharacters(in: draft.hospitalName)) {
                        draft.hospitalName = candidate
                    }
                }
            }
        }

        // 2. 动态识别表头报告名称（不写死检查项目，识别报告页顶实际标题）
        let titleSuffixes = ["分析报告", "检测报告", "检验报告", "诊断报告", "检查报告", "评估报告", "报告单", "检验单", "化验单", "检查单", "报告"]
        let excludedHeaderWords = ["报告时间", "报告医生", "此报告", "该报告", "仅供参考", "样本负责", "宠物医院", "PET HOSPITAL"]
        var bestTitleCandidate: (score: Int, text: String)?

        for row in headerScanRows.prefix(8) {
            let lineText = deduplicateRepeatedTitleHalves(cleanHeaderLine(row.joinedText))
            guard lineText.count >= 3 && lineText.count <= 36 else { continue }
            if excludedHeaderWords.contains(where: { lineText.localizedCaseInsensitiveContains($0) }) {
                // 如果同一行包含医院名与报告名（罕见），尝试剥离；否则跳过
                if !titleSuffixes.contains(where: { lineText.hasSuffix($0) }) {
                    continue
                }
            }
            // 排除纯元数据行（含多个冒号）
            if lineText.filter({ $0 == ":" }).count >= 2 { continue }

            var score = 0
            if titleSuffixes.contains(where: { lineText.contains($0) }) {
                score += 20
            }
            if row.midY >= 0.80 {
                score += 5
            }
            if lineText != draft.hospitalName {
                score += 4
            }
            if lineText.contains("·") || lineText.contains("项") || lineText.contains("超声") || lineText.contains("免疫") || lineText.contains("生化") || lineText.contains("血") || lineText.contains("尿") {
                score += 6
            }
            if score >= 20 {
                if let current = bestTitleCandidate {
                    if score > current.score {
                        bestTitleCandidate = (score, lineText)
                    }
                } else {
                    bestTitleCandidate = (score, lineText)
                }
            }
        }
        if let title = bestTitleCandidate?.text {
            draft.title = title
        }

        // 3. 编号、时间、样本、医生、宠物元数据（优先空间框紧邻匹配 + 严格防串栏过滤）
        let rawNumber = extractHeaderFieldValue(
            keys: ["编号", "报告单号", "检验号", "样本号", "病例号"],
            boxes: allBoxes,
            fullText: fullText,
            kind: .reportNumber
        ) ?? ""
        if let parenRange = rawNumber.range(of: "(") ?? rawNumber.range(of: "（") {
            draft.reportNumber = String(rawNumber[..<parenRange.lowerBound])
        } else {
            draft.reportNumber = rawNumber
        }

        draft.sampleType = extractHeaderFieldValue(
            keys: ["样本类型", "样本", "标本类型", "送检样本"],
            boxes: firstPageBoxes,
            fullText: fullText,
            kind: .sampleType
        ) ?? ""

        draft.doctorName = extractHeaderFieldValue(
            keys: ["报告医生", "主治医生", "送检医生", "检验医生", "审核医生", "医生", "审核"],
            boxes: allBoxes,
            fullText: fullText,
            kind: .doctorName
        ) ?? ""

        let petNameKeys = ["宠物名", "宠物姓名", "昵称", "动物名", "患宠"]
        var resolvedPetName = extractHeaderFieldValue(
            keys: petNameKeys,
            boxes: allBoxes,
            fullText: fullText,
            kind: .petName
        ) ?? ""

        // 若全图扫描因输入框边框干扰漏掉昵称文字，针对「昵称:/宠物名:」右侧局部放大再识别一次
        if resolvedPetName.isEmpty,
           let firstPageImage,
           let rescued = rescueFieldRightOfLabel(keys: petNameKeys, boxes: firstPageBoxes, in: firstPageImage) {
            resolvedPetName = rescued
        }
        draft.detectedPetName = resolvedPetName

        if let speciesStr = extractHeaderFieldValue(keys: ["物种", "宠物种类", "种类", "动物种类"], boxes: firstPageBoxes, fullText: fullText) {
            if speciesStr.contains("犬") || speciesStr.contains("狗") || speciesStr.uppercased() == "D" || speciesStr.localizedCaseInsensitiveContains("DOG") {
                draft.detectedPetSpecies = .dog
            } else if speciesStr.contains("猫") || speciesStr.uppercased() == "C" || speciesStr.localizedCaseInsensitiveContains("CAT") {
                draft.detectedPetSpecies = .cat
            }
        } else {
            if fullText.contains("犬C反应蛋白") || fullText.contains("犬 ") {
                draft.detectedPetSpecies = .dog
            }
        }

        if let ageStr = extractHeaderFieldValue(keys: ["宠物年龄", "年龄"], boxes: firstPageBoxes, fullText: fullText) {
            var cleanedAge = ageStr.replacingOccurrences(of: " 月", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            // OCR 常将 "12岁" 误识为 "12年"，做年龄口径归一化
            if let yearRegex = try? NSRegularExpression(pattern: #"^(\d+(?:\.\d+)?)\s*年$"#) {
                let r = NSRange(cleanedAge.startIndex..., in: cleanedAge)
                cleanedAge = yearRegex.stringByReplacingMatches(in: cleanedAge, range: r, withTemplate: "$1岁")
            }
            if !cleanedAge.isEmpty && cleanedAge != "岁" && cleanedAge != "月" {
                draft.detectedPetAge = cleanedAge
            }
        }

        if let sexStr = extractHeaderFieldValue(keys: ["性别"], boxes: firstPageBoxes, fullText: fullText) {
            if sexStr.contains("雄") || sexStr.contains("公") {
                draft.detectedPetSex = sexStr.contains("绝育") ? .neuteredMale : .male
            } else if sexStr.contains("雌") || sexStr.contains("母") {
                draft.detectedPetSex = sexStr.contains("绝育") ? .spayedFemale : .female
            }
        }

        draft.reportDate = extractReportDate(from: fullText)
    }

    private static let metadataLabelStopWords: [String] = [
        "昵称", "宠物名", "宠物姓名", "性别", "年龄", "宠物年龄", "物种", "宠物种类",
        "样本类型", "样本", "主人", "主人姓名", "电话", "手机", "手机号码",
        "医生", "报告医生", "编号", "检测时间", "报告时间", "宠物体重", "体重", "LIS"
    ]

    private static func cleanHeaderLine(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "  ", with: " ")
    }

    private static func deduplicateRepeatedTitleHalves(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = trimmed.split(separator: " ").map(String.init)
        if tokens.count >= 2 && tokens.count % 2 == 0 {
            let half = tokens.count / 2
            let first = tokens[0..<half].joined(separator: " ")
            let second = tokens[half...].joined(separator: " ")
            if compactComparisonKey(first) == compactComparisonKey(second) {
                return first
            }
        }
        return trimmed
    }

    private enum HeaderFieldKind {
        case general
        case petName
        case doctorName
        case sampleType
        case reportNumber
    }

    /// 优先用二维空间紧邻查找（适配输入框带边框导致行高微小偏移的报告），再回退整段正则，并严格过滤跨栏串字
    private static func extractHeaderFieldValue(
        keys: [String],
        boxes: [TextBox],
        fullText: String,
        kind: HeaderFieldKind = .general
    ) -> String? {
        // 1. 二维空间匹配
        for key in keys {
            for labelBox in boxes {
                if kind == .doctorName && (key == "医生" || key == "审核") && labelBox.normalized.count > 12 {
                    continue
                }
                guard let keyRange = labelBox.normalized.range(of: key, options: .caseInsensitive) else {
                    continue
                }
                let afterKey = String(labelBox.normalized[keyRange.upperBound...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                // 情况 A：同一个框内含 "昵称: 嘲风" 或 "样本类型: 血液(1"（紧邻碎片 "x)" 在右侧）
                if afterKey.hasPrefix(":") || afterKey.hasPrefix("：") {
                    var inlineRaw = String(afterKey.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                    if hasUnclosedParenthesis(inlineRaw) {
                        let inlineTol = Swift.max(0.011, labelBox.box.height * 0.9)
                        if let continuation = boxes.filter({ cand in
                            cand.box.minX >= labelBox.box.maxX - 0.006
                                && cand.box.minX - labelBox.box.maxX <= 0.045
                                && abs(cand.midY - labelBox.midY) <= inlineTol
                                && !looksLikeAnotherHeaderLabel(cand.normalized, excludingKey: key)
                        })
                        .sorted(by: { $0.box.minX < $1.box.minX })
                        .first {
                            inlineRaw += continuation.normalized.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                    if let cleaned = sanitizeHeaderValue(inlineRaw, excludingKey: key, kind: kind) {
                        return cleaned
                    }
                }

                // 情况 B：标签单独占一框（如 "昵称:"），向其右侧同水平带内找最近的内容框（限制在同一行且不越过下一栏）
                let isPureLabel = afterKey.isEmpty || afterKey == ":" || afterKey == "："
                if isPureLabel {
                    let yTolerance = Swift.max(0.013, labelBox.box.height * 1.25)
                    let nextLabelMinX = boxes
                        .filter { other in
                            other.box.minX > labelBox.box.maxX + 0.01
                                && abs(other.midY - labelBox.midY) <= yTolerance
                                && looksLikeAnotherHeaderLabel(other.normalized, excludingKey: key)
                        }
                        .map(\.box.minX)
                        .min()

                    let candidates = boxes.filter { cand in
                        guard cand.box.minX >= labelBox.box.minX + 0.01 else { return false }
                        guard cand.box.minX - labelBox.box.maxX <= 0.22 else { return false }
                        if let nextX = nextLabelMinX, cand.midX >= nextX { return false }
                        let dy = abs(cand.midY - labelBox.midY)
                        guard dy <= yTolerance else { return false }
                        // 防止空白字段（如空「医生:」）向另一行相邻元数据借词（如误抓上方「样本类型: 血液(1x)」末尾的 "x)"）
                        let rowSepThreshold = Swift.max(0.008, labelBox.box.height * 0.65)
                        let closerToAnotherLabelRow = boxes.contains { other in
                            guard abs(other.midY - labelBox.midY) > rowSepThreshold else { return false }
                            return looksLikeAnyHeaderLabel(other.normalized)
                                && abs(cand.midY - other.midY) + 0.004 < dy
                        }
                        if closerToAnotherLabelRow { return false }
                        return !looksLikeAnotherHeaderLabel(cand.normalized, excludingKey: key)
                    }
                    .sorted { $0.box.minX < $1.box.minX }

                    for cand in candidates {
                        if let cleaned = sanitizeHeaderValue(cand.normalized, excludingKey: key, kind: kind) {
                            return cleaned
                        }
                    }
                }
            }
        }

        // 2. 回退多行文本正则（支持遍历所有页匹配，如页尾也出现 "宠物名: 嘲风"）
        for key in keys {
            let escapedKey = NSRegularExpression.escapedPattern(for: key)
            let pattern = "\(escapedKey)\\s*[:：]\\s*([^\\n]+)"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { continue }
            let matches = regex.matches(in: fullText, range: NSRange(fullText.startIndex..., in: fullText))
            for match in matches {
                guard let valRange = Range(match.range(at: 1), in: fullText) else { continue }
                let rawVal = String(fullText[valRange])
                if let cleaned = sanitizeHeaderValue(rawVal, excludingKey: key, kind: kind) {
                    return cleaned
                }
            }
        }
        return nil
    }

    private static func hasUnclosedParenthesis(_ text: String) -> Bool {
        let openCount = text.filter { $0 == "(" || $0 == "（" }.count
        let closeCount = text.filter { $0 == ")" || $0 == "）" }.count
        return openCount > closeCount
    }

    private static func hasUnbalancedBrackets(_ text: String) -> Bool {
        let pairs: [(Character, Character)] = [("(", ")"), ("（", "）"), ("[", "]"), ("【", "】")]
        for (openCh, closeCh) in pairs {
            if text.filter({ $0 == openCh }).count != text.filter({ $0 == closeCh }).count {
                return true
            }
        }
        return false
    }

    private static func looksLikeAnyHeaderLabel(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix(":") || trimmed.hasSuffix("：") {
            return true
        }
        return metadataLabelStopWords.contains { label in
            trimmed.localizedCaseInsensitiveContains("\(label):") || trimmed == label
        }
    }

    private static func rescueFieldRightOfLabel(
        keys: [String],
        boxes: [TextBox],
        in uprightImage: UIImage
    ) -> String? {
        guard let cgImage = normalizedCGImage(from: uprightImage) else { return nil }
        let width = CGFloat(cgImage.width)
        let height = CGFloat(cgImage.height)
        guard width > 0, height > 0 else { return nil }

        for key in keys {
            for labelBox in boxes {
                guard labelBox.normalized.contains(key) else { continue }
                let yBand = Swift.max(0.015, labelBox.box.height * 1.25)
                let nextLabelMinX = boxes
                    .filter { other in
                        other.box.minX > labelBox.box.maxX + 0.02
                            && abs(other.midY - labelBox.midY) <= yBand
                            && looksLikeAnotherHeaderLabel(other.normalized, excludingKey: key)
                    }
                    .map(\.box.minX)
                    .min()

                let cropMinX = Swift.max(0, labelBox.box.maxX - 0.002)
                let defaultMaxX = labelBox.box.maxX + 0.20
                let cropMaxX = Swift.min(1, nextLabelMinX.map { Swift.min($0 - 0.004, defaultMaxX) } ?? defaultMaxX)
                guard cropMaxX > cropMinX + 0.01 else { continue }

                let cropMinY = Swift.max(0, labelBox.box.minY - labelBox.box.height * 0.9)
                let cropMaxY = Swift.min(1, labelBox.box.maxY + labelBox.box.height * 0.9)
                let pixelRect = CGRect(
                    x: cropMinX * width,
                    y: (1.0 - cropMaxY) * height,
                    width: (cropMaxX - cropMinX) * width,
                    height: (cropMaxY - cropMinY) * height
                ).integral
                guard pixelRect.width > 12, pixelRect.height > 8,
                      let cropped = cgImage.cropping(to: pixelRect) else {
                    continue
                }

                // 将局部区域放大至足够清晰再走一次 Vision OCR（降低外框线条影响）
                let scale: CGFloat = cropped.height < 90 ? 3.0 : 1.5
                let upscaledSize = CGSize(width: CGFloat(cropped.width) * scale, height: CGFloat(cropped.height) * scale)
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1.0
                let upscaled = UIGraphicsImageRenderer(size: upscaledSize, format: format).image { ctx in
                    UIColor.white.setFill()
                    ctx.fill(CGRect(origin: .zero, size: upscaledSize))
                    UIImage(cgImage: cropped).draw(in: CGRect(origin: .zero, size: upscaledSize))
                }
                guard let upscaledCG = upscaled.cgImage else { continue }

                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["zh-Hans", "en-US"]
                request.usesLanguageCorrection = false
                request.minimumTextHeight = 0.08
                let handler = VNImageRequestHandler(cgImage: upscaledCG, orientation: .up, options: [:])
                try? handler.perform([request])

                let results = (request.results ?? [])
                    .sorted { $0.boundingBox.minX < $1.boundingBox.minX }
                for obs in results {
                    guard let str = obs.topCandidates(1).first?.string else { continue }
                    let normalized = normalizeOCRText(str)
                    if !looksLikeAnotherHeaderLabel(normalized, excludingKey: key),
                       let cleaned = sanitizeHeaderValue(normalized, excludingKey: key, kind: .petName) {
                        return cleaned
                    }
                }
            }
        }
        return nil
    }

    private static func looksLikeAnotherHeaderLabel(_ text: String, excludingKey: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix(":") || trimmed.hasSuffix("：") {
            return true
        }
        for label in metadataLabelStopWords where label != excludingKey {
            if trimmed.localizedCaseInsensitiveContains("\(label):") || trimmed == label {
                return true
            }
        }
        return false
    }

    private static func sanitizeHeaderValue(
        _ raw: String,
        excludingKey: String,
        kind: HeaderFieldKind
    ) -> String? {
        var working = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // 截断到同一行下一个字段名之前
        for stop in metadataLabelStopWords where stop != excludingKey {
            if let r = working.range(of: "\(stop):", options: .caseInsensitive)
                ?? working.range(of: "\(stop) :", options: .caseInsensitive)
                ?? working.range(of: " \(stop)", options: .caseInsensitive) {
                working = String(working[..<r.lowerBound])
            }
        }

        // 去掉表单下拉箭头误识符号（如 "雄~"、"狗 v"、"雄∨"）
        working = working
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"\s*[~vV∨▼▽＞>]+\s*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !working.isEmpty, working != "/", working != "-" else {
            return nil
        }

        // 绝对不允许含冒号的其他键值对混入值（防止 "住别:雄~" 写入宠物名称）
        if working.contains(":") || working.contains("：") {
            return nil
        }

        switch kind {
        case .petName:
            if metadataLabelStopWords.contains(where: { working.contains($0) }) {
                return nil
            }
            if working.contains("医院") || working.contains("报告") || working.count > 16 {
                return nil
            }
        case .doctorName:
            if PetMedicalStore.sanitizedDoctorName(working).isEmpty {
                return nil
            }
            if hasUnbalancedBrackets(working) {
                return nil
            }
            let extraRejects = ["医院", "检查", "诊断", "复诊", "建议", "日期", "时间", "结果", "结论", "样本"]
            if extraRejects.contains(where: { working.contains($0) }) || working.count > 14 {
                return nil
            }
            if working.range(of: #"\d{4}"#, options: .regularExpression) != nil {
                return nil
            }
        case .sampleType:
            if working.contains("，") || working.contains("。") || working.count > 20 {
                return nil
            }
        case .reportNumber:
            if working.contains("，") || working.contains("。") || working.count > 28 {
                return nil
            }
            if working.rangeOfCharacter(from: .alphanumerics) == nil {
                return nil
            }
        case .general:
            break
        }
        return working
    }

    private static func extractReportDate(from text: String) -> Date? {
        let patterns: [(regex: String, formats: [String])] = [
            (#"(\d{4}[-/\.]\d{1,2}[-/\.]\d{1,2})\s*[\(（\s]*(\d{1,2}:\d{2}(?::\d{2})?)[\)）]?"#, ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy/MM/dd HH:mm:ss", "yyyy/MM/dd HH:mm", "yyyy.MM.dd HH:mm:ss", "yyyy.MM.dd HH:mm"]),
            (#"(\d{4}[-/\.]\d{1,2}[-/\.]\d{1,2})"#, ["yyyy-MM-dd", "yyyy/MM/dd", "yyyy.MM.dd"])
        ]

        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current

        // 优先查找带「检测时间」「报告时间」标签的日期
        let anchoredLines = text.components(separatedBy: .newlines).filter {
            $0.contains("检测时间") || $0.contains("报告时间") || $0.contains("日期") || $0.contains("202")
        }
        let searchCorpus = anchoredLines.joined(separator: "\n")

        for group in patterns {
            guard let regex = try? NSRegularExpression(pattern: group.regex) else { continue }
            if let match = regex.firstMatch(in: searchCorpus, range: NSRange(searchCorpus.startIndex..., in: searchCorpus)) {
                var dateString = ""
                if match.numberOfRanges >= 3,
                   let r1 = Range(match.range(at: 1), in: searchCorpus),
                   let r2 = Range(match.range(at: 2), in: searchCorpus) {
                    dateString = "\(searchCorpus[r1]) \(searchCorpus[r2])"
                } else if let r1 = Range(match.range(at: 1), in: searchCorpus) {
                    dateString = String(searchCorpus[r1])
                }
                for fmt in group.formats {
                    formatter.dateFormat = fmt
                    if let parsed = formatter.date(from: dateString) {
                        return parsed
                    }
                }
            }
        }
        return nil
    }

    private static func inferCategory(title: String, fullText: String) -> MedicalReportCategory {
        if let titleCategory = matchCategory(in: title, includeWeakMarkers: true) {
            return titleCategory
        }
        let primaryBody = stripAdvisorySections(from: fullText)
        if let bodyCategory = matchCategory(in: primaryBody, includeWeakMarkers: true) {
            return bodyCategory
        }
        if let fallbackCategory = matchCategory(in: fullText, includeWeakMarkers: false) {
            return fallbackCategory
        }
        return .other
    }

    private static func matchCategory(in text: String, includeWeakMarkers: Bool) -> MedicalReportCategory? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if text.contains("血液形态学") || text.contains("血常规") || text.contains("五分类") || text.contains("九分类") || text.contains("三分类")
            || (text.contains("WBC") && text.contains("RBC")) {
            return .bloodMorphology
        }
        if text.contains("超声") || text.contains("B超") || text.contains("彩超") || (includeWeakMarkers && text.contains("回声")) {
            return .ultrasound
        }
        if text.range(of: #"(?<![A-Za-z])DR(?![A-Za-z])"#, options: .regularExpression) != nil
            || text.contains("X线") || text.contains("X光") || text.contains("CT") || text.contains("MRI") || text.contains("放射") {
            return .radiology
        }
        if text.contains("荧光免疫") || text.contains("胶体金")
            || text.contains("cCRP") || text.contains("SAA") || text.contains("fSAA") || text.contains("cPL") || text.contains("fPL") {
            return .immunoassay
        }
        if text.contains("生化") || text.contains("血气") || text.contains("电解质") || text.contains("肝功") || text.contains("肾功")
            || (includeWeakMarkers && (text.contains("CREA") || text.contains("ALT"))) {
            return .biochemistry
        }
        if text.contains("尿常规") || text.contains("尿沉渣") || text.contains("粪便") || text.contains("便检") {
            return .urinalysis
        }
        return nil
    }

    private static func stripAdvisorySections(from fullText: String) -> String {
        let cutMarkers = ["临床诊断提示", "结果说明和临床意义", "下一步检查建议", "临床意义", "结果说明"]
        var earliest = fullText.endIndex
        for marker in cutMarkers {
            if let range = fullText.range(of: marker), range.lowerBound < earliest {
                earliest = range.lowerBound
            }
        }
        return String(fullText[..<earliest])
    }

    // MARK: - Generic Quantitative / Qualitative Table Parser

    private struct TableColumns {
        var resultX: CGFloat?
        var unitX: CGFloat?
        var refX: CGFloat?
        var conclusionX: CGFloat?
    }

    private static func parseLabTables(from pageRowsList: [[VisualRow]]) -> [LabIndicatorItem] {
        var collected: [LabIndicatorItem] = []
        var seenKeys = Set<String>()

        for pageRows in pageRowsList {
            var columns = TableColumns()
            var currentSection = ""
            var inTable = false
            var reachedFooterOrChart = false

            for row in pageRows {
                let rowText = row.joinedText

                // 遇到图表区、临床意义/提示正文、页脚时终止本页表格扫描
                if rowText.contains("结果说明")
                    || rowText.contains("临床意义")
                    || rowText.contains("临床诊断提示")
                    || rowText.contains("腹部超声可见")
                    || rowText.contains("检查印象")
                    || rowText.contains("PLT-RBC")
                    || rowText.contains("此报告仅对此样本负责")
                    || rowText.range(of: #"^图\s*\d+\s*:"#, options: .regularExpression) != nil
                    || rowText.range(of: #"^\[[A-Za-z0-9#%/\-]{2,14}\]$"#, options: .regularExpression) != nil {
                    reachedFooterOrChart = true
                }
                if reachedFooterOrChart { continue }

                // 跳过细胞形态图页的统计摘要行（如 "个数:36个/378张"）
                if rowText.contains("个数:") || rowText.contains("张") && rowText.contains("浓度:") {
                    continue
                }
                // 跳过明显的曲线图坐标刻度纯数字行（如 "0 200 400 600 799"）
                if isChartAxisTickRow(row) {
                    continue
                }

                // 检测表头行，定位各列 X 坐标锚点
                if isTableHeaderRow(rowText) {
                    inTable = true
                    columns = detectTableColumns(in: row)
                    continue
                }

                // 尚未碰到表头但该行已经具备明显检验指标格式（例如裁剪拍到表格中间）
                if !inTable && !looksLikeLabRow(rowText) {
                    continue
                }

                if let parsed = parseSingleLabRow(row, columns: columns, activeSection: &currentSection) {
                    let prefixPart = parsed.indexPrefix.isEmpty ? "" : "\(parsed.indexPrefix)|"
                    let dedupKey = "\(prefixPart)\(parsed.code.lowercased())|\(parsed.name)|\(parsed.valueText)"
                    if seenKeys.insert(dedupKey).inserted {
                        collected.append(parsed)
                    }
                }
            }
        }
        return collected
    }

    private static func isTableHeaderRow(_ text: String) -> Bool {
        let markers = ["检验项目", "项目名称", "检测项目", "检查项目", "测定结果", "检测结果", "结果", "单位", "参考范围", "参考值", "参考区间", "参考", "结论"]
        let hits = markers.filter { text.contains($0) }.count
        return hits >= 2
    }

    private static func detectTableColumns(in row: VisualRow) -> TableColumns {
        var cols = TableColumns()
        for box in row.boxes {
            let parts = box.normalized.split(separator: " ").map(String.init)
            let tokenPositions: [(text: String, midX: CGFloat)]
            if parts.count >= 2 {
                let step = box.box.width / CGFloat(parts.count)
                tokenPositions = parts.enumerated().map { idx, part in
                    (part, box.box.minX + step * (CGFloat(idx) + 0.5))
                }
            } else {
                tokenPositions = [(box.normalized, box.midX)]
            }

            for (t, midX) in tokenPositions {
                if (t.contains("结果") || t.contains("测定值")) && cols.resultX == nil {
                    cols.resultX = midX
                } else if t.contains("单位") && cols.unitX == nil {
                    cols.unitX = midX
                } else if t.contains("参考") && cols.refX == nil {
                    cols.refX = midX
                } else if (t.contains("结论") || t.contains("提示") || t.contains("标志")) && cols.conclusionX == nil {
                    cols.conclusionX = midX
                }
            }
        }
        return cols
    }

    private static func isChartAxisTickRow(_ row: VisualRow) -> Bool {
        let tokens = row.boxes.map(\.normalized)
        guard tokens.count >= 3 else { return false }
        let allPureSmallInts = tokens.allSatisfy { token in
            let parts = token.split(separator: " ")
            return !parts.isEmpty && parts.allSatisfy { Int($0) != nil }
        }
        return allPureSmallInts && row.midY < 0.45
    }

    private static func looksLikeLabRow(_ text: String) -> Bool {
        let hasParenCode = text.range(of: #"[\(（][A-Za-z0-9#%/\-]{1,16}[\)）]"#, options: .regularExpression) != nil
        let hasRange = text.range(of: #"(?:\d+(?:\.\d+)?\s*[-~～—–−－]\s*\d+(?:\.\d+)?|[<>≤≥]\s*\d+(?:\.\d+)?)"#, options: .regularExpression) != nil
        let hasUnit = text.range(of: #"(?:mg/L|g/L|10\^?(?:\d+|C|g|q)/L|10[⁰¹²³⁴⁵⁶⁷⁸⁹]+/L|fL|pg|IU/L|U/L|mmol/L|umol/L|μmol/L|mEq/L|%|个/HP|个/LP)"#, options: [.regularExpression, .caseInsensitive]) != nil
        return (hasParenCode && (hasRange || hasUnit)) || (hasRange && hasUnit)
    }

    private static func parseSingleLabRow(
        _ row: VisualRow,
        columns: TableColumns,
        activeSection: inout String
    ) -> LabIndicatorItem? {
        // 排除表头残留、说明文本与长句解释
        let joined = row.joinedText
        if joined.count > 150
            || joined.contains("编号:")
            || joined.contains("宠物名:")
            || joined.contains("样本类型:")
            || joined.contains("检测时间:")
            || joined.contains("报告时间:")
            || joined.contains("结果说明")
            || joined.contains("临床意义") {
            return nil
        }
        // 纯分组小标题（如 "肝功能"、"肾功能"），更新 section 后返回 nil
        if row.boxes.count == 1 && !joined.containsAnyDigit {
            let trimmed = joined.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= 2 && trimmed.count <= 14 {
                activeSection = trimmed
            }
            return nil
        }

        // 将行内每个框拆分出干净 token（保留 box 的 midX 用于列判定）
        var tokens: [(text: String, midX: CGFloat)] = []
        for box in row.boxes {
            let clean = box.normalized.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            // 如果单框内含多列空格（例如 Vision 把一整行合成一个框），按空白或列边界模式切分
            let subParts = splitMergedTableCell(clean)
            if subParts.count == 1 {
                tokens.append((subParts[0], box.midX))
            } else {
                let step = box.box.width / CGFloat(subParts.count)
                for (i, part) in subParts.enumerated() {
                    let approxX = box.box.minX + step * (CGFloat(i) + 0.5)
                    tokens.append((part, approxX))
                }
            }
        }
        guard tokens.count >= 2 else { return nil }

        // 1. 提取参考范围 token（从右往左找最匹配的区间，避免把项目序号 "1-2" 误当成参考范围）
        var refIndex: Int? = nil
        var refText = ""
        for idx in stride(from: tokens.count - 1, through: 1, by: -1) {
            let candidate = tokens[idx].text
            if isReferenceRangeToken(candidate) {
                refIndex = idx
                refText = normalizeReferenceString(candidate)
                break
            }
        }

        // 2. 提取单位 token（优先在参考范围左侧查找；避免误抓最右侧状态图标被错识成的 "%" 或 "s"）
        var unitIndex: Int? = nil
        var unitText = ""
        let searchUpperBound = refIndex ?? tokens.count
        for idx in 1..<searchUpperBound {
            if let repairedUnit = parseUnitToken(tokens[idx].text) {
                unitIndex = idx
                unitText = repairedUnit
                break
            }
        }
        if unitIndex == nil, let refIdx = refIndex, refIdx + 1 < tokens.count {
            let candidate = tokens[refIdx + 1].text
            if candidate.count >= 2, let repairedUnit = parseUnitToken(candidate) {
                unitIndex = refIdx + 1
                unitText = repairedUnit
            }
        }

        // 3. 提取结果值 token（位于名称之后、参考范围之前的数值或定性结果）
        var valueIndex: Int? = nil
        var valueText = ""

        // 若有表头 resultX 提示且存在候选数字，优先选最接近 resultX 的数字；否则优先紧邻单位/参考范围左侧的值
        var valueCandidates: [(index: Int, text: String, dist: CGFloat)] = []
        for idx in 1..<searchUpperBound {
            if idx == unitIndex { continue }
            let t = tokens[idx].text
            if isResultValueToken(t) {
                let dist = columns.resultX.map { abs(tokens[idx].midX - $0) } ?? CGFloat(searchUpperBound - idx)
                valueCandidates.append((idx, normalizeResultToken(t), dist))
            }
        }
        if let bestVal = valueCandidates.min(by: { $0.dist < $1.dist }) {
            valueIndex = bestVal.index
            valueText = bestVal.text
        }

        // 如果还是没结果且也没参考范围，大概率不是指标行
        guard valueIndex != nil || refIndex != nil else { return nil }

        // 4. 提取指标名称与代号（由左侧非数值/非单位/非参考列组成）
        let leftBoundary = [valueIndex, unitIndex, refIndex].compactMap { $0 }.min() ?? tokens.count
        var nameTokens = Array(tokens[0..<leftBoundary].map(\.text))
        while nameTokens.count >= 2, let last = nameTokens.last {
            let normLast = normalizeResultToken(last)
            let isDupValue = !valueText.isEmpty && normLast == valueText
            let isTrailingDecimal = normLast.range(of: #"^\d+\.\d+$"#, options: .regularExpression) != nil
            if isDupValue || isTrailingDecimal {
                nameTokens.removeLast()
            } else {
                break
            }
        }
        var dedupedNameTokens: [String] = []
        for tok in nameTokens {
            let cleanTok = tok.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTok.isEmpty else { continue }
            if let prev = dedupedNameTokens.last,
               compactComparisonKey(prev) == compactComparisonKey(cleanTok) {
                continue
            }
            dedupedNameTokens.append(cleanTok)
        }
        nameTokens = dedupedNameTokens
        let combinedName = nameTokens.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !combinedName.isEmpty, combinedName.count <= 64 else { return nil }
        // 排除图表标签（如 "图1: 犬C反应蛋白"）
        if combinedName.hasPrefix("图") && combinedName.contains(":") { return nil }

        let nameParts = parseItemNameAndCode(from: nameTokens)
        guard !nameParts.name.isEmpty || !nameParts.code.isEmpty else { return nil }

        // 更新分组（如 "1.白细胞数(WBC)" -> "白细胞"；"2.红细胞数(RBC)" -> "红细胞"）
        if let topSection = inferMajorSection(from: nameParts.indexPrefix, name: nameParts.name) {
            activeSection = topSection
        }

        // 5. 提取尾部的结论 / 异常标记（例如 "轻度炎症"、"偏高"、"↑"、"+"）
        var conclusionParts: [String] = []
        let rightStart = Swift.max((refIndex ?? -1) + 1, (valueIndex ?? 0) + 1)
        if rightStart < tokens.count {
            for idx in rightStart..<tokens.count {
                if idx == unitIndex || idx == refIndex || idx == valueIndex { continue }
                let t = tokens[idx].text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty && !isPureNoiseFlagSymbol(t) {
                    conclusionParts.append(t)
                }
            }
        }
        let conclusionText = conclusionParts.joined(separator: " ")

        return LabIndicatorItem(
            indexPrefix: nameParts.indexPrefix,
            code: nameParts.code,
            name: nameParts.name,
            sectionName: activeSection,
            valueText: valueText,
            unit: unitText,
            referenceText: refText,
            conclusion: conclusionText
        )
    }

    private static func splitMergedTableCell(_ text: String) -> [String] {
        var working = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !working.isEmpty else { return [] }

        // 1. 先聚合可能被空格拆散的参考区间、比较符与单位（避免后续按空格切分打断）
        let compactPatterns: [(String, String)] = [
            (#"(\d)\s*[-~～—–−－]\s*(\d)"#, "$1-$2"),
            (#"([<>≤≥]=?)\s*(\d)"#, "$1$2"),
            (#"(10\^\d+)\s*/\s*([Ll])"#, "$1/$2"),
            (#"(mg|ug|μg|ng|pg|g|mmol|umol|μmol|IU|U|mIU|K|M)\s*/\s*(L|dL|mL|uL|μL)"#, "$1/$2")
        ]
        for (pat, tmpl) in compactPatterns {
            if let regex = try? NSRegularExpression(pattern: pat, options: .caseInsensitive) {
                working = regex.stringByReplacingMatches(
                    in: working,
                    range: NSRange(working.startIndex..., in: working),
                    withTemplate: tmpl
                )
            }
        }

        // 2. 在无空格粘连的列边界插入空格（如 "54.53%"、"(NEU#)12.15"、"10^9/L4.3-16.5"）
        let boundaryPatterns: [(String, String)] = [
            (#"([\)\）])(?=[<>≤≥]?\d)"#, "$1 "),
            (#"(\d)(%)"#, "$1 $2"),
            (#"((?:10\^?\d+/[Ll]|mg/[Ll]|g/[Ll]|mmol/[Ll]|umol/[Ll]|U/[Ll]|fL|pg|%))(?=[<>≤≥]?\d)"#, "$1 "),
            (#"(\d)(?=(?:10\^\d+/|mg/|g/|mmol/|umol/|U/|fL|pg))"#, "$1 ")
        ]
        for (pat, tmpl) in boundaryPatterns {
            if let regex = try? NSRegularExpression(pattern: pat, options: .caseInsensitive) {
                working = regex.stringByReplacingMatches(
                    in: working,
                    range: NSRange(working.startIndex..., in: working),
                    withTemplate: tmpl
                )
            }
        }

        // 3. 按空白切分，并将独立序号前缀（如 "1." / "1-2."）重新粘合回其后的项目名
        let rawWords = working.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        guard rawWords.count >= 2 else { return [working] }

        var merged: [String] = []
        var i = 0
        while i < rawWords.count {
            let word = rawWords[i]
            if i + 1 < rawWords.count,
               word.range(of: #"^\d{1,2}(?:-\d{1,2})?[\.\、]$"#, options: .regularExpression) != nil,
               !isResultValueToken(rawWords[i + 1]),
               !isReferenceRangeToken(rawWords[i + 1]) {
                merged.append("\(word)\(rawWords[i + 1])")
                i += 2
            } else {
                merged.append(word)
                i += 1
            }
        }
        return merged
    }

    private static func parseItemNameAndCode(from rawTokens: [String]) -> (indexPrefix: String, code: String, name: String) {
        var working = rawTokens.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        var indexPrefix = ""

        // 提取序号前缀如 "1." / "1-2." / "2-11."（兼容横杠变体及偶发漏点）
        if let idxRegex = try? NSRegularExpression(pattern: #"^(\d{1,2}(?:[-–—]\d{1,2})?)(?:\s*[\.\、]\s*|\s+(?=[\u{4e00}-\u{9fff}A-Za-z]))(.+)$"#),
           let match = idxRegex.firstMatch(in: working, range: NSRange(working.startIndex..., in: working)),
           let r1 = Range(match.range(at: 1), in: working),
           let r2 = Range(match.range(at: 2), in: working) {
            indexPrefix = String(working[r1])
                .replacingOccurrences(of: "–", with: "-")
                .replacingOccurrences(of: "—", with: "-")
            working = String(working[r2]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let tightIdxRegex = try? NSRegularExpression(pattern: #"^(\d{1,2}-\d{1,2})([\u{4e00}-\u{9fff}].+)$"#),
                  let match = tightIdxRegex.firstMatch(in: working, range: NSRange(working.startIndex..., in: working)),
                  let r1 = Range(match.range(at: 1), in: working),
                  let r2 = Range(match.range(at: 2), in: working) {
            indexPrefix = String(working[r1])
            working = String(working[r2]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // 清理末尾残留的星号或点号
        working = working.replacingOccurrences(of: #"[\s\*•·\.]+$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // 若同一行被误拼接了多段「指标名 (CODE)」，提纯为单段
        if let extracted = LabIndicatorCatalog.extractRepeatedNameAndCode(from: working),
           !extracted.code.isEmpty {
            return (indexPrefix, extracted.code, extracted.name)
        }

        // 形态 A: "白细胞数(WBC)" 或 "中性杆状核粒细胞百分比(NST/WBC)"
        if let parenRegex = try? NSRegularExpression(pattern: #"^(.+?)\s*[\(（]\s*([A-Za-z0-9#%/\-]{1,16})\s*[\)）]\s*$"#),
           let match = parenRegex.firstMatch(in: working, range: NSRange(working.startIndex..., in: working)),
           let rName = Range(match.range(at: 1), in: working),
           let rCode = Range(match.range(at: 2), in: working) {
            let name = String(working[rName]).trimmingCharacters(in: .whitespacesAndNewlines)
            let code = String(working[rCode]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (indexPrefix, code, name)
        }

        // 形态 A2: 偶发末尾右括号被裁掉，如 "中性多分叶核粒细胞百分比(NSH/WBC"
        if let openParenRegex = try? NSRegularExpression(pattern: #"^(.+?)\s*[\(（]\s*([A-Za-z0-9#%/\-]{2,16})$"#),
           let match = openParenRegex.firstMatch(in: working, range: NSRange(working.startIndex..., in: working)),
           let rName = Range(match.range(at: 1), in: working),
           let rCode = Range(match.range(at: 2), in: working) {
            let name = String(working[rName]).trimmingCharacters(in: .whitespacesAndNewlines)
            let code = String(working[rCode]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (indexPrefix, code, name)
        }

        // 形态 B: 多列分开 "[cCRP, 犬C反应蛋白]" 或 "[ALT 谷丙转氨酶]"
        if rawTokens.count >= 2 {
            let first = rawTokens[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let rest = rawTokens.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if isLikelyIndicatorCode(first) && !rest.isEmpty {
                return (indexPrefix, first, rest)
            }
            if isLikelyIndicatorCode(rest) && !first.isEmpty {
                return (indexPrefix, rest, first)
            }
        }

        // 形态 C: 单个字符串内包含英文代号前缀或后缀
        if isLikelyIndicatorCode(working) {
            return (indexPrefix, working, working)
        }

        return (indexPrefix, "", working)
    }

    private static func isLikelyIndicatorCode(_ text: String) -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= 1 && clean.count <= 16 else { return false }
        return clean.range(of: #"^[A-Za-z][A-Za-z0-9#%/\-]*$"#, options: .regularExpression) != nil
    }

    private static func inferMajorSection(from indexPrefix: String, name: String) -> String? {
        guard !indexPrefix.isEmpty, !indexPrefix.contains("-") else { return nil }
        if name.contains("白细胞") || name.contains("WBC") { return "白细胞" }
        if name.contains("红细胞") || name.contains("RBC") { return "红细胞" }
        if name.contains("血小板") || name.contains("PLT") { return "血小板" }
        return nil
    }

    private static func isReferenceRangeToken(_ text: String) -> Bool {
        let s = normalizeReferenceString(text)
        if s.range(of: #"^\d+(?:\.\d+)?\s*-\s*\d+(?:\.\d+)?$"#, options: .regularExpression) != nil {
            return true
        }
        if s.range(of: #"^[<>≤≥]=?\s*\d+(?:\.\d+)?$"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    private static func normalizeReferenceString(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "～", with: "-")
            .replacingOccurrences(of: "~", with: "-")
            .replacingOccurrences(of: "—", with: "-")
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "－", with: "-")
            .replacingOccurrences(of: "--", with: "-")
            .replacingOccurrences(of: " ", with: "")
    }

    private static func parseUnitToken(_ text: String) -> String? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
        guard !s.isEmpty && s.count <= 20 else { return nil }
        if s.hasPrefix("×") || s.hasPrefix("x") || s.hasPrefix("*") {
            let tail = String(s.dropFirst())
            if tail.hasPrefix("10") {
                s = tail
            }
        }

        // 修复常见 OCR 单位识别错误
        let unitReplacements: [(String, String)] = [
            ("109/L", "10^9/L"),
            ("10^9/l", "10^9/L"),
            ("10^9/1", "10^9/L"),
            ("10^9/i", "10^9/L"),
            ("10^C/L", "10^9/L"),
            ("10^g/L", "10^9/L"),
            ("10^q/L", "10^9/L"),
            ("10^a/L", "10^9/L"),
            ("10°/L", "10^9/L"),
            ("10*9/L", "10^9/L"),
            ("10A9/L", "10^9/L"),
            ("10⁹/L", "10^9/L"),
            ("10⁹/l", "10^9/L"),
            ("1012/L", "10^12/L"),
            ("10^12/l", "10^12/L"),
            ("10^12/1", "10^12/L"),
            ("10^12/i", "10^12/L"),
            ("10*12/L", "10^12/L"),
            ("10A12/L", "10^12/L"),
            ("10^1z/L", "10^12/L"),
            ("10¹²/L", "10^12/L"),
            ("10¹²/l", "10^12/L"),
            ("mg/l", "mg/L"),
            ("mg/1", "mg/L"),
            ("g/l", "g/L"),
            ("g/1", "g/L"),
            ("fl", "fL"),
            ("f1", "fL"),
            ("u/l", "U/L"),
            ("iu/l", "IU/L"),
            ("mmol/l", "mmol/L"),
            ("umol/l", "umol/L"),
            ("μmol/l", "μmol/L")
        ]
        for (old, new) in unitReplacements {
            if s == old || s.caseInsensitiveCompare(old) == .orderedSame {
                s = new
            }
        }

        let unitPatterns = [
            #"^10\^?\d+/[Ll]$"#,
            #"^10[⁰¹²³⁴⁵⁶⁷⁸⁹]+/[Ll]$"#,
            #"^(?:mg|ug|μg|ng|pg|g|mmol|umol|μmol|IU|U|mIU|K|M)/(?:L|dL|mL|uL|μL)$"#,
            #"^(?:fL|pg|%|s|sec|mmHg|kPa|mEq/L|个/HP|个/LP)$"#
        ]
        for pat in unitPatterns {
            if s.range(of: pat, options: [.regularExpression, .caseInsensitive]) != nil {
                return s
            }
        }
        return nil
    }

    private static func isResultValueToken(_ text: String) -> Bool {
        let s = normalizeResultToken(text)
        if s.range(of: #"^[<>≤≥]?\d+(?:\.\d+)?$"#, options: .regularExpression) != nil {
            return true
        }
        let qualitative = ["阴性", "阳性", "弱阳性", "强阳性", "未见", "正常", "异常", "+", "++", "+++", "-", "±"]
        return qualitative.contains(s)
    }

    private static func normalizeResultToken(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: " ", with: "")
    }

    private static func isPureNoiseFlagSymbol(_ text: String) -> Bool {
        // 报告 2 最右侧低/正常/高爪印可能被 OCR 识别为单个无意义符号
        let noise: Set<String> = ["*", "•", "·", "🐾", "|", "/"]
        return noise.contains(text)
    }

    // MARK: - Narrative / Imaging / Clinical Hints Parser

    private static func parseNarrativeSections(
        from rows: [VisualRow]
    ) -> (findings: [ReportFindingItem], impressions: [String], clinicalHints: [String]) {
        enum SectionKind {
            case none
            case findings
            case impressions
            case clinicalHints
        }

        var currentSection: SectionKind = .none
        var findingsLines: [String] = []
        var impressionLines: [String] = []
        var hintLines: [String] = []

        for row in rows {
            let line = row.joinedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            // 忽略页眉/页脚模板行
            if line.contains("此报告仅对此样本负责")
                || line.contains("该报告仅对此次结果负责")
                || line.contains("报告为人工手动输入")
                || (line.contains("编号:") && (line.contains("宠物名:") || line.contains("报告时间:")))
                || line.range(of: #"^\d+/\d+$"#, options: .regularExpression) != nil {
                continue
            }

            if line.contains("报告医生:") || line.contains("报告时间:") {
                if currentSection == .findings || currentSection == .impressions {
                    currentSection = .none
                }
                continue
            }

            if line.contains("腹部超声可见") || line.contains("超声可见") || line.contains("超声所见") || line.contains("检查所见") || line.contains("影像所见") || line.contains("镜检所见") {
                currentSection = .findings
                let stripped = stripSectionHeading(line, headings: ["腹部超声可见", "超声可见", "超声所见", "检查所见", "影像所见", "镜检所见"])
                if !stripped.isEmpty {
                    findingsLines.append(stripped)
                }
                continue
            }

            if line.contains("检查印象") || line.contains("超声提示") || line.contains("影像提示") || line.contains("诊断印象") || line.contains("诊断结论") || line.contains("诊断意见") {
                currentSection = .impressions
                let stripped = stripSectionHeading(line, headings: ["检查印象", "超声提示", "影像提示", "诊断印象", "诊断结论", "诊断意见"])
                if !stripped.isEmpty {
                    impressionLines.append(stripped)
                }
                continue
            }

            if line.contains("临床诊断提示") || line.contains("结果说明和临床意义") || line.hasPrefix("临床意义") || line.hasPrefix("结果说明") {
                currentSection = .clinicalHints
                let stripped = stripSectionHeading(line, headings: ["临床诊断提示", "结果说明和临床意义"])
                if !stripped.isEmpty {
                    hintLines.append(stripped)
                } else if line.hasPrefix("临床意义") || line.hasPrefix("结果说明") {
                    hintLines.append(line)
                }
                continue
            }

            switch currentSection {
            case .findings:
                findingsLines.append(line)
            case .impressions:
                impressionLines.append(line)
            case .clinicalHints:
                hintLines.append(line)
            case .none:
                break
            }
        }

        let mergedFindings = mergeNumberedItems(from: findingsLines)
            .map { item -> ReportFindingItem in
                ReportFindingItem(indexNumber: item.index, content: item.body)
            }
            .sorted { lhs, rhs in
                let lNum = Int(lhs.indexNumber) ?? Int.max
                let rNum = Int(rhs.indexNumber) ?? Int.max
                return lNum < rNum
            }

        let mergedImpressions = mergeNumberedItems(from: impressionLines)
            .sorted { (Int($0.index) ?? Int.max) < (Int($1.index) ?? Int.max) }
            .map { $0.body }

        let mergedHints = mergeNumberedItems(from: hintLines)
            .sorted { (Int($0.index) ?? Int.max) < (Int($1.index) ?? Int.max) }
            .map { item in
                item.index.isEmpty ? item.body : "\(item.index). \(item.body)"
            }

        return (mergedFindings, mergedImpressions, mergedHints)
    }

    private static func stripSectionHeading(_ line: String, headings: [String]) -> String {
        var result = line
        for heading in headings {
            if let range = result.range(of: heading) {
                let tail = String(result[range.upperBound...])
                    .trimmingCharacters(in: CharacterSet(charactersIn: " :：()（）\t"))
                return tail
            }
        }
        return ""
    }

    private static func mergeNumberedItems(from lines: [String]) -> [(index: String, body: String)] {
        var expandedLines: [String] = []
        let inlineSplitRegex = try? NSRegularExpression(
            pattern: #"(?<=[\s。；;，,】\]\)）])(\d{1,2}[\.、]\s*(?=[\[【\u{4e00}-\u{9fff}]))"#
        )
        for raw in lines {
            var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            // 修复条目1前被 OCR 误识为 "I." / "l." / "|." 的情况（如 "I. 【NST#>" -> "1. 【NST#>"）
            if trimmed.range(of: #"^[Il\|][\.、]\s*[\[【]"#, options: .regularExpression) != nil {
                trimmed = "1" + String(trimmed.dropFirst())
            }
            if let inlineSplitRegex {
                let ns = trimmed as NSString
                let replaced = inlineSplitRegex.stringByReplacingMatches(
                    in: trimmed,
                    range: NSRange(location: 0, length: ns.length),
                    withTemplate: "\n$1"
                )
                expandedLines.append(contentsOf: replaced.components(separatedBy: .newlines))
            } else {
                expandedLines.append(trimmed)
            }
        }

        var items: [(index: String, body: String)] = []
        let numRegex = try? NSRegularExpression(pattern: #"^(\d{1,2})(?:[\.、,\)\）]\s*|\s+(?=[\[【]))(.*)$"#)

        for raw in expandedLines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if let numRegex,
               let match = numRegex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let rIdx = Range(match.range(at: 1), in: line),
               let rBody = Range(match.range(at: 2), in: line) {
                let idxStr = String(line[rIdx])
                let bodyStr = String(line[rBody]).trimmingCharacters(in: .whitespacesAndNewlines)
                items.append((idxStr, bodyStr))
            } else if !items.isEmpty {
                items[items.count - 1].body += line
            } else {
                items.append(("", line))
            }
        }

        return items.compactMap { item in
            let cleanedBody = ReportFindingItem.deduplicateRepeatedTail(
                in: item.body.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            guard !cleanedBody.isEmpty else { return nil }
            return (item.index, cleanedBody)
        }
    }

    // MARK: - OCR Text Normalization & Image Helpers

    private static func normalizeOCRText(_ input: String) -> String {
        var s = input
        let replacements: [(String, String)] = [
            ("％", "%"),
            ("：", ":"),
            ("＞", ">"),
            ("＜", "<"),
            ("≥", ">="),
            ("≤", "<="),
            ("　", " "),
            ("住别", "性别"),
            ("性另", "性别"),
            ("性刖", "性别"),
            ("呢称", "昵称"),
            ("尼称", "昵称"),
            ("年令", "年龄"),
            ("年岭", "年龄"),
            ("编亏", "编号"),
            ("编弓", "编号"),
            ("白细跑", "白细胞"),
            ("红细跑", "红细胞"),
            ("血小扳", "血小板"),
            ("蛋白原", "蛋白"),
            ("轻度炎定", "轻度炎症"),
        ]
        for (old, new) in replacements {
            s = s.replacingOccurrences(of: old, with: new)
        }
        // 修复小数点间被 OCR 拆出的空格（如 "22 . 27" -> "22.27"）
        if let regex = try? NSRegularExpression(pattern: #"(\d)\s*[\.]\s*(\d)"#) {
            let range = NSRange(s.startIndex..., in: s)
            s = regex.stringByReplacingMatches(in: s, range: range, withTemplate: "$1.$2")
        }
        return s
    }

    private static func uprightUIImage(_ image: UIImage) -> UIImage {
        guard image.imageOrientation != .up else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }

    private static func rotatedUIImage(_ image: UIImage, radians: CGFloat) -> UIImage {
        let origSize = image.size
        let swapAxes = abs(abs(radians) - .pi / 2) < 0.01
        let targetSize = swapAxes ? CGSize(width: origSize.height, height: origSize.width) : origSize
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        return UIGraphicsImageRenderer(size: targetSize, format: format).image { ctx in
            let cg = ctx.cgContext
            cg.translateBy(x: targetSize.width / 2, y: targetSize.height / 2)
            cg.rotate(by: radians)
            image.draw(in: CGRect(x: -origSize.width / 2, y: -origSize.height / 2, width: origSize.width, height: origSize.height))
        }
    }

    private static func normalizedCGImage(from image: UIImage) -> CGImage? {
        if let cg = image.cgImage {
            return cg
        }
        let renderer = UIGraphicsImageRenderer(size: image.size)
        let rendered = renderer.image { _ in
            image.draw(at: .zero)
        }
        return rendered.cgImage
    }
}

private extension String {
    var containsAnyDigit: Bool {
        rangeOfCharacter(from: .decimalDigits) != nil
    }
}

/// 系统文档相机扫描器（自动切边、透视拉直、支持连续拍摄多页化验单）
struct DocumentScannerPicker: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let onPagesScanned: ([UIImage]) -> Void
    let onError: (String) -> Void

    static var isSupported: Bool {
        VNDocumentCameraViewController.isSupported
    }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let scanner = VNDocumentCameraViewController()
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        private let parent: DocumentScannerPicker

        init(parent: DocumentScannerPicker) {
            self.parent = parent
        }

        func documentCameraViewController(
            _ controller: VNDocumentCameraViewController,
            didFinishWith scan: VNDocumentCameraScan
        ) {
            var images: [UIImage] = []
            for idx in 0..<scan.pageCount {
                images.append(scan.imageOfPage(at: idx))
            }
            parent.dismiss()
            if !images.isEmpty {
                parent.onPagesScanned(images)
            }
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            parent.dismiss()
        }

        func documentCameraViewController(
            _ controller: VNDocumentCameraViewController,
            didFailWithError error: Error
        ) {
            parent.dismiss()
            parent.onError(error.localizedDescription)
        }
    }
}
