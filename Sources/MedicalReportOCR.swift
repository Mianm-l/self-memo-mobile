import CoreImage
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

    struct TextBox {
        let text: String
        let normalized: String
        let box: CGRect
        let leftMidY: CGFloat
        let rightMidY: CGFloat
        let confidence: Float
        let isStrip: Bool

        init(
            text: String,
            normalized: String,
            box: CGRect,
            leftMidY: CGFloat? = nil,
            rightMidY: CGFloat? = nil,
            confidence: Float = 1.0,
            isStrip: Bool = false
        ) {
            self.text = text
            self.normalized = normalized
            self.box = box
            self.leftMidY = leftMidY ?? box.midY
            self.rightMidY = rightMidY ?? box.midY
            self.confidence = confidence
            self.isStrip = isStrip
        }

        var midX: CGFloat { box.midX }
        var midY: CGFloat { box.midY }
    }

    /// 逐页识别结果的缓存：以图片对象为键，加拍或删页后已有的页不必重新识别。
    /// 只存文字框和两个标记，不存页面图——补识别要用的页面图在命中时按同一步骤现做，内存占用与不缓存时一致。
    /// 条目会持有图片本身，这样图片对象不会被回收后再分配给别的图片、造成误命中
    final class PageCache {
        struct Entry {
            let image: UIImage
            /// 识别时是否按首页处理；角色变了的页不能复用
            let isFirstPage: Bool
            let boxes: [TextBox]
            /// 当时的结果是否来自整张原图（而不是透视拉正后的图）
            let usedFullFrame: Bool
            /// 当时为了让文字方向正确而物理旋转图像的角度（弧度），没旋转就是 0
            let rotationRadians: CGFloat
        }

        private let lock = NSLock()
        private var entries: [ObjectIdentifier: Entry] = [:]

        func entry(for image: UIImage, isFirstPage: Bool) -> Entry? {
            lock.lock()
            defer { lock.unlock() }
            guard let entry = entries[ObjectIdentifier(image)], entry.isFirstPage == isFirstPage else {
                return nil
            }
            return entry
        }

        func store(_ entry: Entry) {
            lock.lock()
            defer { lock.unlock() }
            entries[ObjectIdentifier(entry.image)] = entry
        }

        /// 丢掉不在 images 里的条目（比如已被删掉的页）
        func retainOnly(_ images: [UIImage]) {
            lock.lock()
            defer { lock.unlock() }
            let keep = Set(images.map { ObjectIdentifier($0) })
            entries = entries.filter { keep.contains($0.key) }
        }
    }

    private static let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false])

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
        try await recognize(images: images, cache: nil)
    }

    /// 与 recognize(images:) 相同。传入 cache 时，已经识别过且角色没变（是否首页）的页不再整页重新识别，
    /// 只重做「透视拉正 + 清晰化」得到同一张页面图（后面的补识别要用）；加拍一页的耗时从 N 页降到 1 页
    static func recognize(images: [UIImage], cache: PageCache?) async throws -> ScannedMedicalReportDraft {
        let validImages = images.filter { $0.size.width > 0 && $0.size.height > 0 }
        guard !validImages.isEmpty else {
            return ScannedMedicalReportDraft()
        }

        return try await Task.detached(priority: .userInitiated) {
            var pages: [PageExtraction] = []
            for (index, img) in validImages.enumerated() {
                let isFirstPage = index == 0
                let upright = uprightUIImage(img)
                let pageBoxes: [TextBox]
                let renderedImage: UIImage
                if let cached = cache?.entry(for: img, isFirstPage: isFirstPage) {
                    pageBoxes = cached.boxes
                    renderedImage = pageImageForReuse(
                        upright,
                        usedFullFrame: cached.usedFullFrame,
                        rotationRadians: cached.rotationRadians
                    )
                } else {
                    let extracted = try recognizePreparedImage(upright, isFirstPage: isFirstPage)
                    let enrichedBoxes = enrichDensePortraitBoxesIfNeeded(
                        baseBoxes: extracted.boxes,
                        orientedImage: extracted.orientedImage
                    )
                    pageBoxes = deduplicateOverlappingBoxes(enrichedBoxes)
                    renderedImage = extracted.orientedImage
                    cache?.store(
                        PageCache.Entry(
                            image: img,
                            isFirstPage: isFirstPage,
                            boxes: pageBoxes,
                            usedFullFrame: extracted.usedFullFrame,
                            rotationRadians: extracted.rotationRadians
                        )
                    )
                }
                pages.append(PageExtraction(pageIndex: index, boxes: pageBoxes, renderedImage: renderedImage))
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

    /// 对手机拍照的报告进行自动文档边界检测与透视拉直（剥离桌面/键盘背景并拉平倾斜边角），若裁切偏小则与原图结果择优
    private static func recognizePreparedImage(
        _ uprightImage: UIImage,
        isFirstPage: Bool
    ) throws -> (boxes: [TextBox], orientedImage: UIImage, usedFullFrame: Bool, rotationRadians: CGFloat) {
        let (rectified, wasCropped) = rectifyDocumentIfDetected(uprightImage)
        let preparedRectified = enhanceImageForOCR(rectified)
        let primary = try recognizeImageBoxesWithAutoOrientation(preparedRectified, isFirstPage: isFirstPage)

        // 若透视裁切区域偏小或有效医疗关键词不足，再对未裁切增强原图做一次兜底比对，防止误裁标题/表头
        if wasCropped && (medicalKeywordScore(boxes: primary.boxes) < 4 || primary.boxes.count < 14) {
            let preparedFull = enhanceImageForOCR(uprightImage)
            if let fallback = try? recognizeImageBoxesWithAutoOrientation(preparedFull, isFirstPage: isFirstPage) {
                let primaryQuality = medicalKeywordScore(boxes: primary.boxes) * 12 + Swift.min(primary.boxes.count, 80)
                let fallbackQuality = medicalKeywordScore(boxes: fallback.boxes) * 12 + Swift.min(fallback.boxes.count, 80)
                if fallbackQuality > primaryQuality + 6 {
                    return (fallback.boxes, fallback.orientedImage, true, fallback.rotationRadians)
                }
            }
        }
        return (primary.boxes, primary.orientedImage, false, primary.rotationRadians)
    }

    /// 缓存命中时按 recognizePreparedImage 的同一步骤现做页面图：默认用透视拉正后的图，
    /// 当时是整张原图的兜底结果胜出时就用整张原图；当时为摆正文字旋转过的话，再旋转同样的角度
    private static func pageImageForReuse(
        _ uprightImage: UIImage,
        usedFullFrame: Bool,
        rotationRadians: CGFloat
    ) -> UIImage {
        let base: UIImage
        if usedFullFrame {
            base = enhanceImageForOCR(uprightImage)
        } else {
            let (rectified, _) = rectifyDocumentIfDetected(uprightImage)
            base = enhanceImageForOCR(rectified)
        }
        return rotationRadians == 0 ? base : rotatedUIImage(base, radians: rotationRadians)
    }

    private static func rectifyDocumentIfDetected(_ uprightImage: UIImage) -> (image: UIImage, wasCropped: Bool) {
        guard let cgImage = normalizedCGImage(from: uprightImage) else {
            return (uprightImage, false)
        }
        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)
        guard imgW >= 200, imgH >= 200 else {
            return (uprightImage, false)
        }

        let request = VNDetectDocumentSegmentationRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return (uprightImage, false)
        }

        guard let obs = request.results?.first, obs.confidence >= 0.5 else {
            return (uprightImage, false)
        }

        let bbox = obs.boundingBox
        guard bbox.width >= 0.42, bbox.height >= 0.42 else {
            return (uprightImage, false)
        }

        let corners = [obs.topLeft, obs.topRight, obs.bottomRight, obs.bottomLeft]
        let quadArea = polygonArea(corners)
        guard quadArea >= 0.25 else {
            return (uprightImage, false)
        }

        // 若已基本铺满整张图（如系统文档扫描器产出的切边图），无需二次透视重采样
        let alreadyFullFrame = quadArea >= 0.90 && corners.allSatisfy { pt in
            (pt.x <= 0.04 || pt.x >= 0.96) && (pt.y <= 0.04 || pt.y >= 0.96)
        }
        if alreadyFullFrame {
            return (uprightImage, false)
        }

        // 仅向外微调 0.3% 边界，避免纸张紧贴白色键盘时把外围按键误框入裁剪画面
        let cx = (obs.topLeft.x + obs.topRight.x + obs.bottomLeft.x + obs.bottomRight.x) * 0.25
        let cy = (obs.topLeft.y + obs.topRight.y + obs.bottomLeft.y + obs.bottomRight.y) * 0.25
        func expandedPixelPoint(_ p: CGPoint) -> CIVector {
            let ex = Swift.max(0.0, Swift.min(1.0, cx + (p.x - cx) * 1.003))
            let ey = Swift.max(0.0, Swift.min(1.0, cy + (p.y - cy) * 1.003))
            return CIVector(x: ex * imgW, y: ey * imgH)
        }

        let ciInput = CIImage(cgImage: cgImage)
        guard let filter = CIFilter(name: "CIPerspectiveCorrection") else {
            return (uprightImage, false)
        }
        filter.setValue(ciInput, forKey: kCIInputImageKey)
        filter.setValue(expandedPixelPoint(obs.topLeft), forKey: "inputTopLeft")
        filter.setValue(expandedPixelPoint(obs.topRight), forKey: "inputTopRight")
        filter.setValue(expandedPixelPoint(obs.bottomLeft), forKey: "inputBottomLeft")
        filter.setValue(expandedPixelPoint(obs.bottomRight), forKey: "inputBottomRight")

        guard let output = filter.outputImage else {
            return (uprightImage, false)
        }
        let outExtent = output.extent
        guard outExtent.width >= 200, outExtent.height >= 200 else {
            return (uprightImage, false)
        }
        let aspect = Swift.max(outExtent.width / outExtent.height, outExtent.height / outExtent.width)
        guard aspect <= 3.5,
              let outCG = sharedCIContext.createCGImage(output, from: outExtent) else {
            return (uprightImage, false)
        }
        return (UIImage(cgImage: outCG, scale: 1.0, orientation: .up), true)
    }

    private static func polygonArea(_ pts: [CGPoint]) -> CGFloat {
        guard pts.count >= 3 else { return 0 }
        var sum: CGFloat = 0
        for i in pts.indices {
            let a = pts[i]
            let b = pts[(i + 1) % pts.count]
            sum += a.x * b.y - b.x * a.y
        }
        return abs(sum) * 0.5
    }

    /// 仅对低分辨率照片做温和 Lanczos 放大，避免锐化/强对比度滤镜破坏小字笔画与细短横线
    private static func enhanceImageForOCR(_ image: UIImage) -> UIImage {
        guard let cg = normalizedCGImage(from: image) else { return image }
        let w = CGFloat(cg.width)
        let h = CGFloat(cg.height)
        let longest = Swift.max(w, h)
        guard longest >= 100, longest < 2800 else { return image }

        let scale = Swift.min(2.6, 2900.0 / longest)
        guard scale > 1.08, let lanczos = CIFilter(name: "CILanczosScaleTransform") else {
            return image
        }
        lanczos.setValue(CIImage(cgImage: cg), forKey: kCIInputImageKey)
        lanczos.setValue(scale, forKey: kCIInputScaleKey)
        lanczos.setValue(1.0, forKey: kCIInputAspectRatioKey)
        guard let out = lanczos.outputImage,
              let outCG = sharedCIContext.createCGImage(out, from: out.extent) else {
            return image
        }
        return UIImage(cgImage: outCG, scale: 1.0, orientation: .up)
    }

    private static func recognizeImageBoxesWithAutoOrientation(
        _ uprightImage: UIImage,
        isFirstPage: Bool
    ) throws -> (boxes: [TextBox], orientedImage: UIImage, rotationRadians: CGFloat) {
        guard let cgImage = normalizedCGImage(from: uprightImage) else { return ([], uprightImage, 0) }
        var bestBoxes = try recognizeTextBoxes(cgImage: cgImage, orientation: .up)
        var bestImage = uprightImage
        var bestRotation: CGFloat = 0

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
                    bestRotation = radians
                    if medicalKeywordScore(boxes: bestBoxes) >= 4 {
                        break
                    }
                }
            }
        }
        return (bestBoxes, bestImage, bestRotation)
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
            "SPH#", "SPH%", "ACA#", "AGG#", "HEB#", "HEB%", "EPLT", "PLT", "PLT#", "APLT#",
            "PCT", "MPV", "PDW", "LPLT#", "LPLT/EPLT", "PDW-SD", "PDW-CV", "NEU#", "Neu#", "NST#",
            "NSG#", "NSH#", "LYM#", "Lym#", "SLYM#", "LLYM#", "MON#", "Mon#", "EOS#", "Eos#", "BAS#", "Bas#", "AWBC#",
            "Neu%", "Lym%", "Mon%", "Eos%", "Bas%", "NST/WBC", "NST/NEU", "NSH/WBC", "NSH/NEU",
            "cCRP", "fSAA", "SAA", "cPL", "fPL", "Cortisol", "Canine Cortisol",
            "TT4", "FT4", "TSH", "cTSH", "Canine TT4", "犬总甲状腺素", "总甲状腺素", "游离甲状腺素", "促甲状腺激素",
            "pH", "pCO2", "Hct", "tHb(est)", "Na+", "K+", "Ca++", "Cl-", "Ca++(7.4)", "Glu", "Lac",
            "cH+(T)", "pH(T)", "pCO2(T)", "cH+", "HCO3-act", "HCO3-std", "BE(ecf)", "BE(B)", "BB(B)",
            "ctCO2", "AnGap", "mOsm", "Na+/K+", "LAS", "DIFF", "MAS",
            "10^9/L", "10^12/L", "fL", "pg", "g/L", "g/dL", "mg/L", "U/L", "mmol/L", "umol/L", "nmol/L", "pmol/L",
            "μg/dL", "ug/dL", "mOsm/L", "mmHg", "个/ug", "个/LPF", "个/HPF",
            "海之大宠物医院", "世贸总院", "海之大宠物医院世贸总院", "化学发光免疫检测报告单", "血气报告单", "皮肤刮片镜检",
            "检测结果", "检测项目", "结果值", "参考范围", "基础值", "样本编号", "检测时间", "检验医生", "审核医生", "临床意义", "判读指南",
            "犬皮质醇", "马拉色真菌", "中性粒细胞", "巨噬细胞", "上皮细胞",
            "白细胞数目", "中性粒细胞数目", "淋巴细胞数目", "单核细胞数目", "嗜酸性粒细胞数目", "嗜碱性粒细胞数目",
            "中性粒细胞百分比", "淋巴细胞百分比", "单核细胞百分比", "嗜酸性粒细胞百分比", "嗜碱性粒细胞百分比",
            "红细胞数目", "血红蛋白", "红细胞压积", "平均红细胞体积", "平均红细胞血红蛋白含量", "平均红细胞血红蛋白浓度",
            "红细胞分布宽度变异系数", "红细胞分布宽度标准差", "血小板数目", "平均血小板体积", "血小板分布宽度", "血小板压积"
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
            let leftMidY = (obs.topLeft.y + obs.bottomLeft.y) * 0.5
            let rightMidY = (obs.topRight.y + obs.bottomRight.y) * 0.5
            return TextBox(
                text: raw,
                normalized: normalizeOCRText(raw),
                box: obs.boundingBox,
                leftMidY: leftMidY,
                rightMidY: rightMidY,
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
        let strongTableMarkers = ["检验项目", "项目名称", "检测项目", "测定结果", "参考范围", "参考区间", "参考值", "项目中文名", "中文参数名", "血液形态学", "52项", "九分类", "五分类"]
        let secondaryTableMarkers = ["WBC", "RBC", "EPLT", "PLT", "ALT", "CREA", "cCRP", "pCO2", "HCO3", "结果", "结果值", "检测结果", "单位", "血常规", "血气", "生化"]
        let narrativeMarkers = ["临床诊断提示", "结果说明", "临床意义", "检查所见", "腹部超声", "检查印象", "超声提示"]

        let strongHits = strongTableMarkers.filter { joined.localizedCaseInsensitiveContains($0) }.count
        let secondaryHits = secondaryTableMarkers.filter { joined.localizedCaseInsensitiveContains($0) }.count
        let isTableDensePage = strongHits >= 1 || secondaryHits >= 3
        let isNarrativeDensePage = narrativeMarkers.contains { joined.localizedCaseInsensitiveContains($0) }

        let heights = baseBoxes.map { $0.box.height }.sorted()
        let medianHeight = heights[heights.count / 2]
        let hasDenseOrSmallText = medianHeight < 0.019 || baseBoxes.count >= 18

        guard (isTableDensePage || isNarrativeDensePage) && hasDenseOrSmallText else {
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
        // 保持语言校正开启，避免中文项目名退化为繁体/形近错字（英文代号与单位由 customWords 保护）
        let useLanguageCorrection = true
        for (bandIdx, band) in bands.enumerated() {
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

            let isBottomBand = bandIdx == 0
            let isTopBand = bandIdx == bands.count - 1
            for box in detected {
                // 丢弃贴在内部切片边缘的半截裁断框（相邻重叠切片会完整覆盖）
                if !isTopBand && box.box.maxY > 0.965 { continue }
                if !isBottomBand && box.box.minY < 0.035 { continue }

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
                    leftMidY: actualMinY + box.leftMidY * actualSpan,
                    rightMidY: actualMinY + box.rightMidY * actualSpan,
                    confidence: box.confidence,
                    isStrip: true
                ))
            }
        }

        guard !stripBoxes.isEmpty else { return baseBoxes }
        // 以全页扫描为基准，再用高倍切片补充遗漏或置信度/结构质量更高的框
        return deduplicateOverlappingBoxes(baseBoxes + stripBoxes)
    }

    private static func medicalKeywordScore(boxes: [TextBox]) -> Int {
        let joined = boxes.map(\.normalized).joined(separator: " ")
        let anchors = ["报告", "医院", "宠物", "爱宠", "结果", "参考", "单位", "检测", "项目", "检验", "超声", "血液", "血气", "镜检", "印象", "医生", "医师"]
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
                    && boxesSignificantlyOverlap(existing.box, candidate.box, minYRatio: 0.48, minXRatio: 0.60) {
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
                if parentCompact.contains(childCompact) || childCoverageRatio(child.box, in: parent.box) >= 0.70 {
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
                    if curr.box.minX - prev.box.maxX > 0.008 {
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
        let candQuality = ocrTextQualityScore(candidate.normalized)
        let existQuality = ocrTextQualityScore(existing.normalized)
        if candQuality != existQuality {
            return candQuality > existQuality
        }
        if abs(candidate.confidence - existing.confidence) >= 0.02 {
            return candidate.confidence > existing.confidence
        }
        if candidate.isStrip != existing.isStrip {
            if candidate.isStrip && candCompact.count >= existCompact.count {
                return true
            }
            if existing.isStrip && existCompact.count >= candCompact.count {
                return false
            }
        }
        return candidate.normalized.count > existing.normalized.count
    }

    private static func ocrTextQualityScore(_ text: String) -> Int {
        var score = 0
        if parseUnitToken(text) != nil { score += 3 }
        if isReferenceRangeToken(text) { score += 3 }
        if LabIndicatorCatalog.isKnownCanonicalCode(LabIndicatorCatalog.canonicalCode(code: "", name: text)) {
            score += 2
        }
        let domainTerms = [
            "检验项目", "检测项目", "白细胞", "中性粒细胞", "杆状核", "分叶核", "多分叶", "淋巴细胞", "单核细胞",
            "嗜酸", "嗜碱", "红细胞", "血红蛋白", "血小板", "绝对值", "百分比", "分布宽度",
            "结果", "单位", "参考", "WBC", "RBC", "PLT", "Neu#", "Lym#", "Mon#", "Eos#", "Bas#",
            "NST#", "NSG#", "NSH#", "SLYM#", "LLYM#", "RET#", "EPLT", "APLT#"
        ]
        if domainTerms.contains(where: { text.localizedCaseInsensitiveContains($0) }) {
            score += 2
        }
        return score
    }

    private static func childCoverageRatio(_ child: CGRect, in parent: CGRect) -> CGFloat {
        let interW = Swift.min(parent.maxX, child.maxX) - Swift.max(parent.minX, child.minX)
        let interH = Swift.min(parent.maxY, child.maxY) - Swift.max(parent.minY, child.minY)
        guard interW > 0 && interH > 0 else { return 0 }
        let childArea = Swift.max(0.00001, child.width * child.height)
        return (interW * interH) / childArea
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
                .filter { !isBackgroundClutterRow($0) }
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
        draft.labItems = parseLabTables(from: allPageRows, pageImages: pages.map(\.renderedImage))

        // 4. 解析叙事类段落：检查所见（超声/DR等）、检查印象/诊断结论、临床诊断提示/临床意义
        let narrative = parseNarrativeSections(from: allRows)
        draft.findings = narrative.findings
        draft.impressions = narrative.impressions
        draft.clinicalHints = narrative.clinicalHints

        // 若表头标题仍未抓到，或仅抓到泛称「报告单」（如「海之大宠物医院世贸总院 报告单」），按正文特征或大类升级为明确标题
        let genericHospitalTitle = isGenericReportTitle(draft.title, hospitalName: draft.hospitalName)
        if draft.title.isEmpty || (genericHospitalTitle && draft.category != .other) {
            if fullNormalized.contains("皮肤刮片镜检") {
                draft.title = "皮肤刮片镜检报告"
            } else if fullNormalized.contains("镜检可见") || fullNormalized.contains("镜检所见") || fullNormalized.contains("镜检") {
                draft.title = "显微镜检报告"
            } else if draft.category == .bloodMorphology {
                draft.title = "血常规报告单"
            } else if draft.title.isEmpty {
                draft.title = "\(draft.category.label)报告"
            } else {
                draft.title = "\(draft.category.shortLabel)报告单"
            }
        }

        return draft
    }

    private static func isGenericReportTitle(_ title: String, hospitalName: String) -> Bool {
        var remainder = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !remainder.isEmpty else { return true }
        if !hospitalName.isEmpty && remainder.hasPrefix(hospitalName) {
            remainder = String(remainder.dropFirst(hospitalName.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: " ·-"))
        }
        let genericTitles: Set<String> = ["报告", "报告单", "检验单", "化验单", "检查单", "检测报告", "检验报告"]
        return genericTitles.contains(remainder)
    }

    // MARK: - Row Clustering (Skew-Aware)

    private static func isPeripheralKeyboardNoise(_ box: TextBox) -> Bool {
        let trimmed = box.normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, countCJKCharacters(in: trimmed) == 0 else { return false }
        let tokens = trimmed.split(separator: " ").map(String.init)
        guard !tokens.isEmpty else { return false }
        // 报告检验指标不含美元符号，键盘数字键 "4$" / "4$ 5" 可直接过滤
        if trimmed.contains("$"),
           tokens.allSatisfy({ $0.count <= 4 && $0.range(of: #"^[A-Za-z0-9#\$%\^&\*=\+`~]+$"#, options: .regularExpression) != nil }) {
            return true
        }
        let onOuterEdge = box.midY > 0.86 || box.midY < 0.06 || box.box.minX > 0.89 || box.box.maxX < 0.06
        if onOuterEdge && tokens.allSatisfy({
            $0.range(of: #"^(?:PgDn|PgUp|Home|End|Del|Ins|Esc|Tab|Caps|Shift|Ctrl|Num|PrtSc|ScrLk|F[1-9]|F1[0-2])$"#, options: [.regularExpression, .caseInsensitive]) != nil
        }) {
            return true
        }
        // 最外侧纸边误入的单个键盘字母键（如左侧键盘 "E"）
        if (box.box.maxX < 0.055 || box.box.minX > 0.935),
           trimmed.count == 1,
           trimmed.range(of: #"^[A-Za-z]$"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    private static func isBackgroundClutterRow(_ row: VisualRow) -> Bool {
        guard row.midY > 0.72 || row.midY < 0.08 else { return false }
        let joined = row.joinedText
        guard countCJKCharacters(in: joined) == 0 else { return false }
        let tokens = row.boxes.flatMap { $0.normalized.split(separator: " ").map(String.init) }
        guard tokens.count >= 2 else { return false }
        // 识别报告边缘误入的键盘按键行（如 F2 F3 F4... / W E R T Y / 3# 4$ 5%）
        let shortKeyTokens = tokens.filter { tok in
            tok.count <= 4 && parseUnitToken(tok) == nil
                && tok.range(of: #"^[A-Za-z0-9#\$%\^&\*\(\)\+\-=`~,\./]+$"#, options: .regularExpression) != nil
        }
        guard shortKeyTokens.count == tokens.count else { return false }
        if shortKeyTokens.count >= 4 {
            return true
        }
        return tokens.contains { tok in
            tok.contains("$") || tok.contains("^")
                || tok.range(of: #"^(?:PgDn|PgUp|Del|Ins|F[1-9]|F1[0-2])$"#, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }

    private static func clusterIntoVisualRows(_ rawBoxes: [TextBox], pageIndex: Int) -> [VisualRow] {
        let boxes = rawBoxes.filter { !isPeripheralKeyboardNoise($0) }
        guard !boxes.isEmpty else { return [] }

        let heights = boxes.map { $0.box.height }.sorted()
        let medianHeight = heights[heights.count / 2]

        // 0. 利用同列上下相邻框实测行距 (rowPitch)，防止高密度 24 行血气等表格在相邻行之间产生斜率混叠
        var verticalGaps: [CGFloat] = []
        for i in boxes.indices {
            let a = boxes[i]
            guard a.box.height <= medianHeight * 2.2, a.box.width <= 0.35 else { continue }
            for j in (i + 1)..<boxes.count {
                let b = boxes[j]
                guard b.box.height <= medianHeight * 2.2, b.box.width <= 0.35 else { continue }
                let dy = abs(a.midY - b.midY)
                guard dy >= Swift.max(0.006, medianHeight * 0.90), dy <= 0.045 else { continue }
                let interW = Swift.min(a.box.maxX, b.box.maxX) - Swift.max(a.box.minX, b.box.minX)
                let minW = Swift.max(0.001, Swift.min(a.box.width, b.box.width))
                if interW / minW >= 0.40 {
                    verticalGaps.append(dy)
                }
            }
        }
        verticalGaps.sort()
        let denseTableRowPitch: CGFloat? = verticalGaps.count >= 4
            ? verticalGaps[verticalGaps.count / 6]
            : nil

        // 1. 优先用宽文本框自身四边形基线斜率估计纸张局部弯曲与倾角（支持上弯下平纸张按纵带独立跟踪斜率，不因全局斜率压扁局部弯曲）
        let maxSmallHeight = Swift.max(0.045, medianHeight * 2.5)
        var quadVotes: [(midY: CGFloat, slope: CGFloat, weight: CGFloat, isQuad: Bool)] = []
        for b in boxes where b.box.width >= 0.075 && b.box.width <= 0.55 && b.box.height <= maxSmallHeight {
            let slope = (b.rightMidY - b.leftMidY) / b.box.width
            guard abs(slope) <= 0.085 else { continue }
            quadVotes.append((b.midY, slope, b.box.width * 2.5, true))
        }
        if quadVotes.isEmpty {
            for b in boxes where b.box.width >= 0.06 && b.box.height <= maxSmallHeight {
                let slope = (b.rightMidY - b.leftMidY) / b.box.width
                guard abs(slope) <= 0.085 else { continue }
                quadVotes.append((b.midY, slope, b.box.width * 2.0, true))
            }
        }

        let quadWeightTotal = quadVotes.map(\.weight).reduce(0, +)
        var globalQuadSlope: CGFloat? = nil
        if quadWeightTotal >= 0.30 {
            var bestC: CGFloat = 0
            var bestS: CGFloat = -1
            for step in -28...28 {
                let c = CGFloat(step) * 0.003
                var s: CGFloat = (c == 0 ? 0.14 : 0)
                for v in quadVotes where abs(v.slope - c) <= 0.008 {
                    s += v.weight
                }
                if s > bestS {
                    bestS = s
                    bestC = c
                }
            }
            var wSum: CGFloat = 0
            var wTotal: CGFloat = 0
            for v in quadVotes where abs(v.slope - bestC) <= 0.010 {
                wSum += v.slope * v.weight
                wTotal += v.weight
            }
            if wTotal > 0 {
                globalQuadSlope = wSum / wTotal
            }
        }

        var allVotes = quadVotes
        let rawPitchCapDy = denseTableRowPitch.map { $0 * 0.65 } ?? 0.018
        let pairDyLimit = globalQuadSlope != nil
            ? Swift.min(rawPitchCapDy, Swift.min(0.018, Swift.max(0.009, medianHeight * 1.45)))
            : Swift.min(rawPitchCapDy, Swift.min(0.011, Swift.max(0.007, medianHeight * 0.95)))
        let maxPairSlope: CGFloat = globalQuadSlope != nil ? 0.065 : 0.035
        let ySortedSmall = boxes
            .filter { $0.box.height <= maxSmallHeight && $0.box.width <= 0.35 }
            .sorted { $0.midY < $1.midY }

        for i in ySortedSmall.indices {
            let a = ySortedSmall[i]
            for j in (i + 1)..<ySortedSmall.count {
                let b = ySortedSmall[j]
                if b.midY - a.midY > pairDyLimit { break }
                let (left, right) = a.midX <= b.midX ? (a, b) : (b, a)
                let gapX = right.box.minX - left.box.maxX
                let dx = right.midX - left.midX
                guard gapX >= 0.012, dx >= 0.06, dx <= 0.25 else { continue }
                guard abs(left.midY - right.midY) <= pairDyLimit * 0.85 else { continue }
                let hRatio = Swift.max(left.box.height, right.box.height)
                    / Swift.max(0.001, Swift.min(left.box.height, right.box.height))
                guard hRatio <= 2.2 else { continue }
                let slope = (right.midY - left.midY) / dx
                guard abs(slope) <= maxPairSlope else { continue }
                if let gSlope = globalQuadSlope, abs(slope - gSlope) > 0.032 {
                    continue
                }
                allVotes.append((midY: (left.midY + right.midY) * 0.5, slope: slope, weight: Swift.min(0.28, dx), isQuad: false))
            }
        }

        var bandSlopes = [CGFloat](repeating: globalQuadSlope ?? 0, count: 10)
        if !allVotes.isEmpty {
            let globalAnchor = globalQuadSlope ?? 0
            for bandIdx in 0..<10 {
                let bandCenterY = (CGFloat(bandIdx) + 0.5) * 0.1
                let localVotes = allVotes.filter { abs($0.midY - bandCenterY) <= 0.11 }
                let votes = localVotes.isEmpty ? allVotes : localVotes

                // 若当前纵带本身有足够宽文本框自带的四边形基线投票，以本带局部曲率作为锚点，不再强锁扁平区的全局斜率
                let localQuads = votes.filter(\.isQuad)
                let localQuadWeight = localQuads.map(\.weight).reduce(0, +)
                var bandAnchor = globalAnchor
                var hasBandQuadAnchor = globalQuadSlope != nil
                if localQuadWeight >= 0.22 {
                    var bestQC: CGFloat = globalAnchor
                    var bestQS: CGFloat = -1
                    for step in -28...28 {
                        let c = CGFloat(step) * 0.003
                        var s: CGFloat = (c == 0 ? 0.05 : 0)
                        for v in localQuads where abs(v.slope - c) <= 0.008 {
                            s += v.weight
                        }
                        if s > bestQS {
                            bestQS = s
                            bestQC = c
                        }
                    }
                    bandAnchor = bestQC
                    hasBandQuadAnchor = true
                }

                var bestCenter: CGFloat = bandAnchor
                var bestScore: CGFloat = -1
                for step in -28...28 {
                    let c = CGFloat(step) * 0.003
                    if hasBandQuadAnchor && abs(c - bandAnchor) > 0.015 { continue }
                    // 对零斜率与局部锚点给予适度先验，防止密排表格跨行产生假斜率峰
                    var score: CGFloat = (c == 0 ? 0.10 : 0) + (abs(c - bandAnchor) <= 0.002 ? 0.10 : 0)
                    for v in votes where abs(v.slope - c) <= 0.006 {
                        score += v.weight
                    }
                    if score > bestScore {
                        bestScore = score
                        bestCenter = c
                    }
                }
                var weightedSum: CGFloat = 0
                var totalWeight: CGFloat = 0
                for v in votes where abs(v.slope - bestCenter) <= 0.007 {
                    weightedSum += v.slope * v.weight
                    totalWeight += v.weight
                }
                bandSlopes[bandIdx] = totalWeight > 0 ? weightedSum / totalWeight : bestCenter
            }
            // 轻微平滑相邻纵带斜率并连续线性插值，既消除带界跳变又紧跟透视纸张上缘斜率
            let rawBands = bandSlopes
            for idx in 1..<(bandSlopes.count - 1) {
                bandSlopes[idx] = 0.10 * rawBands[idx - 1] + 0.80 * rawBands[idx] + 0.10 * rawBands[idx + 1]
            }
        }

        func slopeAt(_ y: CGFloat) -> CGFloat {
            let scaled = y * 10.0 - 0.5
            if scaled <= 0 { return bandSlopes[0] }
            if scaled >= 9 { return bandSlopes[9] }
            let lo = Int(scaled.rounded(.down))
            let hi = Swift.min(9, lo + 1)
            let frac = scaled - CGFloat(lo)
            return bandSlopes[lo] * (1.0 - frac) + bandSlopes[hi] * frac
        }

        let sortedByY = boxes.sorted { lhs, rhs in
            let lY = lhs.midY - slopeAt(lhs.midY) * (lhs.midX - 0.5)
            let rY = rhs.midY - slopeAt(rhs.midY) * (rhs.midX - 0.5)
            if abs(lY - rY) > 0.0015 {
                return lY > rY
            }
            return lhs.box.minX < rhs.box.minX
        }

        let pitchMaxTol = denseTableRowPitch.map { Swift.max(0.0045, $0 * 0.54) } ?? 0.016
        let tolerance = Swift.max(0.0048, Swift.min(pitchMaxTol, medianHeight * 0.68))

        func sameColumnCollision(_ a: TextBox, _ b: TextBox, slope: CGFloat) -> Bool {
            let interW = Swift.min(a.box.maxX, b.box.maxX) - Swift.max(a.box.minX, b.box.minX)
            let minW = Swift.max(0.001, Swift.min(a.box.width, b.box.width))
            let minH = Swift.max(0.001, Swift.min(a.box.height, b.box.height))
            let expectedAtBX = a.midY + slope * (b.midX - a.midX)
            return (interW / minW) >= 0.35 && abs(expectedAtBX - b.midY) > minH * 0.35
        }

        // 2. 向最近 4 个行簇匹配最贴合的斜率投影行，并同时校验簇均值与 X 最近邻，兼顾微弯曲纸张与边缘列收敛
        var clusters: [[TextBox]] = []
        for box in sortedByY {
            var bestClusterIdx: Int? = nil
            var bestDy = CGFloat.greatestFiniteMagnitude
            let startIdx = Swift.max(0, clusters.count - 4)
            if startIdx < clusters.count {
                for cIdx in stride(from: clusters.count - 1, through: startIdx, by: -1) {
                    let candCluster = clusters[cIdx]
                    guard let anchor = candCluster.first,
                          let nearest = candCluster.min(by: { abs($0.midX - box.midX) < abs($1.midX - box.midX) }) else {
                        continue
                    }
                    let slope = slopeAt(anchor.midY)
                    let expectedFromCluster = candCluster
                        .map { $0.midY + slope * (box.midX - $0.midX) }
                        .reduce(0, +) / CGFloat(candCluster.count)
                    let expectedFromNearest = nearest.midY + slope * (box.midX - nearest.midX)
                    let dyCluster = abs(expectedFromCluster - box.midY)
                    let dyNearest = abs(expectedFromNearest - box.midY)
                    guard dyCluster <= tolerance && dyNearest <= tolerance * 1.15 else { continue }
                    let maxAllowedRawDy = Swift.max(0.018, Swift.max(box.box.height, nearest.box.height) * 1.40)
                        + abs(slope) * abs(nearest.midX - box.midX) * 1.05
                    guard abs(nearest.midY - box.midY) <= maxAllowedRawDy else { continue }
                    let verticallyStackedSameColumn = candCluster.contains { existing in
                        sameColumnCollision(existing, box, slope: slope)
                    }
                    if !verticallyStackedSameColumn && dyCluster < bestDy {
                        bestDy = dyCluster
                        bestClusterIdx = cIdx
                    }
                }
            }
            if let targetIdx = bestClusterIdx {
                clusters[targetIdx].append(box)
            } else {
                clusters.append([box])
            }
        }

        // 3. 后置重分配校验：防止贪心扫描时右下角框在真实所属行尚未建簇前被上一行提前吸走（如 >4.7 跳到 TSH 行）
        for _ in 0..<2 {
            var movedAny = false
            for cIdx in clusters.indices {
                guard clusters[cIdx].count >= 2 else { continue }
                var boxIdx = clusters[cIdx].count - 1
                while boxIdx >= 0 && clusters[cIdx].count >= 2 {
                    let box = clusters[cIdx][boxIdx]
                    let others = clusters[cIdx].enumerated().compactMap { $0.offset == boxIdx ? nil : $0.element }
                    guard let nearestInCur = others.min(by: { abs($0.midX - box.midX) < abs($1.midX - box.midX) }) else {
                        boxIdx -= 1
                        continue
                    }
                    let curSlope = slopeAt(nearestInCur.midY)
                    let curExpected = others.map { $0.midY + curSlope * (box.midX - $0.midX) }.reduce(0, +) / CGFloat(others.count)
                    let curNearestExpected = nearestInCur.midY + curSlope * (box.midX - nearestInCur.midX)
                    let dyCur = Swift.max(abs(curExpected - box.midY), abs(curNearestExpected - box.midY))

                    var bestAltIdx: Int? = nil
                    var bestAltDy = dyCur
                    let lo = Swift.max(0, cIdx - 3)
                    let hi = Swift.min(clusters.count - 1, cIdx + 3)
                    for altIdx in lo...hi where altIdx != cIdx && !clusters[altIdx].isEmpty {
                        let altCluster = clusters[altIdx]
                        guard let altAnchor = altCluster.first,
                              let altNearest = altCluster.min(by: { abs($0.midX - box.midX) < abs($1.midX - box.midX) }) else {
                            continue
                        }
                        let altSlope = slopeAt(altAnchor.midY)
                        guard !altCluster.contains(where: { sameColumnCollision($0, box, slope: altSlope) }) else {
                            continue
                        }
                        let altExpected = altCluster.map { $0.midY + altSlope * (box.midX - $0.midX) }.reduce(0, +) / CGFloat(altCluster.count)
                        let altNearestExpected = altNearest.midY + altSlope * (box.midX - altNearest.midX)
                        let dyAltCluster = abs(altExpected - box.midY)
                        let dyAltNearest = abs(altNearestExpected - box.midY)
                        guard dyAltCluster <= tolerance && dyAltNearest <= tolerance * 1.15 else { continue }
                        let dyAlt = Swift.max(dyAltCluster, dyAltNearest)
                        if dyAlt + 0.0015 < bestAltDy {
                            bestAltDy = dyAlt
                            bestAltIdx = altIdx
                        }
                    }

                    if let targetIdx = bestAltIdx {
                        clusters[cIdx].remove(at: boxIdx)
                        clusters[targetIdx].append(box)
                        movedAny = true
                    }
                    boxIdx -= 1
                }
            }
            if !movedAny { break }
        }

        clusters.removeAll(where: \.isEmpty)
        clusters.sort { lhs, rhs in
            let lY = lhs.map { $0.midY - slopeAt($0.midY) * ($0.midX - 0.5) }.reduce(0, +) / CGFloat(lhs.count)
            let rY = rhs.map { $0.midY - slopeAt($0.midY) * ($0.midX - 0.5) }.reduce(0, +) / CGFloat(rhs.count)
            return lY > rY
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
        let topRows = firstPageRows.filter { $0.midY >= 0.62 }
        let headerScanRows = topRows.isEmpty ? Array(firstPageRows.prefix(16)) : topRows

        // 1. 医院名称（在首页顶部或页尾机构行搜索，剥离可能粘连的电话/地址/报告后缀，支持地址电话上方空间推断）
        draft.hospitalName = extractHospitalName(from: headerScanRows + allRows.suffix(12), boxes: firstPageBoxes)

        // 2. 动态识别表头报告名称（不写死检查项目，识别报告页顶实际标题）
        if let resolvedTitle = extractReportTitle(from: headerScanRows, hospitalName: draft.hospitalName) {
            draft.title = resolvedTitle
        }

        // 3. 编号、时间、样本、医生、宠物元数据（优先空间框紧邻匹配 + 严格防串栏过滤）
        let numberKeys = ["样本编号", "报告单号", "样本号", "检验号", "病例号", "病历号", "编号"]
        let numberMatch = extractHeaderFieldMatch(
            keys: numberKeys,
            boxes: allBoxes,
            fullText: fullText,
            kind: .reportNumber
        )
        let rawNumber = numberMatch?.value ?? ""
        var reportNumberConfidence = numberMatch?.sourceBox?.confidence ?? 0
        let reportNumberBoxHeight = numberMatch?.sourceBox?.box.height ?? 0
        if let parenRange = rawNumber.range(of: "(") ?? rawNumber.range(of: "（") {
            draft.reportNumber = String(rawNumber[..<parenRange.lowerBound])
        } else {
            draft.reportNumber = rawNumber
        }

        draft.sampleType = extractHeaderFieldValue(
            keys: ["样本类型", "标本类型", "送检样本", "样本"],
            boxes: firstPageBoxes,
            fullText: fullText,
            kind: .sampleType
        ) ?? ""

        let preferredDoctorKeys = ["报告医生", "主治医生", "审核医师", "审核医生", "检验医师", "检验医生", "送检医生", "医师", "医生", "审核"]
        let resolvedDoctor = extractHeaderFieldValue(
            keys: preferredDoctorKeys,
            boxes: allBoxes,
            fullText: fullText,
            kind: .doctorName
        ) ?? ""
        draft.doctorName = resolvedDoctor

        let petNameKeys = ["宠物姓名", "宠物名", "爱宠姓名", "动物名", "昵称", "患宠"]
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
        // 兜底：部分仪器报告仅在「动物ID:」填写拼音/英文名（如 chaofeng）而「动物名: -」为空
        if resolvedPetName.isEmpty,
           let animalID = extractHeaderFieldValue(keys: ["动物ID"], boxes: firstPageBoxes, fullText: fullText, kind: .petName),
           animalID.rangeOfCharacter(from: .letters) != nil || countCJKCharacters(in: animalID) > 0 {
            resolvedPetName = animalID
        }
        draft.detectedPetName = resolvedPetName

        let speciesKeys = ["宠物种类", "动物种类", "动物类别", "动物类型", "物种", "种类", "爱宠品种", "品种"]
        if let speciesStr = extractHeaderFieldValue(keys: speciesKeys, boxes: firstPageBoxes, fullText: fullText) {
            if let inferred = inferSpecies(from: speciesStr) {
                draft.detectedPetSpecies = inferred
            }
        }
        if draft.detectedPetSpecies == nil {
            if fullText.contains("犬C反应蛋白") || fullText.contains("犬皮质醇") || fullText.contains("犬总甲状腺素") || fullText.localizedCaseInsensitiveContains("Canine") || fullText.contains("犬 ") {
                draft.detectedPetSpecies = .dog
            } else if fullText.contains("猫三联") || fullText.localizedCaseInsensitiveContains("Feline") || fullText.contains("fSAA") || fullText.contains("fPL") {
                draft.detectedPetSpecies = .cat
            }
        }

        if let ageStr = extractHeaderFieldValue(keys: ["爱宠年龄", "宠物年龄", "年龄"], boxes: firstPageBoxes, fullText: fullText) {
            var cleanedAge = ageStr
                .replacingOccurrences(of: "岁 月", with: "岁")
                .replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // OCR 常将 "12岁" 误识为 "12年"，做年龄口径归一化
            if let yearRegex = try? NSRegularExpression(pattern: #"^(\d+(?:\.\d+)?)年$"#) {
                let r = NSRange(cleanedAge.startIndex..., in: cleanedAge)
                cleanedAge = yearRegex.stringByReplacingMatches(in: cleanedAge, range: r, withTemplate: "$1岁")
            }
            if !cleanedAge.isEmpty && cleanedAge != "岁" && cleanedAge != "月" {
                draft.detectedPetAge = cleanedAge
            }
        }

        if let sexStr = extractHeaderFieldValue(keys: ["爱宠性别", "宠物性别", "性别"], boxes: firstPageBoxes, fullText: fullText) {
            let hasUnneutered = sexStr.contains("未绝育") || sexStr.contains("未去势") || sexStr.contains("完整")
            let isNeutered = !hasUnneutered && (sexStr.contains("已绝育") || sexStr.contains("绝育") || sexStr.contains("去势"))
            let upper = sexStr.uppercased()
            let isMale = sexStr.contains("雄") || sexStr.contains("公") || sexStr.contains("♂")
                || upper == "M" || upper.contains("MALE") && !upper.contains("FEMALE")
            let isFemale = sexStr.contains("雌") || sexStr.contains("母") || sexStr.contains("女") || sexStr.contains("♀")
                || upper == "F" || upper.contains("FEMALE")
            if isMale {
                draft.detectedPetSex = isNeutered ? .neuteredMale : .male
            } else if isFemale {
                draft.detectedPetSex = isNeutered ? .spayedFemale : .female
            }
        }

        var dateFromPrintFallback = false
        var dateHasTime = false
        if let dateMatch = extractReportDateWithSource(from: fullText, boxes: firstPageBoxes) {
            draft.reportDate = dateMatch.date
            dateFromPrintFallback = dateMatch.fromPrintLine
            dateHasTime = dateMatch.hasTime
        }

        // 4. 若顶部小字医院名、检测时间（缺失时分或退回打印日期）或样本编号置信度偏低/字高偏小，对页顶区域高倍增强重识
        let needsNumberRescue = draft.reportNumber.isEmpty || reportNumberConfidence < 0.95 || (reportNumberBoxHeight > 0 && reportNumberBoxHeight < 0.018)
        let needsDateRescue = draft.reportDate == nil || dateFromPrintFallback || !dateHasTime
        if let firstPageImage,
           (draft.hospitalName.isEmpty || needsDateRescue || needsNumberRescue || draft.title.isEmpty) {
            rescueTopMetadataIfNeeded(
                in: firstPageImage,
                existingBoxes: firstPageBoxes,
                numberKeys: numberKeys,
                needsNumberRescue: needsNumberRescue,
                reportNumberConfidence: &reportNumberConfidence,
                dateFromPrintFallback: &dateFromPrintFallback,
                dateHasTime: &dateHasTime,
                into: &draft
            )
        }
    }

    private static func extractHospitalName(from rows: [VisualRow], boxes: [TextBox]) -> String {
        let reportTitleSuffixes = ["化学发光免疫检测报告单", "荧光免疫分析报告", "血气报告单", "血常规报告单", "分析报告", "检测报告", "检验报告", "诊断报告", "检查报告", "评估报告", "报告单", "检验单", "化验单", "检查单", "报告"]
        let hospitalMarkers = ["宠物医院", "动物医院", "宠物诊所", "动物诊疗", "PET HOSPITAL", "ANIMAL HOSPITAL", "总院", "分院"]

        func cleanedHospitalCandidate(_ raw: String) -> String? {
            var candidate = cleanHeaderLine(raw)
            if let cutRange = candidate.range(of: #"(?:电话|地址|Tel|Phone|Add)\s*(?:[:：]|(?=\d|[\u4e00-\u9fff]{2}))"#, options: [.regularExpression, .caseInsensitive]) {
                candidate = String(candidate[..<cutRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !candidate.isEmpty, candidate.count <= 40,
                  !candidate.contains("仅供"), !candidate.contains("负责") else {
                return nil
            }
            let matchesMarker = hospitalMarkers.contains(where: { candidate.localizedCaseInsensitiveContains($0) })
                || candidate.range(of: #"(?:宠物|动物|宠初|宠牧|爱宠).{0,2}(?:医[院皖阮陈际]|诊所|诊疗)|(?:世贸|分|总)[院皖阮]"#, options: .regularExpression) != nil
            guard matchesMarker else { return nil }
            for suffix in reportTitleSuffixes where candidate.hasSuffix(suffix) && candidate.count > suffix.count + 2 {
                candidate = String(candidate.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
            return candidate.isEmpty ? nil : candidate
        }

        var best = ""
        for row in rows {
            for box in row.boxes {
                if let candidate = cleanedHospitalCandidate(box.normalized),
                   best.isEmpty || countCJKCharacters(in: candidate) > countCJKCharacters(in: best) {
                    best = candidate
                }
            }
            if let rowCand = cleanedHospitalCandidate(row.joinedText),
               best.isEmpty || countCJKCharacters(in: rowCand) > countCJKCharacters(in: best) {
                best = rowCand
            }
        }
        if !best.isEmpty {
            return best
        }

        // 空间兜底：若顶部 "电话"/"地址" 正上方紧邻纯中文机构名，则提取为医院名
        let contactAnchors = boxes.filter { box in
            guard box.midY >= 0.62 else { return false }
            let n = box.normalized
            return n.contains("电话") || n.contains("地址") || n.localizedCaseInsensitiveContains("Tel")
                || n.range(of: #"(?:^|\D)1[3-9]\d{9}(?:\D|$)"#, options: .regularExpression) != nil
        }
        .sorted { $0.midY > $1.midY }
        for anchor in contactAnchors {
            let above = boxes.filter { cand in
                let n = cand.normalized
                let interW = Swift.min(cand.box.maxX, anchor.box.maxX) - Swift.max(cand.box.minX, anchor.box.minX)
                let xAligned = abs(cand.midX - anchor.midX) <= 0.16 || interW > 0.04
                return cand.midY > anchor.midY + 0.004
                    && cand.midY - anchor.midY <= 0.075
                    && xAligned
                    && !n.contains(":")
                    && !n.contains("电话")
                    && !n.contains("地址")
                    && !n.contains("报告")
                    && !n.contains("宠物姓名")
                    && !n.contains("宠物种类")
                    && n.filter(\.isNumber).count <= 2
                    && countCJKCharacters(in: n) >= 4
                    && n.count <= 28
            }
            .sorted { $0.midY < $1.midY }
            if let hit = above.first {
                return cleanedHospitalCandidate(hit.normalized) ?? cleanHeaderLine(hit.normalized)
            }
        }
        return ""
    }

    private static func extractReportTitle(from headerScanRows: [VisualRow], hospitalName: String) -> String? {
        let titleSuffixes = ["分析报告", "检测报告", "检验报告", "诊断报告", "检查报告", "评估报告", "报告单", "检验单", "化验单", "检查单", "报告"]
        let excludedHeaderWords = ["报告时间", "报告医生", "此报告", "该报告", "仅供参考", "样本负责", "宠物医院", "PET HOSPITAL"]
        var bestTitleCandidate: (score: Int, text: String)?

        for row in headerScanRows.prefix(14) {
            let lineText = deduplicateRepeatedTitleHalves(cleanHeaderLine(row.joinedText))
            guard lineText.count >= 3 && lineText.count <= 40 else { continue }
            if excludedHeaderWords.contains(where: { lineText.localizedCaseInsensitiveContains($0) }) {
                if !titleSuffixes.contains(where: { lineText.hasSuffix($0) }) {
                    continue
                }
            }
            if lineText.filter({ $0 == ":" }).count >= 2 { continue }

            var score = 0
            if titleSuffixes.contains(where: { lineText.contains($0) }) {
                score += 20
            }
            if row.midY >= 0.78 {
                score += 5
            }
            if lineText != hospitalName {
                score += 4
            }
            if lineText.contains("·") || lineText.contains("项") || lineText.contains("超声") || lineText.contains("免疫") || lineText.contains("生化") || lineText.contains("血") || lineText.contains("尿") || lineText.contains("镜检") {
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
        if var title = bestTitleCandidate?.text {
            if !hospitalName.isEmpty && title.hasPrefix(hospitalName) && title.count > hospitalName.count {
                let stripped = String(title.dropFirst(hospitalName.count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: " ·-"))
                let genericTitles: Set<String> = ["报告", "报告单", "检验单", "化验单", "检查单"]
                if stripped.count >= 4 && !genericTitles.contains(stripped) {
                    title = stripped
                }
            }
            return title
        }
        return nil
    }

    private static func rescueTopMetadataIfNeeded(
        in image: UIImage,
        existingBoxes: [TextBox],
        numberKeys: [String],
        needsNumberRescue: Bool,
        reportNumberConfidence: inout Float,
        dateFromPrintFallback: inout Bool,
        dateHasTime: inout Bool,
        into draft: inout ScannedMedicalReportDraft
    ) {
        guard let cg = normalizedCGImage(from: image) else { return }
        let w = CGFloat(cg.width)
        let h = CGFloat(cg.height)
        guard w >= 120, h >= 120 else { return }

        var combinedTopBoxes = existingBoxes
        if draft.hospitalName.isEmpty || draft.reportDate == nil || dateFromPrintFallback || !dateHasTime || draft.title.isEmpty || draft.reportNumber.isEmpty {
            let minX: CGFloat = 0.01
            let maxX: CGFloat = 0.99
            let minY: CGFloat = 0.62
            let maxY: CGFloat = 0.98
            let pixelRect = CGRect(
                x: minX * w,
                y: (1.0 - maxY) * h,
                width: (maxX - minX) * w,
                height: (maxY - minY) * h
            ).integral
            if pixelRect.width > 32, pixelRect.height > 24,
               let cropped = cg.cropping(to: pixelRect),
               let upscaledCG = upscaleContrastForRescue(cropped, scale: 2.6, contrast: 1.32, brightness: -0.02) {
                let topDetected = (try? recognizeTextBoxes(
                    cgImage: upscaledCG,
                    orientation: .up,
                    usesLanguageCorrection: true,
                    minimumTextHeight: 0.007,
                    isStrip: true
                )) ?? []
                let spanX = maxX - minX
                let spanY = maxY - minY
                let mappedTop: [TextBox] = topDetected.map { box in
                    TextBox(
                        text: box.text,
                        normalized: box.normalized,
                        box: CGRect(
                            x: minX + box.box.minX * spanX,
                            y: minY + box.box.minY * spanY,
                            width: box.box.width * spanX,
                            height: box.box.height * spanY
                        ),
                        leftMidY: minY + box.leftMidY * spanY,
                        rightMidY: minY + box.rightMidY * spanY,
                        confidence: box.confidence,
                        isStrip: true
                    )
                }
                if !mappedTop.isEmpty {
                    combinedTopBoxes = deduplicateOverlappingBoxes(existingBoxes + mappedTop)
                    let topRows = clusterIntoVisualRows(combinedTopBoxes, pageIndex: 0)
                        .filter { !isBackgroundClutterRow($0) }
                    let topText = topRows.map(\.joinedText).joined(separator: "\n")

                    if draft.hospitalName.isEmpty {
                        draft.hospitalName = extractHospitalName(from: topRows, boxes: combinedTopBoxes)
                    }
                    if draft.title.isEmpty,
                       let rescuedTitle = extractReportTitle(from: topRows, hospitalName: draft.hospitalName) {
                        draft.title = rescuedTitle
                    }
                    if (draft.reportDate == nil || dateFromPrintFallback || !dateHasTime),
                       let rescuedDate = extractReportDateWithSource(from: topText, boxes: combinedTopBoxes) {
                        let shouldAdopt = draft.reportDate == nil
                            || (dateFromPrintFallback && !rescuedDate.fromPrintLine)
                            || (!dateHasTime && rescuedDate.hasTime && !rescuedDate.fromPrintLine)
                        if shouldAdopt {
                            draft.reportDate = rescuedDate.date
                            dateFromPrintFallback = rescuedDate.fromPrintLine
                            dateHasTime = rescuedDate.hasTime
                        }
                    }
                    if draft.sampleType.isEmpty,
                       let sType = extractHeaderFieldValue(keys: ["样本类型", "标本类型", "送检样本", "样本"], boxes: combinedTopBoxes, fullText: topText, kind: .sampleType) {
                        draft.sampleType = sType
                    }
                    if draft.detectedPetName.isEmpty,
                       let pName = extractHeaderFieldValue(keys: ["宠物姓名", "宠物名", "爱宠姓名", "动物名", "昵称", "患宠"], boxes: combinedTopBoxes, fullText: topText, kind: .petName) {
                        draft.detectedPetName = pName
                    }
                    if draft.reportNumber.isEmpty,
                       let numMatch = extractHeaderFieldMatch(keys: numberKeys, boxes: combinedTopBoxes, fullText: topText, kind: .reportNumber) {
                        var cleanedNum = numMatch.value.replacingOccurrences(of: " ", with: "")
                        if let parenRange = cleanedNum.range(of: "(") ?? cleanedNum.range(of: "（") {
                            cleanedNum = String(cleanedNum[..<parenRange.lowerBound])
                        }
                        draft.reportNumber = cleanedNum
                        reportNumberConfidence = numMatch.sourceBox?.confidence ?? 0.85
                    }
                }
            }
        }

        // 若医院名仍为空，紧贴「电话/地址」上方或「报告单」标题下方做 4.0x 定向放大重识（捕获细灰小字医院全称）
        if draft.hospitalName.isEmpty {
            let contactAnchor = combinedTopBoxes
                .filter {
                    $0.midY >= 0.62
                        && ($0.normalized.contains("电话") || $0.normalized.contains("地址") || $0.normalized.localizedCaseInsensitiveContains("Tel"))
                }
                .sorted { $0.midY > $1.midY }
                .first
            let titleAnchor = combinedTopBoxes
                .filter { $0.midY >= 0.72 && ($0.normalized.contains("报告单") || $0.normalized.contains("检测报告")) }
                .sorted { $0.midY > $1.midY }
                .first

            let cropRect: (minX: CGFloat, maxX: CGFloat, minY: CGFloat, maxY: CGFloat) = {
                if let a = contactAnchor {
                    return (
                        Swift.max(0.04, a.box.minX - 0.10),
                        Swift.min(0.95, Swift.max(a.box.maxX + 0.14, a.box.minX + 0.44)),
                        Swift.max(0.55, a.box.minY - 0.012),
                        Swift.min(0.96, a.box.maxY + 0.080)
                    )
                } else if let t = titleAnchor {
                    return (0.20, 0.88, Swift.max(0.55, t.box.minY - 0.115), Swift.min(0.96, t.box.minY + 0.015))
                } else {
                    return (0.24, 0.86, 0.72, 0.90)
                }
            }()
            let pixelRect = CGRect(
                x: cropRect.minX * w,
                y: (1.0 - cropRect.maxY) * h,
                width: (cropRect.maxX - cropRect.minX) * w,
                height: (cropRect.maxY - cropRect.minY) * h
            ).integral
            if pixelRect.width > 24, pixelRect.height > 14,
               let cropped = cg.cropping(to: pixelRect),
               let upscaledCG = upscaleContrastForRescue(cropped, scale: 4.0, contrast: 1.48, brightness: -0.04) {
                let detected = (try? recognizeTextBoxes(
                    cgImage: upscaledCG,
                    orientation: .up,
                    usesLanguageCorrection: true,
                    minimumTextHeight: 0.055,
                    isStrip: true
                )) ?? []
                let spanX = cropRect.maxX - cropRect.minX
                let spanY = cropRect.maxY - cropRect.minY
                let mapped = detected.map { box in
                    TextBox(
                        text: box.text,
                        normalized: box.normalized,
                        box: CGRect(
                            x: cropRect.minX + box.box.minX * spanX,
                            y: cropRect.minY + box.box.minY * spanY,
                            width: box.box.width * spanX,
                            height: box.box.height * spanY
                        ),
                        leftMidY: cropRect.minY + box.leftMidY * spanY,
                        rightMidY: cropRect.minY + box.rightMidY * spanY,
                        confidence: box.confidence,
                        isStrip: true
                    )
                }
                if !mapped.isEmpty {
                    let merged = deduplicateOverlappingBoxes(combinedTopBoxes + mapped)
                    combinedTopBoxes = merged
                    let hospRows = clusterIntoVisualRows(merged, pageIndex: 0)
                    let candidateHosp = extractHospitalName(from: hospRows, boxes: merged)
                    if !candidateHosp.isEmpty {
                        draft.hospitalName = candidateHosp
                    }
                }
            }
        }

        // 若检测时间仍缺失时分秒或退回成打印日期，对「检测时间」右侧做 4.0x 关闭语言校正重识
        if draft.reportDate == nil || dateFromPrintFallback || !dateHasTime {
            let dateLabelKeys = ["检测时间", "检侧时间", "检测时问", "检測时间", "检验时间", "检验时问", "报告时间", "检测日期", "检验日期"]
            let dateAnchor = dateLabelKeys.lazy.compactMap { key in
                combinedTopBoxes.first { box in
                    let compact = box.normalized.replacingOccurrences(of: " ", with: "")
                    return box.midY >= 0.56
                        && compact.contains(key)
                        && !compact.contains("打印")
                }
            }.first
            let cropRect: (minX: CGFloat, maxX: CGFloat, minY: CGFloat, maxY: CGFloat) = {
                if let l = dateAnchor {
                    let padY = Swift.max(0.012, l.box.height * 0.90)
                    return (
                        Swift.max(0.0, l.box.minX - 0.01),
                        Swift.min(0.60, Swift.max(l.box.maxX + 0.34, l.box.minX + 0.44)),
                        Swift.max(0.50, l.box.minY - padY),
                        Swift.min(0.99, l.box.maxY + padY)
                    )
                } else {
                    return (0.01, 0.46, 0.72, 0.90)
                }
            }()
            let pixelRect = CGRect(
                x: cropRect.minX * w,
                y: (1.0 - cropRect.maxY) * h,
                width: (cropRect.maxX - cropRect.minX) * w,
                height: (cropRect.maxY - cropRect.minY) * h
            ).integral
            if pixelRect.width > 24, pixelRect.height > 12,
               let cropped = cg.cropping(to: pixelRect),
               let upscaledCG = upscaleContrastForRescue(cropped, scale: 4.0, contrast: 1.45, brightness: -0.03) {
                let req = VNRecognizeTextRequest()
                req.recognitionLevel = .accurate
                req.recognitionLanguages = ["en-US", "zh-Hans"]
                req.usesLanguageCorrection = false
                req.minimumTextHeight = 0.08
                let handler = VNImageRequestHandler(cgImage: upscaledCG, orientation: .up, options: [:])
                try? handler.perform([req])
                let spanX = cropRect.maxX - cropRect.minX
                let spanY = cropRect.maxY - cropRect.minY
                let boxes = (req.results ?? []).compactMap { obs -> TextBox? in
                    guard let top = obs.topCandidates(1).first else { return nil }
                    let raw = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !raw.isEmpty else { return nil }
                    return TextBox(
                        text: raw,
                        normalized: normalizeOCRText(raw),
                        box: CGRect(
                            x: cropRect.minX + obs.boundingBox.minX * spanX,
                            y: cropRect.minY + obs.boundingBox.minY * spanY,
                            width: obs.boundingBox.width * spanX,
                            height: obs.boundingBox.height * spanY
                        ),
                        leftMidY: cropRect.minY + (obs.topLeft.y + obs.bottomLeft.y) * 0.5 * spanY,
                        rightMidY: cropRect.minY + (obs.topRight.y + obs.bottomRight.y) * 0.5 * spanY,
                        confidence: top.confidence,
                        isStrip: true
                    )
                }
                let text = boxes.sorted(by: { $0.box.minX < $1.box.minX }).map(\.normalized).joined(separator: " ")
                if let rescuedDate = extractReportDateWithSource(from: text, boxes: boxes),
                   !rescuedDate.fromPrintLine,
                   rescuedDate.hasTime || draft.reportDate == nil || dateFromPrintFallback {
                    draft.reportDate = rescuedDate.date
                    dateFromPrintFallback = rescuedDate.fromPrintLine
                    dateHasTime = rescuedDate.hasTime
                } else if let existingDate = draft.reportDate,
                          !dateFromPrintFallback,
                          !dateHasTime,
                          let timeRegex = try? NSRegularExpression(pattern: #"\b([01]?\d|2[0-3])\s*[:;：]\s*([0-5]\d)(?:\s*[:;：\.]\s*([0-5]\d))?\b"#),
                          let m = timeRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                          let rH = Range(m.range(at: 1), in: text),
                          let rM = Range(m.range(at: 2), in: text),
                          let hour = Int(text[rH]),
                          let minute = Int(text[rM]) {
                    var comps = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: existingDate)
                    comps.hour = hour
                    comps.minute = minute
                    if m.range(at: 3).location != NSNotFound,
                       let rS = Range(m.range(at: 3), in: text),
                       let sec = Int(text[rS]) {
                        comps.second = sec
                    }
                    if let updated = Calendar(identifier: .gregorian).date(from: comps) {
                        draft.reportDate = updated
                        dateHasTime = true
                    }
                }
            }
        }

        // 若样本编号仍为空、原始置信度不足或小字号易混淆（如 A2 与 42），单独对编号区做 3.5x 关闭语言校正重识
        if needsNumberRescue || draft.reportNumber.isEmpty || reportNumberConfidence < 0.95 {
            let prioritizedLabelBox = numberKeys.lazy.compactMap { key in
                combinedTopBoxes.first { $0.normalized.localizedCaseInsensitiveContains(key) }
            }.first
            if let labelBox = prioritizedLabelBox {
                let cropMinX = Swift.max(0.0, labelBox.box.minX - 0.01)
                let cropMaxX = Swift.min(0.68, Swift.max(labelBox.box.maxX + 0.28, cropMinX + 0.34))
                let cropMinY = Swift.max(0.0, labelBox.box.minY - labelBox.box.height * 0.85)
                let cropMaxY = Swift.min(1.0, labelBox.box.maxY + labelBox.box.height * 0.85)
                let pixelRect = CGRect(
                    x: cropMinX * w,
                    y: (1.0 - cropMaxY) * h,
                    width: (cropMaxX - cropMinX) * w,
                    height: (cropMaxY - cropMinY) * h
                ).integral
                if pixelRect.width > 20, pixelRect.height > 10,
                   let cropped = cg.cropping(to: pixelRect),
                   let upscaledCG = upscaleContrastForRescue(cropped, scale: 3.5, contrast: 1.32, brightness: -0.02) {
                    let req = VNRecognizeTextRequest()
                    req.recognitionLevel = .accurate
                    req.recognitionLanguages = ["en-US", "zh-Hans"]
                    req.usesLanguageCorrection = false
                    req.minimumTextHeight = 0.12
                    let handler = VNImageRequestHandler(cgImage: upscaledCG, orientation: .up, options: [:])
                    try? handler.perform([req])
                    let boxes = (req.results ?? []).compactMap { obs -> TextBox? in
                        guard let top = obs.topCandidates(1).first else { return nil }
                        let raw = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !raw.isEmpty else { return nil }
                        return TextBox(text: raw, normalized: normalizeOCRText(raw), box: obs.boundingBox, confidence: top.confidence, isStrip: true)
                    }
                    let text = boxes.sorted(by: { $0.box.minX < $1.box.minX }).map(\.normalized).joined(separator: " ")
                    if let rescuedNum = extractHeaderFieldMatch(keys: numberKeys, boxes: boxes, fullText: text, kind: .reportNumber) {
                        var cleaned = rescuedNum.value.replacingOccurrences(of: " ", with: "")
                        if let parenRange = cleaned.range(of: "(") ?? cleaned.range(of: "（") {
                            cleaned = String(cleaned[..<parenRange.lowerBound])
                        }
                        let newConf = rescuedNum.sourceBox?.confidence ?? 0.88
                        if !cleaned.isEmpty && (draft.reportNumber.isEmpty || (newConf >= 0.82 && newConf >= reportNumberConfidence - 0.02)) {
                            draft.reportNumber = cleaned
                            reportNumberConfidence = newConf
                        }
                    }
                }
            }
        }
    }

    private static func upscaleContrastForRescue(
        _ cropped: CGImage,
        scale: CGFloat,
        contrast: Double,
        brightness: Double,
        emphasizeColoredInk: Bool = false
    ) -> CGImage? {
        var ci = CIImage(cgImage: cropped)
        if let lanczos = CIFilter(name: "CILanczosScaleTransform") {
            lanczos.setValue(ci, forKey: kCIInputImageKey)
            lanczos.setValue(scale, forKey: kCIInputScaleKey)
            lanczos.setValue(1.0, forKey: kCIInputAspectRatioKey)
            if let out = lanczos.outputImage { ci = out }
        }
        if emphasizeColoredInk, let matrix = CIFilter(name: "CIColorMatrix") {
            // 将浅红/橙色异常数值（G/B 通道显著低于纸底）转为深黑墨迹，避免普通灰度去饱和把红字淡化
            let channelWeights = CIVector(x: 0.08, y: 0.46, z: 0.46, w: 0)
            matrix.setValue(ci, forKey: kCIInputImageKey)
            matrix.setValue(channelWeights, forKey: "inputRVector")
            matrix.setValue(channelWeights, forKey: "inputGVector")
            matrix.setValue(channelWeights, forKey: "inputBVector")
            matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
            if let out = matrix.outputImage { ci = out }
        }
        if let color = CIFilter(name: "CIColorControls") {
            color.setValue(ci, forKey: kCIInputImageKey)
            color.setValue(contrast, forKey: kCIInputContrastKey)
            color.setValue(brightness, forKey: kCIInputBrightnessKey)
            color.setValue(emphasizeColoredInk ? 1.0 : 0.35, forKey: kCIInputSaturationKey)
            if let out = color.outputImage { ci = out }
        }
        return sharedCIContext.createCGImage(ci, from: ci.extent)
    }

    private static func inferSpecies(from text: String) -> PetSpecies? {
        let dogMarkers = [
            "犬", "狗", "DOG", "CANINE",
            "泰迪", "贵宾", "柯基", "金毛", "拉布拉多", "萨摩耶", "比熊", "博美",
            "法斗", "巴哥", "柴犬", "边牧", "哈士奇", "雪纳瑞", "德牧", "约克夏",
            "马尔济斯", "西施", "吉娃娃", "腊肠", "斗牛", "阿拉斯加", "秋田", "田园犬"
        ]
        let catMarkers = [
            "猫", "CAT", "FELINE",
            "英短", "美短", "布偶", "蓝猫", "银渐层", "金渐层", "加菲", "暹罗",
            "斯芬克斯", "无毛猫", "德文", "缅因", "挪威森林", "波斯", "折耳",
            "曼基康", "橘猫", "狸花", "三花", "奶牛猫", "田园猫"
        ]
        if dogMarkers.contains(where: { text.localizedCaseInsensitiveContains($0) }) || text.uppercased() == "D" {
            return .dog
        }
        if catMarkers.contains(where: { text.localizedCaseInsensitiveContains($0) }) || text.uppercased() == "C" {
            return .cat
        }
        return nil
    }

    private static let metadataLabelStopWords: [String] = [
        "昵称", "宠物名", "宠物姓名", "爱宠姓名", "动物名", "动物ID", "患宠",
        "性别", "爱宠性别", "宠物性别", "年龄", "宠物年龄", "爱宠年龄",
        "物种", "宠物种类", "种类", "动物种类", "动物类别", "动物类型", "品种", "爱宠品种",
        "样本类型", "标本类型", "送检样本", "样本",
        "主人", "主人姓名", "主人名", "主人姓名/电话", "宠主姓名", "宠主电话", "电话", "手机", "手机号码", "地址",
        "医生", "报告医生", "主治医生", "送检医生", "检验医生", "审核医生", "检验医师", "审核医师", "医师", "审核",
        "编号", "报告单号", "检验号", "样本号", "样本编号", "病例号", "病历号",
        "检测时间", "报告时间", "检验时间", "测试时间", "采样时间", "检测日期", "打印日期", "打印时间", "日期",
        "宠物体重", "体重", "备注", "注释", "诊断", "LIS"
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

    private static func extractHeaderFieldValue(
        keys: [String],
        boxes: [TextBox],
        fullText: String,
        kind: HeaderFieldKind = .general
    ) -> String? {
        extractHeaderFieldMatch(keys: keys, boxes: boxes, fullText: fullText, kind: kind)?.value
    }

    /// 优先用二维空间紧邻查找（适配输入框带边框导致行高微小偏移的报告），再回退整段正则，并严格过滤跨栏串字
    private static func extractHeaderFieldMatch(
        keys: [String],
        boxes: [TextBox],
        fullText: String,
        kind: HeaderFieldKind = .general
    ) -> (value: String, sourceBox: TextBox?)? {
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
                        return (cleaned, labelBox)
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
                            return (cleaned, cand)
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
                    return (cleaned, nil)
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
            let extraRejects = ["医院", "检查", "诊断", "复诊", "建议", "日期", "时间", "结果", "结论", "样本", "犬科", "猫科", "全血", "血清", "血浆", "静脉血", "动脉血", "绝育"]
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

    private static func extractReportDateWithSource(
        from text: String,
        boxes: [TextBox] = []
    ) -> (date: Date, fromPrintLine: Bool, hasTime: Bool)? {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current

        let dateKeys = ["检测时间", "检侧时间", "检测时问", "检測时间", "测试时间", "检验时间", "检验时问", "报告时间", "报告时问", "检测日期", "检验日期", "报告日期"]
        let cnRegex = try? NSRegularExpression(
            pattern: #"(2[0O]\d{2})\s*年\s*(\d{1,2})\s*月\s*(\d{1,2})\s*[日号]?(?:\s*[\(（]?\s*(\d{1,2}\s*[:\.;；：]\s*\d{2}(?:\s*[:\.;；：]\s*\d{2})?)\s*[\)）]?)?"#
        )
        let numericPatterns: [(regex: String, formats: [String], hasTime: Bool)] = [
            (#"(2[0O]\d{2}\s*[-/\.]\s*\d{1,2}\s*[-/\.]\s*\d{1,2})\s*[\(（\s]*(\d{1,2}\s*[:\.;；：]\s*\d{2}(?:\s*[:\.;；：]\s*\d{2})?)[\)）]?"#, ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy/MM/dd HH:mm:ss", "yyyy/MM/dd HH:mm", "yyyy.MM.dd HH:mm:ss", "yyyy.MM.dd HH:mm"], true),
            (#"(2[0O]\d{2}\s*[-/\.]\s*\d{1,2}\s*[-/\.]\s*\d{1,2})"#, ["yyyy-MM-dd", "yyyy/MM/dd", "yyyy.MM.dd"], false)
        ]

        func parseTimeComponents(_ rawTime: String) -> [Int]? {
            let normalized = rawTime
                .replacingOccurrences(of: "：", with: ":")
                .replacingOccurrences(of: "；", with: ":")
                .replacingOccurrences(of: ";", with: ":")
                .replacingOccurrences(of: ".", with: ":")
                .replacingOccurrences(of: " ", with: "")
            let comps = normalized.split(separator: ":").compactMap { Int($0) }
            guard comps.count >= 2, (0..<24).contains(comps[0]), (0..<60).contains(comps[1]) else {
                return nil
            }
            return comps
        }

        func parseDate(in rawCorpus: String) -> (date: Date, hasTime: Bool)? {
            let corpus = rawCorpus
                .replacingOccurrences(of: "2O", with: "20")
                .replacingOccurrences(of: "2o", with: "20")
            if let cnRegex {
                let matches = cnRegex.matches(in: corpus, range: NSRange(corpus.startIndex..., in: corpus))
                var bestCN: (date: Date, hasTime: Bool)?
                for match in matches {
                    guard let rY = Range(match.range(at: 1), in: corpus),
                          let rM = Range(match.range(at: 2), in: corpus),
                          let rD = Range(match.range(at: 3), in: corpus),
                          let year = Int(corpus[rY]), let month = Int(corpus[rM]), let day = Int(corpus[rD]) else {
                        continue
                    }
                    let datePart = String(format: "%04d-%02d-%02d", year, month, day)
                    if match.range(at: 4).location != NSNotFound,
                       let rT = Range(match.range(at: 4), in: corpus),
                       let comps = parseTimeComponents(String(corpus[rT])) {
                        let timeStr: String = comps.count >= 3 && (0..<60).contains(comps[2])
                            ? String(format: "%02d:%02d:%02d", comps[0], comps[1], comps[2])
                            : String(format: "%02d:%02d", comps[0], comps[1])
                        for fmt in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"] {
                            formatter.dateFormat = fmt
                            if let parsed = formatter.date(from: "\(datePart) \(timeStr)") {
                                return (parsed, true)
                            }
                        }
                    }
                    formatter.dateFormat = "yyyy-MM-dd"
                    if bestCN == nil, let parsed = formatter.date(from: datePart) {
                        bestCN = (parsed, false)
                    }
                }
                if let bestCN {
                    return bestCN
                }
            }

            for group in numericPatterns {
                guard let regex = try? NSRegularExpression(pattern: group.regex) else { continue }
                if let match = regex.firstMatch(in: corpus, range: NSRange(corpus.startIndex..., in: corpus)) {
                    var dateString = ""
                    if group.hasTime,
                       match.numberOfRanges >= 3,
                       let r1 = Range(match.range(at: 1), in: corpus),
                       let r2 = Range(match.range(at: 2), in: corpus),
                       let comps = parseTimeComponents(String(corpus[r2])) {
                        let d = String(corpus[r1]).replacingOccurrences(of: " ", with: "")
                        let t = comps.count >= 3 && (0..<60).contains(comps[2])
                            ? String(format: "%02d:%02d:%02d", comps[0], comps[1], comps[2])
                            : String(format: "%02d:%02d", comps[0], comps[1])
                        dateString = "\(d) \(t)"
                    } else if let r1 = Range(match.range(at: 1), in: corpus) {
                        dateString = String(corpus[r1]).replacingOccurrences(of: " ", with: "")
                    }
                    for fmt in group.formats {
                        formatter.dateFormat = fmt
                        if let parsed = formatter.date(from: dateString) {
                            return (parsed, group.hasTime && dateString.contains(":"))
                        }
                    }
                }
            }
            return nil
        }

        // 0. 空间邻近提取（防止 "检测时间:" 与右侧 "2026年11月20日 13:11:37" 分框时被拆散，并优先采用含时分的完整匹配）
        var bestNonPrintFallback: (date: Date, hasTime: Bool)?
        let rightStopWords = ["电话", "地址", "宠物", "性别", "年龄", "医院", "打印"]
        for key in dateKeys {
            for labelBox in boxes {
                let compact = labelBox.normalized.replacingOccurrences(of: " ", with: "")
                guard compact.contains(key), !compact.contains("打印") else { continue }
                let rowBoxes = boxes.filter { cand in
                    let candCompact = cand.normalized.replacingOccurrences(of: " ", with: "")
                    if cand.box.minX > labelBox.box.maxX + 0.02,
                       rightStopWords.contains(where: { candCompact.contains($0) }) {
                        return false
                    }
                    let refY = cand.box.minX >= labelBox.midX ? labelBox.rightMidY : labelBox.midY
                    return cand.box.minX >= labelBox.box.minX - 0.01
                        && cand.box.minX <= labelBox.box.maxX + 0.36
                        && abs(cand.midY - refY) <= Swift.max(0.018, labelBox.box.height * 1.35)
                }
                .sorted { $0.box.minX < $1.box.minX }
                let joined = rowBoxes.map(\.normalized).joined(separator: " ")
                if let parsed = parseDate(in: joined) {
                    if parsed.hasTime {
                        return (parsed.date, false, true)
                    }
                    if bestNonPrintFallback == nil {
                        bestNonPrintFallback = parsed
                    }
                }
            }
        }

        let lines = text.components(separatedBy: .newlines)
        let tier1 = lines.filter { line in
            let compact = line.replacingOccurrences(of: " ", with: "")
            let isPrintLine = compact.contains("打印日期") || compact.contains("打印时间")
            guard !isPrintLine else { return false }
            return dateKeys.contains(where: { compact.contains($0) })
        }
        let tier2 = lines.filter { line in
            let isPrintLine = line.contains("打印日期") || line.contains("打印时间")
            guard !isPrintLine else { return false }
            return line.contains("采样时间") || line.contains("送检时间") || line.contains("日期") || line.contains("时间")
        }
        let tier3 = lines.filter { $0.contains("202") || $0.contains("打印日期") || $0.contains("打印时间") }

        for (idx, corpusLines) in [tier1, tier2].enumerated() where !corpusLines.isEmpty {
            _ = idx
            if let parsed = parseDate(in: corpusLines.joined(separator: "\n")) {
                if parsed.hasTime {
                    return (parsed.date, false, true)
                }
                if bestNonPrintFallback == nil {
                    bestNonPrintFallback = parsed
                }
            }
        }
        if let fallback = bestNonPrintFallback {
            return (fallback.date, false, fallback.hasTime)
        }
        if !tier3.isEmpty, let parsed = parseDate(in: tier3.joined(separator: "\n")) {
            let isPrint = !tier3.contains(where: { !$0.contains("打印日期") && !$0.contains("打印时间") && $0.contains("202") })
            return (parsed.date, isPrint, parsed.hasTime)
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
        if text.contains("化学发光") || text.contains("荧光免疫") || text.contains("免疫检测") || text.contains("免疫分析") || text.contains("胶体金")
            || text.contains("皮质醇") || text.localizedCaseInsensitiveContains("Cortisol")
            || text.contains("cCRP") || text.contains("SAA") || text.contains("fSAA") || text.contains("cPL") || text.contains("fPL")
            || text.contains("NT-proBNP") {
            return .immunoassay
        }
        if text.contains("生化") || text.contains("血气") || text.contains("电解质") || text.contains("肝功") || text.contains("肾功")
            || (text.contains("pCO2") && text.contains("HCO3"))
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

        var unitAfterRef: Bool {
            guard let u = unitX, let r = refX else { return false }
            return u > r
        }
    }

    private struct ParsedRowWithPositions {
        var item: LabIndicatorItem
        let resultMidX: CGFloat?
        let unitMidX: CGFloat?
        let refMidX: CGFloat?
        let valueBox: CGRect?
        let valueConfidence: Float
        let rowMidY: CGFloat
        let nameMaxX: CGFloat
        let refMinX: CGFloat?
    }

    private static func parseLabTables(from pageRowsList: [[VisualRow]], pageImages: [UIImage?] = []) -> [LabIndicatorItem] {
        var collected: [LabIndicatorItem] = []
        var seenKeys = Set<String>()

        for (pageIdx, pageRows) in pageRowsList.enumerated() {
            let pass1 = parseLabTablePage(pageRows, overrideColumns: nil)
            var finalParsed = pass1.parsedRows
            var resolvedColumns = pass1.headerColumns

            // 若表头缺失或部分列（如 "结果"）被漏识，从已锚定参考/单位的行中反推各列中位数 X 坐标再二遍纠偏
            let needsRefinement = pass1.headerColumns.resultX == nil || pass1.headerColumns.refX == nil || pass1.headerColumns.unitX == nil
            if needsRefinement || pass1.resultXSamples.count >= 4 {
                var refined = pass1.headerColumns
                if refined.resultX == nil || pass1.resultXSamples.count >= 4 {
                    if let medResult = medianCGFloat(pass1.resultXSamples) {
                        refined.resultX = medResult
                    }
                }
                if refined.unitX == nil, let medUnit = medianCGFloat(pass1.unitXSamples) {
                    refined.unitX = medUnit
                }
                if refined.refX == nil, let medRef = medianCGFloat(pass1.refXSamples) {
                    refined.refX = medRef
                }
                resolvedColumns = refined
                let pass2 = parseLabTablePage(pageRows, overrideColumns: refined)
                if pass2.parsedRows.count >= pass1.parsedRows.count {
                    finalParsed = pass2.parsedRows
                }
            }

            let pageImage = pageIdx < pageImages.count ? pageImages[pageIdx] : nil
            let hasValidValue = finalParsed.contains {
                !$0.item.valueText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            if !hasValidValue,
               let pageImage,
               let rescued = rescueLabTableSectionIfNeeded(in: pageImage, pageRows: pageRows),
               rescued.rows.contains(where: { !$0.item.valueText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                finalParsed = rescued.rows
                resolvedColumns = rescued.columns
            }

            // 对仍缺失结果值的指标行，按「项目名右侧 ~ 参考范围左侧」逐格 4.0x 红色/深色墨迹增强重识（密排表按相邻行距收窄防串行）
            if let pageImage {
                for idx in finalParsed.indices {
                    guard finalParsed[idx].item.valueText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        continue
                    }
                    let prevGap = idx > 0 ? abs(finalParsed[idx - 1].rowMidY - finalParsed[idx].rowMidY) : nil
                    let nextGap = idx + 1 < finalParsed.count ? abs(finalParsed[idx + 1].rowMidY - finalParsed[idx].rowMidY) : nil
                    let minNeighborGap = [prevGap, nextGap].compactMap { $0 }.min()
                    let padY = minNeighborGap.map { Swift.min(0.020, Swift.max(0.0055, $0 * 0.45)) } ?? 0.020
                    if let cellHit = rescueMissingValueCell(
                        in: pageImage,
                        rowMidY: finalParsed[idx].rowMidY,
                        padY: padY,
                        nameMaxX: finalParsed[idx].nameMaxX,
                        refMinX: finalParsed[idx].refMinX,
                        resultXHint: resolvedColumns.resultX
                    ) {
                        var updated = finalParsed[idx]
                        updated.item.valueText = cellHit.value
                        updated.item.numericValue = LabIndicatorItem.parseNumericValue(cellHit.value)
                        if updated.item.unit.isEmpty
                            || (cellHit.unit == "μg/dL" && updated.item.unit.caseInsensitiveCompare("ng/dl") == .orderedSame) {
                            if let newUnit = cellHit.unit, !newUnit.isEmpty {
                                updated.item.unit = newUnit
                            }
                        }
                        if updated.item.refMin != nil || updated.item.refMax != nil {
                            updated.item.recalculateFlag()
                        } else if !cellHit.arrowHint.isEmpty {
                            updated.item.flag = LabIndicatorItem.evaluateFlag(
                                numericValue: updated.item.numericValue,
                                valueText: updated.item.valueText,
                                refMin: updated.item.refMin,
                                refMax: updated.item.refMax,
                                hintText: cellHit.arrowHint
                            )
                        } else {
                            updated.item.recalculateFlag()
                        }
                        finalParsed[idx] = updated
                    }
                }
            }

            for var parsed in finalParsed {
                let valClean = parsed.item.valueText.trimmingCharacters(in: .whitespacesAndNewlines)
                let hasShortDecimal = valClean.range(of: #"^[<>≤≥]?-?\d+\.\d$"#, options: .regularExpression) != nil
                let shouldRefineNumeric = parsed.item.numericValue != nil
                    && (parsed.valueConfidence < 0.94 || (finalParsed.count <= 8 && hasShortDecimal))
                if let pageImage,
                   let vBox = parsed.valueBox,
                   shouldRefineNumeric,
                   let rescued = rescueLowConfidenceNumericValue(
                    in: pageImage,
                    box: vBox,
                    originalText: parsed.item.valueText,
                    originalConfidence: parsed.valueConfidence
                   ) {
                    parsed.item.valueText = rescued
                    if parsed.item.refMin != nil || parsed.item.refMax != nil {
                        parsed.item.recalculateFlag()
                    } else {
                        parsed.item.numericValue = LabIndicatorItem.parseNumericValue(rescued)
                    }
                }
                let item = parsed.item
                let prefixPart = item.indexPrefix.isEmpty ? "" : "\(item.indexPrefix)|"
                let dedupKey = "\(prefixPart)\(item.code.lowercased())|\(item.name)|\(item.valueText)"
                if seenKeys.insert(dedupKey).inserted {
                    collected.append(item)
                }
            }
        }
        return collected
    }

    private static func rescueLowConfidenceNumericValue(
        in image: UIImage,
        box: CGRect,
        originalText: String,
        originalConfidence: Float
    ) -> String? {
        guard let cg = normalizedCGImage(from: image) else { return nil }
        let w = CGFloat(cg.width)
        let h = CGFloat(cg.height)
        guard w >= 100, h >= 100 else { return nil }

        // 放宽右侧冗余，防止按 token 均分后的子框裁掉小数末位（如 4.552 被截成 4.5）
        let minX = Swift.max(0.0, box.minX - 0.014)
        let maxX = Swift.min(1.0, box.maxX + 0.038)
        let minY = Swift.max(0.0, box.minY - 0.008)
        let maxY = Swift.min(1.0, box.maxY + 0.008)
        let pixelRect = CGRect(
            x: minX * w,
            y: (1.0 - maxY) * h,
            width: (maxX - minX) * w,
            height: (maxY - minY) * h
        ).integral
        guard pixelRect.width >= 8, pixelRect.height >= 6,
              let cropped = cg.cropping(to: pixelRect),
              let upCG = upscaleContrastForRescue(
                cropped,
                scale: 4.0,
                contrast: 1.55,
                brightness: 0.04,
                emphasizeColoredInk: true
              ) else {
            return nil
        }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.12
        let handler = VNImageRequestHandler(cgImage: upCG, orientation: .up, options: [:])
        try? handler.perform([request])

        let recognized = (request.results ?? []).compactMap { obs -> (text: String, confidence: Float)? in
            guard let top = obs.topCandidates(1).first else { return nil }
            let raw = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            return raw.isEmpty ? nil : (raw, top.confidence)
        }
        guard let first = recognized.first else { return nil }
        let maxConf = recognized.map(\.confidence).max() ?? first.confidence

        let joinedText = recognized.map(\.text).joined(separator: " ")
        let splitParts = splitMergedTableCell(normalizeOCRText(joinedText))
        let candidates = coalesceRowTokens(splitParts.map { ($0, 0.5) }, refX: nil)
            .map { normalizeResultValueAndHint($0.text).value }
            .filter { isResultValueToken($0) && LabIndicatorItem.parseNumericValue($0) != nil }

        // 优先选择带小数的候选数值（跳过箭头误识的孤立整数）
        guard let cleaned = candidates.first(where: { $0.contains(".") }) ?? candidates.first else {
            return nil
        }
        if originalText.contains(".") && !cleaned.contains(".") {
            return nil
        }
        let origTrim = originalText.trimmingCharacters(in: .whitespacesAndNewlines)
        let isPrecisionExtension = origTrim.range(of: #"^[<>≤≥]?-?\d+\.\d$"#, options: .regularExpression) != nil
            && cleaned.hasPrefix(origTrim)
            && cleaned.count > origTrim.count
            && maxConf >= 0.72
        guard isPrecisionExtension || maxConf > originalConfidence + 0.02 else {
            return nil
        }
        return cleaned
    }

    private static func rescueMissingValueCell(
        in image: UIImage,
        rowMidY: CGFloat,
        padY: CGFloat = 0.020,
        nameMaxX: CGFloat,
        refMinX: CGFloat?,
        resultXHint: CGFloat?
    ) -> (value: String, arrowHint: String, unit: String?)? {
        guard rowMidY > 0.02, rowMidY < 0.98,
              let cg = normalizedCGImage(from: image) else {
            return nil
        }
        let w = CGFloat(cg.width)
        let h = CGFloat(cg.height)
        guard w >= 120, h >= 120 else { return nil }

        let leftBound = Swift.max(0.18, nameMaxX + 0.012)
        let rightBound = Swift.min(refMinX.map { $0 - 0.012 } ?? 0.68, 0.72)
        guard rightBound - leftBound >= 0.06 else { return nil }

        let center = resultXHint.map { Swift.min(rightBound - 0.03, Swift.max(leftBound + 0.03, $0)) }
            ?? (leftBound + rightBound) * 0.5
        let cropMinX = Swift.max(leftBound, center - 0.16)
        let cropMaxX = Swift.min(rightBound, center + 0.16)
        guard cropMaxX - cropMinX >= 0.05 else { return nil }

        let cropMinY = Swift.max(0.01, rowMidY - padY)
        let cropMaxY = Swift.min(0.99, rowMidY + padY)
        let pixelRect = CGRect(
            x: cropMinX * w,
            y: (1.0 - cropMaxY) * h,
            width: (cropMaxX - cropMinX) * w,
            height: (cropMaxY - cropMinY) * h
        ).integral
        guard pixelRect.width >= 20, pixelRect.height >= 10,
              let cropped = cg.cropping(to: pixelRect),
              let upscaledCG = upscaleContrastForRescue(
                cropped,
                scale: 4.0,
                contrast: 1.55,
                brightness: 0.04,
                emphasizeColoredInk: true
              ) else {
            return nil
        }

        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["en-US", "zh-Hans"]
        req.usesLanguageCorrection = false
        req.minimumTextHeight = 0.08
        let handler = VNImageRequestHandler(cgImage: upscaledCG, orientation: .up, options: [:])
        try? handler.perform([req])

        let boxes = (req.results ?? []).compactMap { obs -> TextBox? in
            guard let top = obs.topCandidates(1).first else { return nil }
            let raw = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return nil }
            let norm = normalizeOCRText(raw)
            // 排除意外切入的表头或参考范围标签文字
            if norm.contains("结果值") || norm.contains("参考") || norm.contains("检测项目")
                || norm.contains("基础值") || norm.contains("正常") || norm.contains("偏低") || norm.contains("偏高") {
                return nil
            }
            return TextBox(text: raw, normalized: norm, box: obs.boundingBox, confidence: top.confidence, isStrip: true)
        }.sorted { $0.box.minX < $1.box.minX }

        guard !boxes.isEmpty else { return nil }

        var rawTokens: [(text: String, midX: CGFloat)] = []
        for box in boxes {
            for part in splitMergedTableCell(box.normalized) {
                rawTokens.append((part, box.midX))
            }
        }
        let tokens = coalesceRowTokens(rawTokens, refX: nil)

        var foundUnit: String?
        var valueCandidate: (value: String, arrowHint: String, isDecimal: Bool, dist: CGFloat)?
        for tok in tokens {
            if let unit = parseUnitToken(tok.text) {
                if foundUnit == nil { foundUnit = unit }
                continue
            }
            if isPureNoiseFlagSymbol(tok.text) { continue }
            if isResultValueToken(tok.text) {
                let norm = normalizeResultValueAndHint(tok.text)
                let isDec = norm.value.contains(".")
                let dist = abs(tok.midX - 0.5)
                if let cur = valueCandidate {
                    // 小数数值优先于可能是 "↑" 误识的孤立整数（如 "1"）
                    if (isDec && !cur.isDecimal) || (isDec == cur.isDecimal && dist < cur.dist) {
                        valueCandidate = (norm.value, norm.arrowHint, isDec, dist)
                    }
                } else {
                    valueCandidate = (norm.value, norm.arrowHint, isDec, dist)
                }
            }
        }
        guard let hit = valueCandidate, !hit.value.isEmpty else {
            return nil
        }
        return (hit.value, hit.arrowHint, foundUnit)
    }

    private static func rescueLabTableSectionIfNeeded(
        in image: UIImage,
        pageRows: [VisualRow]
    ) -> (rows: [ParsedRowWithPositions], columns: TableColumns)? {
        let joinedAll = pageRows.map(\.joinedText).joined(separator: "\n")
        let isLikelyImaging = (joinedAll.contains("腹部超声") || joinedAll.contains("超声所见") || joinedAll.contains("检查印象"))
            && !joinedAll.contains("检测项目") && !joinedAll.contains("检验项目") && !joinedAll.contains("结果值")
        guard !isLikelyImaging else { return nil }

        let anchorMarkers = ["检测结果", "检验结果", "检测项目", "检验项目", "结果值", "测定结果", "参考范围", "参考区间", "参考值"]
        guard let anchorRow = pageRows.first(where: { row in
            anchorMarkers.contains(where: { row.joinedText.contains($0) })
        }) else {
            return nil
        }

        let stopMarkers = ["临床意义", "单位换算", "换算单位", "判读指南", "诊断指南", "结果说明", "临床诊断提示", "检验医生", "审核医生", "打印日期", "打印时间"]
        let bottomRow = pageRows.first { row in
            row.midY < anchorRow.midY - 0.02
                && (stopMarkers.contains(where: { row.joinedText.contains($0) })
                    || row.joinedText.range(of: #"^注\s*[:：]"#, options: .regularExpression) != nil)
        }

        let topY = Swift.min(0.88, anchorRow.midY + 0.035)
        let bottomY = bottomRow.map { Swift.max(0.06, $0.midY - 0.01) } ?? Swift.max(0.06, topY - 0.36)
        guard topY - bottomY >= 0.08, topY - bottomY <= 0.62,
              let cg = normalizedCGImage(from: image) else {
            return nil
        }

        let w = CGFloat(cg.width)
        let h = CGFloat(cg.height)
        guard w >= 120, h >= 120 else { return nil }

        let minX: CGFloat = 0.01
        let maxX: CGFloat = 0.99
        let pixelRect = CGRect(
            x: minX * w,
            y: (1.0 - topY) * h,
            width: (maxX - minX) * w,
            height: (topY - bottomY) * h
        ).integral
        guard pixelRect.width > 32, pixelRect.height > 24,
              let cropped = cg.cropping(to: pixelRect),
              let upscaledCG = upscaleContrastForRescue(
                cropped,
                scale: 3.0,
                contrast: 1.52,
                brightness: 0.03,
                emphasizeColoredInk: true
              ) else {
            return nil
        }

        let detected = (try? recognizeTextBoxes(
            cgImage: upscaledCG,
            orientation: .up,
            usesLanguageCorrection: true,
            minimumTextHeight: 0.008,
            isStrip: true
        )) ?? []
        guard !detected.isEmpty else { return nil }

        let spanX = maxX - minX
        let spanY = topY - bottomY
        let mappedBoxes = detected.map { box in
            TextBox(
                text: box.text,
                normalized: box.normalized,
                box: CGRect(
                    x: minX + box.box.minX * spanX,
                    y: bottomY + box.box.minY * spanY,
                    width: box.box.width * spanX,
                    height: box.box.height * spanY
                ),
                leftMidY: bottomY + box.leftMidY * spanY,
                rightMidY: bottomY + box.rightMidY * spanY,
                confidence: box.confidence,
                isStrip: true
            )
        }
        let rows = clusterIntoVisualRows(deduplicateOverlappingBoxes(mappedBoxes), pageIndex: 0)
            .filter { !isBackgroundClutterRow($0) }
        guard !rows.isEmpty else { return nil }

        let pass1 = parseLabTablePage(rows, overrideColumns: nil)
        var best = pass1.parsedRows
        var bestCols = pass1.headerColumns
        let needsRefinement = pass1.headerColumns.resultX == nil || pass1.headerColumns.refX == nil || pass1.headerColumns.unitX == nil
        if needsRefinement || pass1.resultXSamples.count >= 4 {
            var refined = pass1.headerColumns
            if (refined.resultX == nil || pass1.resultXSamples.count >= 4),
               let medResult = medianCGFloat(pass1.resultXSamples) {
                refined.resultX = medResult
            }
            if refined.unitX == nil, let medUnit = medianCGFloat(pass1.unitXSamples) {
                refined.unitX = medUnit
            }
            if refined.refX == nil, let medRef = medianCGFloat(pass1.refXSamples) {
                refined.refX = medRef
            }
            bestCols = refined
            let pass2 = parseLabTablePage(rows, overrideColumns: refined)
            if pass2.parsedRows.count >= pass1.parsedRows.count {
                best = pass2.parsedRows
            }
        }
        return best.isEmpty ? nil : (best, bestCols)
    }

    private static func medianCGFloat(_ values: [CGFloat]) -> CGFloat? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    private static func parseLabTablePage(
        _ pageRows: [VisualRow],
        overrideColumns: TableColumns?
    ) -> (parsedRows: [ParsedRowWithPositions], headerColumns: TableColumns, resultXSamples: [CGFloat], unitXSamples: [CGFloat], refXSamples: [CGFloat]) {
        var collected: [ParsedRowWithPositions] = []
        var seenKeys = Set<String>()
        var columns = overrideColumns ?? TableColumns()
        var headerColumns = TableColumns()
        var resultXSamples: [CGFloat] = []
        var unitXSamples: [CGFloat] = []
        var refXSamples: [CGFloat] = []
        var currentSection = ""
        var inTable = false
        var reachedFooterOrChart = false
        var lastItemRowY: CGFloat? = nil

        for row in pageRows {
            let rowText = row.joinedText

            // 遇到图表区、临床意义/提示正文、科普判读指南表、页脚时终止本页表格扫描
            if rowText.contains("结果说明")
                || rowText.contains("临床意义")
                || rowText.contains("临床诊断提示")
                || rowText.contains("单位换算")
                || rowText.contains("换算单位")
                || (rowText.contains("换算") && (rowText.contains("单位") || rowText.contains("单住") || rowText.contains("nmol") || rowText.contains("→") || rowText.contains("->")))
                || rowText.contains("判读指南")
                || rowText.contains("诊断指南")
                || rowText.contains("参考指南")
                || rowText.contains("临床指南")
                || (rowText.contains("物种") && (rowText.contains("项目") || rowText.contains("减退") || rowText.contains("亢进") || rowText.contains("正常")))
                || rowText.contains("甲状腺机能减退")
                || rowText.contains("甲状腺机能亢进")
                || rowText.contains("机能减退")
                || rowText.contains("机能亢进")
                || rowText.range(of: #"^注\s*[:：]"#, options: .regularExpression) != nil
                || rowText.contains("腹部超声可见")
                || rowText.contains("检查印象")
                || rowText.contains("检查所见")
                || rowText.contains("镜检可见")
                || rowText.contains("镜检所见")
                || rowText.contains("PLT-RBC")
                || rowText.contains("此报告仅对此样本负责")
                || rowText.contains("本检测结果仅对本样本负责")
                || rowText.contains("此化验报告仅对当前样本负责")
                || rowText.contains("仅对本样本负责")
                || rowText.contains("对本样本负责")
                || (collected.count >= 3 && rowText.contains("样本负责"))
                || rowText.contains("仅供临床医生参考")
                || (collected.count >= 3 && rowText.contains("仅供参考"))
                || (rowText.contains("LAS") && (rowText.contains("DIFF") || collected.count >= 5))
                || rowText.range(of: #"^图\s*\d+\s*:"#, options: .regularExpression) != nil
                || rowText.range(of: #"^\[[A-Za-z0-9#%/\-]{2,14}\]$"#, options: .regularExpression) != nil
                || (collected.count >= 5 && rowText.range(of: #"^(?:WBC|RBC|PLT|MAS|DIFF)$"#, options: .regularExpression) != nil)
                || (collected.count >= 5 && rowText.range(of: #"^[\u4e00-\u9fff]{2,10}(?:增加|减少|增多|减低|升高|降低|聚集|核左移)$"#, options: .regularExpression) != nil) {
                reachedFooterOrChart = true
            }
            if reachedFooterOrChart { continue }

            // 跳过细胞形态图页的统计摘要行（如 "个数:36个/378张"）
            if rowText.contains("个数:") || (rowText.contains("张") && rowText.contains("浓度:")) {
                continue
            }
            // 跳过明显的曲线图坐标刻度行（如 "0 200 400 600 799" 或 "0 10 20 30 fL"）
            if isChartAxisTickRow(row) {
                continue
            }

            // 表头关键词强制拦截（即便因轻微斜率把首行参考条件 "低:<1.0" 带到表头行上，也只提取列坐标并激活表格，绝不当作指标行）
            let normalizedRowCompact = canonicalHeaderCompact(rowText)
            let containsStrongHeaderPhrase = normalizedRowCompact.contains("检测项目")
                || normalizedRowCompact.contains("检验项目")
                || normalizedRowCompact.contains("检查项目")
                || normalizedRowCompact.contains("项目名称")
                || normalizedRowCompact.contains("中英文")

            // 检测表头行，定位各列 X 坐标锚点
            if isTableHeaderRow(rowText) || (containsStrongHeaderPhrase && !rowText.hasPrefix("注")) {
                inTable = true
                headerColumns = detectTableColumns(in: row)
                if let overrideColumns {
                    columns = TableColumns(
                        resultX: overrideColumns.resultX ?? headerColumns.resultX,
                        unitX: overrideColumns.unitX ?? headerColumns.unitX,
                        refX: overrideColumns.refX ?? headerColumns.refX,
                        conclusionX: overrideColumns.conclusionX ?? headerColumns.conclusionX
                    )
                } else {
                    columns = headerColumns
                }
                continue
            }

            // 彩条表头部分文字漏识时（如仅识别出 "检测项目(中/英文)" 或小标题 "检测结果"），仍激活表格状态并跳过表头行本身
            if isStandaloneLabHeaderRow(rowText) {
                inTable = true
                continue
            }

            // 尚未碰到表头但该行已经具备明显检验指标格式（例如裁剪拍到表格中间）
            if !inTable && !looksLikeLabRow(rowText) {
                continue
            }

            // 处理多行参考范围续行与两行英文副标题（如 "Canine TT4" + "正常偏低:1.0-2.0" / "正常:1.0-4.0" / "高:>4.0"）
            if inTable,
               !collected.isEmpty,
               let prevY = lastItemRowY {
                let resultBoundary = columns.resultX ?? 0.44
                let refBoundary = columns.refX ?? (columns.resultX.map { $0 + 0.08 } ?? 0.48)
                let dyFromPrev = abs(prevY - row.midY)

                func isRefOrStackedBox(_ b: TextBox) -> Bool {
                    let t = b.normalized.trimmingCharacters(in: .whitespacesAndNewlines)
                    return isStackedReferenceContinuationRow(t)
                        || isReferenceRangeToken(t)
                        || parseUnitToken(t) != nil
                        || isPureNoiseFlagSymbol(t)
                }

                if dyFromPrev <= 0.14,
                   row.boxes.allSatisfy({ $0.box.minX >= refBoundary - 0.08 || isRefOrStackedBox($0) }),
                   isStackedReferenceContinuationRow(rowText) {
                    var lastParsed = collected[collected.count - 1]
                    if lastParsed.item.unit.isEmpty {
                        for box in row.boxes {
                            for part in splitMergedTableCell(box.normalized) {
                                if let unit = parseUnitToken(part) {
                                    lastParsed.item.unit = unit
                                    break
                                }
                            }
                            if !lastParsed.item.unit.isEmpty { break }
                        }
                    }
                    if let normalRange = normalRefRangeFromTieredLine(rowText) {
                        lastParsed.item.referenceText = normalRange
                        lastParsed.item.recalculateFlag()
                    }
                    collected[collected.count - 1] = lastParsed
                    continue
                }

                let leftBoxes = row.boxes.filter { $0.box.maxX < resultBoundary + 0.02 && !isRefOrStackedBox($0) }
                let rightOrMid = row.boxes.filter { $0.box.maxX >= resultBoundary + 0.02 || isRefOrStackedBox($0) }
                let rightBoxes = rightOrMid.filter { $0.box.minX >= refBoundary - 0.08 || isRefOrStackedBox($0) }
                let midBoxes = rightOrMid.filter { $0.box.minX < refBoundary - 0.08 && !isRefOrStackedBox($0) }
                let rightText = rightBoxes.map(\.normalized).joined(separator: " ")
                let rightIsSafeContinuation = rightBoxes.isEmpty || isStackedReferenceContinuationRow(rightText)

                if dyFromPrev <= 0.08,
                   midBoxes.isEmpty,
                   !leftBoxes.isEmpty,
                   rightIsSafeContinuation {
                    let leftSub = leftBoxes.map(\.normalized).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                    let isSubtitle = countCJKCharacters(in: leftSub) == 0
                        && leftSub.count >= 2 && leftSub.count <= 36
                        && leftSub.range(of: #"^\d"#, options: .regularExpression) == nil
                        && leftSub.range(of: #"[A-Za-z]{2,}"#, options: .regularExpression) != nil
                        && !isResultValueToken(leftSub)
                        && !isReferenceRangeToken(leftSub)
                        && parseUnitToken(leftSub) == nil
                    if isSubtitle {
                        var lastParsed = collected[collected.count - 1]
                        if lastParsed.item.code.isEmpty {
                            let resolvedCode = LabIndicatorCatalog.canonicalCode(code: leftSub, name: lastParsed.item.name)
                            lastParsed.item.code = resolvedCode.isEmpty ? leftSub : resolvedCode
                            lastParsed.item.canonicalCode = LabIndicatorCatalog.canonicalCode(code: lastParsed.item.code, name: lastParsed.item.name)
                        }
                        if lastParsed.item.unit.isEmpty {
                            for box in rightBoxes {
                                for part in splitMergedTableCell(box.normalized) {
                                    if let unit = parseUnitToken(part) {
                                        lastParsed.item.unit = unit
                                        break
                                    }
                                }
                                if !lastParsed.item.unit.isEmpty { break }
                            }
                        }
                        if !rightBoxes.isEmpty, let normalRange = normalRefRangeFromTieredLine(rightText) {
                            lastParsed.item.referenceText = normalRange
                            lastParsed.item.recalculateFlag()
                        }
                        collected[collected.count - 1] = lastParsed
                        continue
                    }
                }
            }

            if let parsed = parseSingleLabRow(row, columns: columns, activeSection: &currentSection) {
                // 若前面已连续解析出带序号表格行（如 1-1...5-4），过滤表格下方空隙后的手写便签残留行
                let indexedCount = collected.lazy.filter { !$0.item.indexPrefix.isEmpty }.count
                let droppedBelowTable = lastItemRowY.map { $0 - row.midY >= 0.04 } ?? false
                if indexedCount >= 8 && droppedBelowTable && parsed.item.indexPrefix.isEmpty
                    && parsed.item.referenceText.isEmpty && parsed.item.unit.isEmpty {
                    continue
                }
                let prefixPart = parsed.item.indexPrefix.isEmpty ? "" : "\(parsed.item.indexPrefix)|"
                let dedupKey = "\(prefixPart)\(parsed.item.code.lowercased())|\(parsed.item.name)|\(parsed.item.valueText)"
                if seenKeys.insert(dedupKey).inserted {
                    collected.append(parsed)
                    lastItemRowY = row.midY
                    if let rx = parsed.resultMidX, (parsed.unitMidX != nil || parsed.refMidX != nil) {
                        resultXSamples.append(rx)
                    }
                    if let ux = parsed.unitMidX { unitXSamples.append(ux) }
                    if let rfx = parsed.refMidX { refXSamples.append(rfx) }
                }
            }
        }
        return (collected, headerColumns, resultXSamples, unitXSamples, refXSamples)
    }

    private static func canonicalHeaderCompact(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "(", with: "")
            .replacingOccurrences(of: ")", with: "")
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: "檢", with: "检")
            .replacingOccurrences(of: "検", with: "检")
            .replacingOccurrences(of: "測", with: "测")
            .replacingOccurrences(of: "項", with: "项")
            .replacingOccurrences(of: "結", with: "结")
            .replacingOccurrences(of: "參", with: "参")
            .replacingOccurrences(of: "範", with: "范")
            .replacingOccurrences(of: "圍", with: "围")
            .replacingOccurrences(of: "單", with: "单")
            .replacingOccurrences(of: "檢", with: "检")
    }

    private static func isTableHeaderRow(_ text: String) -> Bool {
        let compat = text.precomposedStringWithCompatibilityMapping
        if compat.contains(":") { return false }
        if compat.contains("判读指南") || compat.contains("甲状腺机能减退") || compat.contains("甲状腺机能亢进") {
            return false
        }
        let markers = [
            "检验项目", "项目名称", "检测项目", "检查项目", "项目中文名", "中文参数名", "参数", "项目",
            "测定结果", "检测结果", "结果值", "结果", "结呆", "单位", "单住", "参考范围", "参考值", "参考区间", "参考", "参专", "结论"
        ]
        let hits = markers.filter { compat.contains($0) }.count
        let hasValueOrRef = compat.contains("结果") || compat.contains("结呆") || compat.contains("测定值")
            || compat.contains("参考") || compat.contains("参专") || compat.contains("单位") || compat.contains("单住")
        return hits >= 2 && hasValueOrRef
    }

    private static func isStandaloneLabHeaderRow(_ text: String) -> Bool {
        let compat = text.precomposedStringWithCompatibilityMapping
        if compat.contains(":") { return false }
        let compact = canonicalHeaderCompact(compat)
        guard compact.count <= 24 else { return false }
        let exactHeaders: Set<String> = [
            "检测结果", "检验结果", "检测项目", "检验项目", "检查项目", "项目名称",
            "检测项目中英文", "检验项目中英文", "项目中英文", "中英文"
        ]
        if exactHeaders.contains(compact) {
            return true
        }
        return compact.hasPrefix("检测项目") || compact.hasPrefix("检验项目")
    }

    private static func isStackedReferenceContinuationRow(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.containsAnyDigit else { return false }
        let tierPrefixes = ["正常偏低:", "正常偏高:", "正常范围:", "正常值:", "正常:", "偏低:", "偏高:", "低:", "高:", "基础值", "参考值:", "参考区间:", "参考:"]
        if tierPrefixes.contains(where: { trimmed.contains($0) }) {
            return true
        }
        if trimmed.range(of: #"^(?:正常偏低|正常偏高|正常范围|正常值|正常|偏低|偏高|低|高|基础值|参考值|参考区间|参考)\s*[:：]?\s*(?:[<>≤≥]=?)?\s*-?\d"#, options: .regularExpression) != nil {
            return true
        }
        guard countCJKCharacters(in: trimmed) == 0 else { return false }
        let parts = splitMergedTableCell(trimmed)
        return !parts.isEmpty && parts.allSatisfy { part in
            isReferenceRangeToken(part) || parseUnitToken(part) != nil || isPureNoiseFlagSymbol(part)
        }
    }

    private static func normalRefRangeFromTieredLine(_ text: String) -> String? {
        let compact = text
            .replacingOccurrences(of: #"\s*:\s*"#, with: ":", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=\d)\s*([-~～—–−－])\s*(?=-?\d)"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let matchRegex = try? NSRegularExpression(
            pattern: #"(?:^|\s)(?:正常范围|正常值|正常|参考区间|参考值|参考)\s*[:：]?\s*((?:[<>≤≥]=?)?-?\d[^\s]*)"#
        )
        let looseColonlessRegex = try? NSRegularExpression(
            pattern: #"^(?:正常|正常值|正常范围|参考|参考值|参考区间)\s+((?:[<>≤≥]=?)?-?\d[^\s]*)"#
        )
        let matchedVal: String? = {
            if let regex = matchRegex,
               let match = regex.firstMatch(in: compact, range: NSRange(compact.startIndex..., in: compact)),
               let valRange = Range(match.range(at: 1), in: compact) {
                return String(compact[valRange])
            }
            if let regex = looseColonlessRegex,
               let match = regex.firstMatch(in: compact, range: NSRange(compact.startIndex..., in: compact)),
               let valRange = Range(match.range(at: 1), in: compact) {
                return String(compact[valRange])
            }
            return nil
        }()
        guard let rawVal = matchedVal else {
            return nil
        }
        let parts = splitMergedTableCell(rawVal)
        for part in parts where isReferenceRangeToken(part) {
            let normalized = normalizeReferenceString(part)
            let parsed = LabIndicatorItem.parseReferenceRange(normalized)
            if parsed.min != nil || parsed.max != nil {
                return normalized
            }
        }
        return nil
    }

    private static func isPureTableHeaderName(_ name: String) -> Bool {
        let compact = canonicalHeaderCompact(name)
        let blockedContains = [
            "检测项目", "检验项目", "检查项目", "项目名称", "项目中文名", "中文参数名",
            "中英文", "甲功三项判读指南", "判读指南", "诊断指南", "参考指南",
            "甲状腺机能减退", "甲状腺机能亢进"
        ]
        if blockedContains.contains(where: { compact.contains($0) }) {
            return true
        }
        if (compact.contains("检测") || compact.contains("检验")) && compact.contains("项目") {
            return true
        }
        let blockedExact: Set<String> = ["项目", "参数", "参数指标", "物种", "物种项目", "结果值", "参考范围", "低正常高", "阴性阳性", "犬", "猫", "正常", "正常偏低", "正常偏高", "偏低", "偏高", "低", "高"]
        return blockedExact.contains(compact)
    }

    private static func detectTableColumns(in row: VisualRow) -> TableColumns {
        var cols = TableColumns()
        for box in row.boxes {
            let parts = box.normalized.split(separator: " ").map(String.init)
            let tokenPositions: [(text: String, midX: CGFloat)]
            if parts.count >= 2 {
                func visualWeight(_ s: String) -> CGFloat {
                    let cjk = CGFloat(countCJKCharacters(in: s))
                    let other = CGFloat(Swift.max(0, s.count - Int(cjk)))
                    return Swift.max(1.0, cjk * 2.0 + other)
                }
                let weights = parts.map(visualWeight)
                let totalWeight = Swift.max(1.0, weights.reduce(0, +) + CGFloat(parts.count - 1) * 0.8)
                var cursorWeight: CGFloat = 0
                var computed: [(String, CGFloat)] = []
                for (idx, part) in parts.enumerated() {
                    let w = weights[idx]
                    let centerFraction = (cursorWeight + w * 0.5) / totalWeight
                    computed.append((part, box.box.minX + box.box.width * centerFraction))
                    cursorWeight += w + 0.8
                }
                tokenPositions = computed
            } else {
                tokenPositions = [(box.normalized, box.midX)]
            }

            for (t, midX) in tokenPositions {
                if (t.contains("结果") || t.contains("结呆") || t.contains("测定值")) && cols.resultX == nil {
                    cols.resultX = midX
                } else if (t.contains("单位") || t.contains("单住")) && cols.unitX == nil {
                    cols.unitX = midX
                } else if (t.contains("参考") || t.contains("参专")) && cols.refX == nil {
                    cols.refX = midX
                } else if (t.contains("结论") || t.contains("提示") || t.contains("标志")) && cols.conclusionX == nil {
                    cols.conclusionX = midX
                }
            }
        }
        return cols
    }

    private static func isChartAxisTickRow(_ row: VisualRow) -> Bool {
        let tokens = row.boxes.flatMap { $0.normalized.split(separator: " ").map(String.init) }
        guard tokens.count >= 3 else { return false }
        let strippedUnit = (tokens.last?.lowercased() == "fl" || tokens.last == "%") ? Array(tokens.dropLast()) : tokens
        guard strippedUnit.count >= 3 else { return false }
        // 只要整行全由 ≥3 个纯整数刻度组成（如 "0 200 400 600 799"、"0 10 20 30 fL"），即直接判定为曲线图坐标轴
        return strippedUnit.allSatisfy { Int($0) != nil }
    }

    private static func looksLikeLabRow(_ text: String) -> Bool {
        guard text.count <= 120,
              !text.contains("结果说明"),
              !text.contains("临床意义"),
              !text.contains("换算单位"),
              !text.contains("单位换算"),
              !text.contains("判读指南") else {
            return false
        }
        let hasParenCode = text.range(of: #"[\(（][A-Za-z0-9#%+/.-]{1,18}[\)）]"#, options: .regularExpression) != nil
        let hasRange = text.range(of: #"(?:-?\d+(?:[.,]\d+)?\s*[-~～—–−－]\s*-?\d+(?:[.,]\d+)?|[<>≤≥]=?\s*-?\d+(?:[.,]\d+)?)"#, options: .regularExpression) != nil
        let hasUnit = text.range(of: #"(?:mg/L|g/L|g/dL|mg/dL|μg/dL|ug/dL|pg/dL|wg/dL|vg/dL|10\^?(?:\d+|C|g|q)/L|10[⁰¹²³⁴⁵⁶⁷⁸⁹]+/L|fL|pg|IU/L|U/L|mmol/L|umol/L|μmol/L|nmol/L|pmol/L|mOsm/L|mmHg|mEq/L|%|个/(?:HPF|LPF|HP|LP|ug|μg|uL|μL|mL)|(?<=\d)个(?=\s|$))"#, options: [.regularExpression, .caseInsensitive]) != nil
        let hasNameLetterOrCJK = countCJKCharacters(in: text) > 0 || text.range(of: #"[A-Za-z]"#, options: .regularExpression) != nil
        let hasDecimalOrTildeRange = text.range(of: #"-?\d+(?:[.,]\d+)?\s*(?:[~～]\s*-?\d+(?:[.,]\d+)?|-\s*-?\d+[.,]\d+)|-?\d+[.,]\d+\s*-\s*-?\d+(?:[.,]\d+)?"#, options: .regularExpression) != nil
        let hasValBefore = text.range(of: #"(?:^|\s)-?\d+[.,]\d+[↑↓]?(?=\s)|(?:^|\s)-?\d+[↑↓](?=\s)"#, options: .regularExpression) != nil
        let hasValAndRange = hasNameLetterOrCJK && hasDecimalOrTildeRange && hasValBefore
        if (hasParenCode && (hasRange || hasUnit)) || (hasRange && hasUnit) || hasValAndRange {
            return true
        }
        // 兼容无括号且无同行参考区间、但明确包含「已知指标 + 数值 + 单位」的单行（如 "犬皮质醇 5.347 μg/dL" / "Canine 7T4 4.552 μg/dL"）
        if hasUnit && text.range(of: #"\d+(?:[.,]\d+)?"#, options: .regularExpression) != nil && !text.contains(":") {
            let parts = splitMergedTableCell(text)
            let namePrefix = parts
                .prefix(while: { !isResultValueToken($0) && parseUnitToken($0) == nil && !isReferenceRangeToken($0) })
                .joined(separator: " ")
            if !namePrefix.isEmpty {
                let canon = LabIndicatorCatalog.canonicalCode(code: "", name: namePrefix)
                if LabIndicatorCatalog.isKnownCanonicalCode(canon) {
                    return true
                }
            }
        }
        return false
    }

    private static func parseSingleLabRow(
        _ row: VisualRow,
        columns: TableColumns,
        activeSection: inout String
    ) -> ParsedRowWithPositions? {
        // 排除表头残留、页脚元数据与长句解释
        let joined = row.joinedText
        let ignoredMarkers = [
            "编号:", "样本编号:", "宠物名:", "宠物姓名:", "样本类型:", "检测时间:", "报告时间:",
            "检验时间:", "测试时间:", "打印日期:", "采样时间:", "检测日期:", "检验医生:", "审核医生:",
            "检验医师:", "审核医师:", "地址:", "电话:", "备注:", "注释:", "结果说明", "临床意义"
        ]
        if joined.count > 150 || ignoredMarkers.contains(where: { joined.contains($0) }) {
            return nil
        }
        // 中文分组小标题（如 "肝功能"、"肾功能" 或带序号分组 "1.寄生虫卵"、"3.病原微生物"），更新 section 后返回 nil
        let trimmedJoined = joined.trimmingCharacters(in: .whitespacesAndNewlines)
        if row.boxes.count <= 2 && !isPureTableHeaderName(trimmedJoined) {
            if !joined.containsAnyDigit {
                if trimmedJoined.count >= 2 && trimmedJoined.count <= 14
                    && countCJKCharacters(in: trimmedJoined) >= 2
                    && !trimmedJoined.hasSuffix(":") {
                    activeSection = trimmedJoined
                }
                return nil
            } else if let secRegex = try? NSRegularExpression(pattern: #"^\d{1,2}\s*[\.\、]\s*([\u4e00-\u9fff]{2,12})$"#),
                      let m = secRegex.firstMatch(in: trimmedJoined, range: NSRange(trimmedJoined.startIndex..., in: trimmedJoined)),
                      let r = Range(m.range(at: 1), in: trimmedJoined) {
                activeSection = String(trimmedJoined[r])
                return nil
            }
        }

        // 将行内每个框拆分出干净 token（保留 box 的 midX、矩形坐标与置信度用于列判定和低置信度重识）
        var rawTokens: [(text: String, midX: CGFloat, box: CGRect, confidence: Float)] = []
        for box in row.boxes {
            let clean = box.normalized.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            let subParts = splitMergedTableCell(clean)
            if subParts.count == 1 {
                rawTokens.append((subParts[0], box.midX, box.box, box.confidence))
            } else {
                let step = box.box.width / CGFloat(subParts.count)
                for (i, part) in subParts.enumerated() {
                    let subMinX = box.box.minX + step * CGFloat(i)
                    let subRect = CGRect(x: subMinX, y: box.box.minY, width: step, height: box.box.height)
                    rawTokens.append((part, subRect.midX, subRect, box.confidence))
                }
            }
        }
        let coalesced = coalesceRowTokens(rawTokens.map { ($0.text, $0.midX) }, refX: columns.refX)
        // 为合并后 token 匹配最近原框（用于低置信度数值二次放大重识）
        let tokens: [(text: String, midX: CGFloat, box: CGRect?, confidence: Float)] = coalesced.map { item in
            if let matched = rawTokens.min(by: { abs($0.midX - item.midX) < abs($1.midX - item.midX) }),
               abs(matched.midX - item.midX) <= 0.08 {
                return (item.text, item.midX, matched.box, matched.confidence)
            }
            return (item.text, item.midX, nil, 1.0)
        }
        guard tokens.count >= 2 else { return nil }

        // 1. 提取参考范围 token（从右往左找最匹配的区间，避免把项目序号 "1-2" 误当成参考范围）
        let refTokenCount = tokens.filter { isReferenceRangeToken($0.text) }.count
        if refTokenCount >= 3 {
            return nil
        }
        var refIndex: Int? = nil
        var refText = ""
        for idx in stride(from: tokens.count - 1, through: 1, by: -1) {
            let candidate = tokens[idx].text
            if isReferenceRangeToken(candidate) {
                refIndex = idx
                var normRef = normalizeReferenceString(candidate)
                let cleanNormalPrefixes = ["正常范围:", "正常值:", "正常:", "参考区间:", "参考值:", "参考:"]
                for prefix in cleanNormalPrefixes where normRef.hasPrefix(prefix) {
                    normRef = String(normRef.dropFirst(prefix.count))
                    break
                }
                refText = normRef
                break
            }
        }

        // 2. 提取单位 token（支持在结果右侧或参考范围右侧，如血气报告 "结果 | 参考范围 | 单位"）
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
            for idx in (refIdx + 1)..<tokens.count {
                let candidate = tokens[idx].text
                let allowSinglePercent = candidate == "%" && tokens[idx].midX < 0.85 && (columns.unitAfterRef || columns.unitX == nil)
                if (candidate.count >= 2 || allowSinglePercent), let repairedUnit = parseUnitToken(candidate) {
                    unitIndex = idx
                    unitText = repairedUnit
                    break
                }
            }
        }

        // 3. 提取结果值 token（位于名称之后、单位/参考范围之前的数值或定性结果）
        var valueIndex: Int? = nil
        var valueText = ""
        var inlineArrowHint = ""

        let valueUpperBound = (!columns.unitAfterRef && unitIndex != nil)
            ? Swift.min(searchUpperBound, unitIndex!)
            : searchUpperBound
        var valueCandidates: [(index: Int, text: String, arrowHint: String, dist: CGFloat)] = []
        let rightGraphCutoff = Swift.max(columns.refX ?? 0.72, 0.78)
        for idx in 1..<valueUpperBound {
            if idx == unitIndex { continue }
            let t = tokens[idx].text
            // 跳过最右侧条形图格内被误识为 "0"/"1" 的噪声字符
            if refIndex == nil && tokens[idx].midX > rightGraphCutoff && (t == "0" || t == "1") {
                continue
            }
            if let resultX = columns.resultX, tokens[idx].midX - resultX > 0.28 && tokens[idx].midX > rightGraphCutoff {
                continue
            }
            if isResultValueToken(t) {
                let norm = normalizeResultValueAndHint(t)
                let dist = columns.resultX.map { abs(tokens[idx].midX - $0) } ?? CGFloat(valueUpperBound - idx)
                valueCandidates.append((idx, norm.value, norm.arrowHint, dist))
            }
        }
        if let bestVal = valueCandidates.min(by: { $0.dist < $1.dist }) {
            valueIndex = bestVal.index
            valueText = bestVal.text
            inlineArrowHint = bestVal.arrowHint
        }

        // 如果还是没结果且也没参考范围，大概率不是指标行
        guard valueIndex != nil || refIndex != nil else { return nil }

        // 4. 提取指标名称与代号（剥离夹在名称与结果列之间的独立 H/L/↑/↓ 异常标志列）
        let leftBoundary = [valueIndex, unitIndex, refIndex].compactMap { $0 }.min() ?? tokens.count
        var nameTokens = Array(tokens[0..<leftBoundary].map(\.text))
        var explicitFlagHints: [String] = []
        if !inlineArrowHint.isEmpty {
            explicitFlagHints.append(inlineArrowHint)
        }

        while let first = nameTokens.first, isPureNoiseFlagSymbol(first) {
            nameTokens.removeFirst()
        }
        while let last = nameTokens.last, (isStandaloneFlagToken(last) || isPureNoiseFlagSymbol(last)) {
            if isStandaloneFlagToken(last) {
                explicitFlagHints.append(last)
            }
            nameTokens.removeLast()
        }
        while nameTokens.count >= 2, let last = nameTokens.last {
            if isStandaloneFlagToken(last) || isPureNoiseFlagSymbol(last) {
                if isStandaloneFlagToken(last) {
                    explicitFlagHints.append(last)
                }
                nameTokens.removeLast()
                continue
            }
            let normLast = normalizeResultToken(last)
            let isDupValue = !valueText.isEmpty && normLast == valueText
            let isTrailingDecimal = normLast.range(of: #"^-?\d+\.\d+$"#, options: .regularExpression) != nil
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
        if combinedName.hasPrefix("图") && combinedName.contains(":") { return nil }

        let rawNameParts = parseItemNameAndCode(from: nameTokens)
        let repaired = repairIndicatorCodeAndName(code: rawNameParts.code, name: rawNameParts.name, unit: unitText)
        let nameParts = (indexPrefix: rawNameParts.indexPrefix, code: repaired.code, name: repaired.name)
        guard !nameParts.name.isEmpty || !nameParts.code.isEmpty else { return nil }
        // 合法的检验指标名称/代号必须包含至少一个汉字或英文字母，排除纯数字（如 "200"）、残留结果（"32↓"）或键盘字符（"4$ 5"）
        let titleCheckText = "\(nameParts.name) \(nameParts.code)"
        let hasValidTitleChar = titleCheckText.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
                || (0x0041...0x005A).contains(scalar.value)
                || (0x0061...0x007A).contains(scalar.value)
        }
        guard hasValidTitleChar else { return nil }
        if nameParts.code.isEmpty && isResultValueToken(nameParts.name) {
            return nil
        }
        if isPureTableHeaderName(nameParts.name)
            || isPureTableHeaderName(combinedName)
            || isPureTableHeaderName(nameParts.code)
            || (nameParts.code.isEmpty && nameParts.name.count <= 8 && nameParts.name.hasSuffix("项目")) {
            return nil
        }
        let resolvedCanon = LabIndicatorCatalog.canonicalCode(code: nameParts.code, name: nameParts.name).uppercased()
        if unitText.caseInsensitiveCompare("ng/dl") == .orderedSame
            && (resolvedCanon == "CORTISOL" || resolvedCanon == "TT4" || resolvedCanon == "T4") {
            unitText = "μg/dL"
        }

        // 更新分组（如 "1.白细胞数(WBC)" -> "白细胞"；"2.红细胞数(RBC)" -> "红细胞"）
        if let topSection = inferMajorSection(from: nameParts.indexPrefix, name: nameParts.name) {
            activeSection = topSection
        }

        // 5. 提取尾部的结论 / 异常标记（例如 "轻度炎症"；过滤右侧条形图噪声及重复单位）
        var conclusionParts: [String] = []
        let rightStart = Swift.max((refIndex ?? -1) + 1, (valueIndex ?? 0) + 1)
        if rightStart < tokens.count {
            for idx in rightStart..<tokens.count {
                if idx == unitIndex || idx == refIndex || idx == valueIndex { continue }
                let t = tokens[idx].text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty, !isPureNoiseFlagSymbol(t) else { continue }
                if parseUnitToken(t) != nil { continue }
                if tokens[idx].midX > rightGraphCutoff && isRightBarNoiseToken(t) { continue }
                if isStandaloneFlagToken(t) {
                    explicitFlagHints.append(t)
                    continue
                }
                conclusionParts.append(t)
            }
        }
        let conclusionText = conclusionParts.joined(separator: " ")

        let parsedRange = LabIndicatorItem.parseReferenceRange(refText)
        let parsedNumeric = LabIndicatorItem.parseNumericValue(valueText)
        let combinedHint = (conclusionParts + explicitFlagHints).joined(separator: " ")
        let evaluatedFlag = LabIndicatorItem.evaluateFlag(
            numericValue: parsedNumeric,
            valueText: valueText,
            refMin: parsedRange.min,
            refMax: parsedRange.max,
            hintText: combinedHint
        )

        let item = LabIndicatorItem(
            indexPrefix: nameParts.indexPrefix,
            code: nameParts.code,
            name: nameParts.name,
            sectionName: activeSection,
            valueText: valueText,
            numericValue: parsedNumeric,
            unit: unitText,
            referenceText: refText,
            refMin: parsedRange.min,
            refMax: parsedRange.max,
            flag: evaluatedFlag,
            conclusion: conclusionText
        )
        let nameMaxX = tokens[0..<leftBoundary].compactMap { $0.box?.maxX }.max()
            ?? row.boxes.first?.box.maxX
            ?? 0.22
        let refMinX = refIndex.flatMap { tokens[$0].box?.minX }
            ?? refIndex.map { tokens[$0].midX - 0.04 }
        return ParsedRowWithPositions(
            item: item,
            resultMidX: valueIndex.map { tokens[$0].midX },
            unitMidX: unitIndex.map { tokens[$0].midX },
            refMidX: refIndex.map { tokens[$0].midX },
            valueBox: valueIndex.flatMap { tokens[$0].box },
            valueConfidence: valueIndex.map { tokens[$0].confidence } ?? 1.0,
            rowMidY: row.midY,
            nameMaxX: nameMaxX,
            refMinX: refMinX
        )
    }

    private static func repairIndicatorCodeAndName(code: String, name: String, unit: String) -> (code: String, name: String) {
        var fixedCode = code
        var fixedName = name
        let upperCode = code.uppercased()

        let directCodeMap: [String: String] = [
            "WEC": "WBC",
            "NEUN": "Neu#",
            "NEU8": "Neu#",
            "NEU3": "Neu#",
            "NEUI": "Neu#",
            "NETS": "NST#",
            "NST約": "NST#",
            "NST约": "NST#",
            "NST8": "NST#",
            "NST3": "NST#",
            "NSTI": "NST#",
            "NSTN": "NST#",
            "NSG8": "NSG#",
            "NSG3": "NSG#",
            "NSGI": "NSG#",
            "NSGN": "NSG#",
            "NSHI": "NSH#",
            "NSH1": "NSH#",
            "NSH8": "NSH#",
            "NSH3": "NSH#",
            "NSHN": "NSH#",
            "LYMN": "Lym#",
            "LYM8": "Lym#",
            "LYMI": "Lym#",
            "SLYMN": "SLYM#",
            "SLYM8": "SLYM#",
            "SLYMI": "SLYM#",
            "LLYM8": "LLYM#",
            "LLYMN": "LLYM#",
            "MONN": "Mon#",
            "MON8": "Mon#",
            "MONI": "Mon#",
            "EOSF": "Eos#",
            "EOS8": "Eos#",
            "EOSI": "Eos#",
            "EOSN": "Eos#",
            "BAS素": "Bas#",
            "BAS8": "Bas#",
            "BASI": "Bas#",
            "BASN": "Bas#",
            "AWBC8": "AWBC#",
            "AWBCI": "AWBC#",
            "AWBCN": "AWBC#"
        ]
        if let mapped = directCodeMap[upperCode] {
            fixedCode = mapped
        } else if upperCode == "MORE" && (unit == "10^9/L" || fixedName.contains("单核")) {
            fixedCode = "Mon#"
        } else if fixedName.contains("嗜碱") && (upperCode == "BAS" || fixedName.contains("Bas素")) {
            fixedCode = "Bas#"
            fixedName = fixedName.replacingOccurrences(of: "Bas素", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        } else if (fixedCode.isEmpty || fixedCode == "#") && (fixedName.contains("淋巴") || fixedName.contains("巴维")) && (unit == "10^9/L" || fixedName.contains("数目")) {
            fixedCode = "Lym#"
            fixedName = fixedName.replacingOccurrences(of: "#", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let garbledMarkers = [
            "维美", "数苷", "乾网", "抛数", "细施", "数甘", "嗜酸桂", "#巴", "数自", "维胞", "博性",
            "物煎", "绝债", "软粒", "网胞", "技粒", "經飽", "中輕", "中佳", "小沟巴", "中性多分"
        ]
        if garbledMarkers.contains(where: { fixedName.contains($0) }) {
            let standardNames: [String: String] = [
                "WBC": "白细胞数目",
                "NEU#": "中性粒细胞绝对值",
                "NST#": "中性杆状核粒细胞绝对值",
                "NSG#": "中性分叶核粒细胞绝对值",
                "NSH#": "中性多分叶核粒细胞绝对值",
                "LYM#": "淋巴细胞绝对值",
                "SLYM#": "小淋巴细胞绝对值",
                "LLYM#": "大淋巴细胞绝对值",
                "MON#": "单核细胞绝对值",
                "EOS#": "嗜酸性粒细胞绝对值",
                "BAS#": "嗜碱性粒细胞绝对值",
                "AWBC#": "未典型白细胞绝对值",
                "EOS%": "嗜酸性粒细胞百分比"
            ]
            if let std = standardNames[fixedCode.uppercased()] {
                fixedName = std
            }
        }

        // 若中文项目名与英文代号在词典中明显指向不同指标，以紧邻数值列的中文名为准纠偏；若中文被严重错识（未命中任何词典别名且含误识词，如 "酸风皮"/"宠主姓务"/"借计"）而代号明确可靠，则按词典恢复标准中文名
        fixedName = fixedName
            .replacingOccurrences(of: "（借计）", with: "(估计)")
            .replacingOccurrences(of: "(借计)", with: "(估计)")
            .replacingOccurrences(of: "借计", with: "估计")

        if !fixedName.isEmpty && !fixedCode.isEmpty {
            let nameCanon = LabIndicatorCatalog.canonicalCode(code: "", name: fixedName)
            let codeCanon = LabIndicatorCatalog.canonicalCode(code: fixedCode, name: "")
            let nameKnown = LabIndicatorCatalog.isKnownCanonicalCode(nameCanon)
            let codeKnown = LabIndicatorCatalog.isKnownCanonicalCode(codeCanon)
            if nameKnown && codeKnown && nameCanon.caseInsensitiveCompare(codeCanon) != .orderedSame {
                let genericBroadNameMatch = (nameCanon.uppercased() == "WBC" || nameCanon.uppercased() == "RBC")
                    && countCJKCharacters(in: fixedName) >= 5
                if genericBroadNameMatch {
                    fixedCode = LabIndicatorCatalog.preferredDisplayCode(forCanonical: codeCanon)
                    if let stdChinese = LabIndicatorCatalog.preferredChineseName(forCanonical: codeCanon) {
                        fixedName = stdChinese
                    }
                } else {
                    fixedCode = LabIndicatorCatalog.preferredDisplayCode(forCanonical: nameCanon)
                }
            } else if nameKnown && !codeKnown && fixedCode.count <= 2 {
                fixedCode = LabIndicatorCatalog.preferredDisplayCode(forCanonical: nameCanon)
            } else if codeKnown {
                fixedCode = LabIndicatorCatalog.preferredDisplayCode(forCanonical: codeCanon)
                let upperCanon = codeCanon.uppercased()
                let isStrictCBCCode = upperCanon.hasSuffix("#") || upperCanon.hasSuffix("%")
                    || upperCanon.hasSuffix("/WBC") || upperCanon.hasSuffix("/NEU") || upperCanon.hasSuffix("/EPLT")
                    || ["WBC", "RBC", "HGB", "HCT", "MCV", "MCH", "MCHC", "RDW-SD", "RDW-CV", "EPLT", "PLT", "PCT", "MPV", "PDW"].contains(upperCanon)
                let looksGarbled = !nameKnown && (
                    countCJKCharacters(in: fixedName) < 2
                    || garbledMarkers.contains(where: { fixedName.contains($0) })
                    || fixedName.range(of: #"[輕經飽約素纖網乾拋裡細數檢測項]"#, options: .regularExpression) != nil
                    || isStrictCBCCode
                )
                if looksGarbled,
                   let stdChinese = LabIndicatorCatalog.preferredChineseName(forCanonical: codeCanon) {
                    fixedName = stdChinese
                }
            }
        } else if !fixedCode.isEmpty {
            let codeCanon = LabIndicatorCatalog.canonicalCode(code: fixedCode, name: "")
            if LabIndicatorCatalog.isKnownCanonicalCode(codeCanon) {
                fixedCode = LabIndicatorCatalog.preferredDisplayCode(forCanonical: codeCanon)
                if fixedName.isEmpty,
                   let stdChinese = LabIndicatorCatalog.preferredChineseName(forCanonical: codeCanon) {
                    fixedName = stdChinese
                }
            }
        } else if !fixedName.isEmpty {
            let nameCanon = LabIndicatorCatalog.canonicalCode(code: "", name: fixedName)
            if LabIndicatorCatalog.isKnownCanonicalCode(nameCanon) {
                fixedCode = LabIndicatorCatalog.preferredDisplayCode(forCanonical: nameCanon)
                if countCJKCharacters(in: fixedName) == 0,
                   let stdChinese = LabIndicatorCatalog.preferredChineseName(forCanonical: nameCanon) {
                    fixedName = stdChinese
                }
            }
        }

        return (fixedCode, fixedName)
    }

    /// 合并同一行内被 Vision 框拆开的参考区间（如 "6.00" "-" "17.00"、"6.00" "·" "17.00" 或短横丢失的 "6.00" "17.00"）、"基础值"+"1-6"、数字+箭头、比较符+数字及拆散单位
    private static func coalesceRowTokens(
        _ input: [(text: String, midX: CGFloat)],
        refX: CGFloat? = nil
    ) -> [(text: String, midX: CGFloat)] {
        guard input.count >= 2 else { return input }
        var result: [(text: String, midX: CGFloat)] = []
        var i = 0
        let rangeSeps: Set<String> = ["-", "~", "～", "—", "–", "−", "－", "·", "•", "・", "‧"]
        let comparators: Set<String> = ["<", "<=", ">", ">=", "≤", "≥"]
        let refPrefixes: Set<String> = [
            "基础值", "基础值:", "正常值", "正常值:", "参考值", "参考值:", "参考区间", "参考区间:",
            "正常范围", "正常范围:", "正常:", "正常偏低:", "正常偏高:", "偏低:", "偏高:", "低:", "高:", "参考:"
        ]

        func isSimpleNumber(_ s: String) -> Bool {
            s.range(of: #"^-?\d+(?:\.\d+)?$"#, options: .regularExpression) != nil
        }

        func normalizedRangeNumber(_ s: String) -> String? {
            guard s.range(of: #"^-?\d+(?:[.,]\d+)?$"#, options: .regularExpression) != nil else {
                return nil
            }
            return s.replacingOccurrences(of: ",", with: ".")
        }

        while i < input.count {
            let cur = input[i]

            // 1. "6.00" + "-"/"·" + "17.00" 或 "-5.0" + "~" + "0.0" 或 "7.350" + "~" + "7,450"
            if i + 2 < input.count,
               let lowText = normalizedRangeNumber(cur.text),
               rangeSeps.contains(input[i + 1].text),
               let highText = normalizedRangeNumber(input[i + 2].text) {
                let sep = (lowText.hasPrefix("-") || highText.hasPrefix("-")) ? "~" : "-"
                let mid = (cur.midX + input[i + 2].midX) * 0.5
                result.append(("\(lowText)\(sep)\(highText)", mid))
                i += 3
                continue
            }

            // 2. "6.00-" / "6.00·" + "17.00"
            if i + 1 < input.count,
               cur.text.range(of: #"^-?\d+(?:[.,]\d+)?[-~～—–−－·•・‧]$"#, options: .regularExpression) != nil,
               let highText = normalizedRangeNumber(input[i + 1].text) {
                let base = String(cur.text.dropLast()).replacingOccurrences(of: ",", with: ".")
                let sep = (base.hasPrefix("-") || highText.hasPrefix("-")) ? "~" : "-"
                let mid = (cur.midX + input[i + 1].midX) * 0.5
                result.append(("\(base)\(sep)\(highText)", mid))
                i += 2
                continue
            }

            // 3. "6.00" + "·17.00"
            if i + 1 < input.count,
               let lowText = normalizedRangeNumber(cur.text),
               input[i + 1].text.range(of: #"^[·•・‧~～—–−－]-?\d+(?:[.,]\d+)?$"#, options: .regularExpression) != nil {
                let upper = String(input[i + 1].text.dropFirst()).replacingOccurrences(of: ",", with: ".")
                let sep = (lowText.hasPrefix("-") || upper.hasPrefix("-")) ? "~" : "-"
                let mid = (cur.midX + input[i + 1].midX) * 0.5
                result.append(("\(lowText)\(sep)\(upper)", mid))
                i += 2
                continue
            }

            // 4. "基础值" + "1-6"
            if i + 1 < input.count,
               refPrefixes.contains(cur.text),
               isReferenceRangeToken(input[i + 1].text) {
                let mid = (cur.midX + input[i + 1].midX) * 0.5
                result.append(("\(cur.text)\(input[i + 1].text)", mid))
                i += 2
                continue
            }

            // 5. "<" + "10"
            if i + 1 < input.count,
               comparators.contains(cur.text),
               isSimpleNumber(input[i + 1].text) {
                let mid = (cur.midX + input[i + 1].midX) * 0.5
                result.append(("\(cur.text)\(input[i + 1].text)", mid))
                i += 2
                continue
            }

            // 6. "3.00" + "↑" / "↓"
            if i + 1 < input.count,
               isSimpleNumber(cur.text),
               (input[i + 1].text == "↑" || input[i + 1].text == "↓") {
                result.append(("\(cur.text)\(input[i + 1].text)", cur.midX))
                i += 2
                continue
            }

            // 7. 被拆开的单位（如 "10" + "9/"、"10" + "'91"、"10^9" + "/L"、"mOsm" + "/L"、"个" + "/LPF"）
            if i + 2 < input.count,
               cur.text == "个",
               input[i + 1].text == "/",
               let combinedUnit = parseUnitToken("\(cur.text)/\(input[i + 2].text)") {
                let mid = (cur.midX + input[i + 2].midX) * 0.5
                result.append((combinedUnit, mid))
                i += 3
                continue
            }
            if i + 1 < input.count,
               (input[i + 1].text.hasPrefix("/")
                || cur.text == "10"
                || cur.text.uppercased() == "TO"),
               let combinedUnit = parseUnitToken(cur.text + input[i + 1].text) {
                let mid = (cur.midX + input[i + 1].midX) * 0.5
                result.append((combinedUnit, mid))
                i += 2
                continue
            }

            // 8. "6.00" + "-17.00"（仅当已有前序结果数且处于右侧参考区）
            if i + 1 < input.count,
               !cur.text.hasPrefix("-"),
               isSimpleNumber(cur.text),
               input[i + 1].text.range(of: #"^-\d+(?:\.\d+)?$"#, options: .regularExpression) != nil,
               result.dropFirst().contains(where: { isResultValueToken($0.text) }) {
                let mid = (cur.midX + input[i + 1].midX) * 0.5
                result.append(("\(cur.text)\(input[i + 1].text)", mid))
                i += 2
                continue
            }

            // 9. 参考区间短横 "-" 被漏识时，恢复行尾一对升序数字 ["6.00", "17.00"] -> "6.00-17.00"（仅当前文已有字母或汉字项目名，防止图表坐标轴误合并）
            if i + 1 < input.count,
               let lowText = normalizedRangeNumber(cur.text),
               let highText = normalizedRangeNumber(input[i + 1].text),
               let low = Double(lowText),
               let high = Double(highText),
               low <= high,
               abs(input[i + 1].midX - cur.midX) <= 0.22,
               !(highText == "1" && input[i + 1].midX > 0.76),
               result.contains(where: { tok in
                   tok.text.unicodeScalars.contains { scalar in
                       (0x4E00...0x9FFF).contains(scalar.value)
                           || (0x0041...0x005A).contains(scalar.value)
                           || (0x0061...0x007A).contains(scalar.value)
                   }
               }),
               (result.dropFirst().contains(where: { isResultValueToken($0.text) || parseUnitToken($0.text) != nil })
                || (i + 2 < input.count && parseUnitToken(input[i + 2].text) != nil)) {
                let trailingOk = (i + 2 == input.count)
                    || (i + 2 < input.count && (parseUnitToken(input[i + 2].text) != nil || isRightBarNoiseToken(input[i + 2].text)))
                let nearRefColumn = refX.map { cur.midX >= $0 - 0.14 } ?? true
                if trailingOk && nearRefColumn {
                    let sep = (low < 0 || high < 0) ? "~" : "-"
                    let mid = (cur.midX + input[i + 1].midX) * 0.5
                    result.append(("\(lowText)\(sep)\(highText)", mid))
                    i += 2
                    continue
                }
            }

            result.append(cur)
            i += 1
        }
        // 二遍合并被先切开的 "正常:" / "低:" / "基础值" 与刚拼好的区间（如 ["正常:", "1.0-4.0"]）
        var mergedPrefixes: [(text: String, midX: CGFloat)] = []
        var j = 0
        while j < result.count {
            if j + 1 < result.count,
               refPrefixes.contains(result[j].text),
               isReferenceRangeToken(result[j + 1].text) {
                let mid = (result[j].midX + result[j + 1].midX) * 0.5
                mergedPrefixes.append(("\(result[j].text)\(result[j + 1].text)", mid))
                j += 2
            } else {
                mergedPrefixes.append(result[j])
                j += 1
            }
        }
        return mergedPrefixes
    }

    private static func splitMergedTableCell(_ text: String) -> [String] {
        var working = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !working.isEmpty else { return [] }

        // 1. 先聚合可能被空格拆散的参考区间、比较符与单位（保留负号语义，并将误识为 "·"/"•" 的区间分隔符恢复为 "-"）
        let compactPatterns: [(String, String)] = [
            (#"(\d)\s*[~～—–−－]\s*(-?\d)"#, "$1~$2"),
            (#"(\d)\s*[-·•・‧]\s*(\d)"#, "$1-$2"),
            (#"([<>≤≥]=?)\s*(-?\d)"#, "$1$2"),
            (#"(10\^\d+)\s*/\s*([Ll])"#, "$1/$2"),
            (#"(mg|ug|μg|wg|vg|ng|pg|g|mmol|umol|μmol|nmol|pmol|IU|U|mIU|μIU|uIU|K|M|mOsm|个)\s*/\s*(L|dL|mL|uL|μL|kg|ug|μg|uq|u9|pg|wg|vg|LPF|1PF|LPE|IPF|HPF|HPE|LP|HP)"#, "$1/$2"),
            (#"(\d\s*个)\s*(LPF|1PF|LPE|IPF|HPF|HPE|ug|μg|uq|u9)"#, "$1/$2")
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

        // 2. 在无空格粘连的列边界插入空格（如 "54.53%"、"5.347μg/dL"、"0.00个"、"811.19个/ug"、"145-729个/ug"）
        let boundaryPatterns: [(String, String)] = [
            (#"([\)\）])(?=[<>≤≥]?-?\d)"#, "$1 "),
            (#"([↑↓」』\]】∨▼▽▲△])(?=[<>≤≥]?-?\d)"#, "$1 "),
            (#"(\d[↑↓」』\]】∨▼▽▲△]?)(%)"#, "$1 $2"),
            (#"(个(?:/(?:LPF|1PF|LPE|IPF|HPF|HPE|LP|HP|ug|μg|uq|u9|pg|wg|vg|uL|μL|mL))?)(?=[<>≤≥]?-?\d)"#, "$1 "),
            (#"(\d[↑↓」』\]】∨▼▽▲△]?)(?=个(?:/(?:LPF|1PF|LPE|IPF|HPF|HPE|LP|HP|ug|μg|uq|u9|pg|wg|vg|uL|μL|mL)|\s|$|[<>≤≥]?-?\d))"#, "$1 "),
            (#"((?:10\^?\d+/[Ll]|mg/[Ll]|g/[Ll]|g/d[Ll]|mg/d[Ll]|μg/d[Ll]|ug/d[Ll]|pg/d[Ll]|wg/d[Ll]|vg/d[Ll]|ng/m[Ll]|pg/m[Ll]|mmol/[Ll]|umol/[Ll]|μmol/[Ll]|nmol/[Ll]|pmol/[Ll]|mOsm/[Ll]|mmHg|U/[Ll]|fL|pg|%))(?=[<>≤≥]?-?\d)"#, "$1 "),
            (#"(\d[↑↓」』\]】∨▼▽▲△]?)(?=(?:10\^\d+/|mg/|g/|μg/|ug/|pg/|wg/|vg/|ng/|mmol/|umol/|μmol/|nmol/|pmol/|mOsm/|mmHg|U/|fL|pg))"#, "$1 ")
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

        // 提取序号前缀如 "1." / "1-2." / "1 pH 酸碱度"（先剥离序号再拆代号与中文名）
        if let idxRegex = try? NSRegularExpression(pattern: #"^(\d{1,2}(?:[-–—]\d{1,2})?)(?:\s*[\.\、]\s*|\s+(?=[\u4e00-\u9fffA-Za-z]))(.+)$"#),
           let match = idxRegex.firstMatch(in: working, range: NSRange(working.startIndex..., in: working)),
           let r1 = Range(match.range(at: 1), in: working),
           let r2 = Range(match.range(at: 2), in: working) {
            indexPrefix = String(working[r1])
                .replacingOccurrences(of: "–", with: "-")
                .replacingOccurrences(of: "—", with: "-")
            working = String(working[r2]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let tightIdxRegex = try? NSRegularExpression(pattern: #"^(\d{1,2}-\d{1,2})([\u4e00-\u9fff].+)$"#),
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

        // 清理括号内末尾被误识为 "約"/"约"/"素" 的 "#"（如 "(NST約)" -> "(NST#)"）
        if let hashGarbleRegex = try? NSRegularExpression(pattern: #"([\(（]\s*[A-Za-z]{2,6})[約约素](\s*[\)）])"#) {
            working = hashGarbleRegex.stringByReplacingMatches(
                in: working,
                range: NSRange(working.startIndex..., in: working),
                withTemplate: "$1#$2"
            )
        }

        // 形态 A: "白细胞数(WBC)" 或 "中性杆状核粒细胞百分比(NST/WBC)"（先识别仅由空格拆开的复合代号如 "cH+ (T)" / "tHb (est)" / "Ca++ (7.4)"，再拆中文名+括号代号）
        if let parenRegex = try? NSRegularExpression(pattern: #"^(.+?)\s*[\(（]\s*([A-Za-z0-9#%+/.-]{1,16})\s*[\)）]\s*$"#),
           let match = parenRegex.firstMatch(in: working, range: NSRange(working.startIndex..., in: working)),
           let rName = Range(match.range(at: 1), in: working),
           let rCode = Range(match.range(at: 2), in: working) {
            let name = String(working[rName]).trimmingCharacters(in: .whitespacesAndNewlines)
            let code = String(working[rCode]).trimmingCharacters(in: .whitespacesAndNewlines)
            if countCJKCharacters(in: name) == 0 {
                let mergedCompound = "\(name)(\(code))"
                let canon = LabIndicatorCatalog.canonicalCode(code: mergedCompound, name: "")
                if LabIndicatorCatalog.isKnownCanonicalCode(canon) && isLikelyIndicatorCode(mergedCompound) {
                    let display = LabIndicatorCatalog.preferredDisplayCode(forCanonical: canon)
                    return (indexPrefix, display, display)
                }
            }
            if code.first?.isLetter == true {
                return (indexPrefix, code, name)
            }
        }

        // 形态 A2: 偶发末尾右括号被裁掉，如 "中性多分叶核粒细胞百分比(NSH/WBC"
        if let openParenRegex = try? NSRegularExpression(pattern: #"^(.+?)\s*[\(（]\s*([A-Za-z][A-Za-z0-9#%+/.-]{1,16})$"#),
           let match = openParenRegex.firstMatch(in: working, range: NSRange(working.startIndex..., in: working)),
           let rName = Range(match.range(at: 1), in: working),
           let rCode = Range(match.range(at: 2), in: working) {
            let name = String(working[rName]).trimmingCharacters(in: .whitespacesAndNewlines)
            let code = String(working[rCode]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (indexPrefix, code, name)
        }

        // 形态 B: 已剥离序号后的多列拆分（如 ["pH", "酸碱度"] / ["tHb(est)", "总血红蛋白(估计)"] / ["WBC", "白细胞数目"]）
        var cleanTokens = working.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        // 若代号与修饰后缀括号被空格拆开（如 ["cH+", "(T)", "温度纠正..."] / ["Ca++", "(7.4)", "..."]），先拼回完整代号
        if cleanTokens.count >= 2,
           cleanTokens[1].range(of: #"^[\(（][A-Za-z0-9.+#%-]{1,10}[\)）]$"#, options: .regularExpression) != nil {
            let normalizedTag = cleanTokens[1]
                .replacingOccurrences(of: "（", with: "(")
                .replacingOccurrences(of: "）", with: ")")
            let candidateCode = cleanTokens[0] + normalizedTag
            if isLikelyIndicatorCode(candidateCode) {
                cleanTokens = [candidateCode] + Array(cleanTokens.dropFirst(2))
            }
        }
        if cleanTokens.count >= 3 {
            let lastIdx = cleanTokens.count - 1
            if cleanTokens[lastIdx].range(of: #"^[\(（][A-Za-z0-9.+#%-]{1,10}[\)）]$"#, options: .regularExpression) != nil {
                let normalizedTag = cleanTokens[lastIdx]
                    .replacingOccurrences(of: "（", with: "(")
                    .replacingOccurrences(of: "）", with: ")")
                let candidateCode = cleanTokens[lastIdx - 1] + normalizedTag
                if isLikelyIndicatorCode(candidateCode) {
                    cleanTokens = Array(cleanTokens.dropLast(2)) + [candidateCode]
                }
            }
        }
        // 清理首尾误识出的未知单字母杂质（如左/右边缘键帽或竖线误识 "E Glu 葡萄糖"），保留元素简写如 "P 无机磷"
        while cleanTokens.count >= 2,
              let first = cleanTokens.first,
              first.count == 1,
              first.first?.isLetter == true,
              !(first.uppercased() == "P" && cleanTokens.dropFirst().joined(separator: " ").contains("磷")),
              !LabIndicatorCatalog.isKnownCanonicalCode(LabIndicatorCatalog.canonicalCode(code: first, name: "")),
              cleanTokens.dropFirst().contains(where: { countCJKCharacters(in: $0) > 0 || $0.count >= 2 }) {
            cleanTokens.removeFirst()
        }
        while cleanTokens.count >= 2,
              let last = cleanTokens.last,
              last.count == 1,
              last.first?.isLetter == true,
              !LabIndicatorCatalog.isKnownCanonicalCode(LabIndicatorCatalog.canonicalCode(code: last, name: "")),
              cleanTokens.dropLast().contains(where: { countCJKCharacters(in: $0) > 0 || $0.count >= 2 }) {
            cleanTokens.removeLast()
        }
        if cleanTokens.count >= 2 {
            let first = cleanTokens[0]
            let rest = cleanTokens.dropFirst().joined(separator: " ")
            if isLikelyIndicatorCode(first) && !rest.isEmpty {
                return (indexPrefix, first, rest)
            }
            let last = cleanTokens[cleanTokens.count - 1]
            let front = cleanTokens.dropLast().joined(separator: " ")
            if isLikelyIndicatorCode(last) && !front.isEmpty {
                return (indexPrefix, last, front)
            }
        }

        // 形态 C: 英文代号与中文无空格紧邻（如 "pH酸碱度"、"Na+钠"）
        if let glueRegex = try? NSRegularExpression(pattern: #"^([A-Za-z][A-Za-z0-9#%+/().-]{0,19})([\u4e00-\u9fff].+)$"#),
           let match = glueRegex.firstMatch(in: working, range: NSRange(working.startIndex..., in: working)),
           let rCode = Range(match.range(at: 1), in: working),
           let rName = Range(match.range(at: 2), in: working) {
            let code = String(working[rCode])
            let name = String(working[rName]).trimmingCharacters(in: .whitespacesAndNewlines)
            if isLikelyIndicatorCode(code) && !name.isEmpty {
                return (indexPrefix, code, name)
            }
        }

        // 形态 D: 纯英文代号
        if isLikelyIndicatorCode(working) {
            return (indexPrefix, working, working)
        }

        return (indexPrefix, "", working)
    }

    private static func isLikelyIndicatorCode(_ text: String) -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= 1 && clean.count <= 20 else { return false }
        guard !hasUnbalancedBrackets(clean) else { return false }
        let nonCodeModifiers: Set<String> = ["CANINE", "FELINE", "DOG", "CAT", "SERUM", "PLASMA", "BLOOD"]
        if nonCodeModifiers.contains(clean.uppercased()) {
            return false
        }
        return clean.range(of: #"^[A-Za-z][A-Za-z0-9#%*+/().·-]*$"#, options: .regularExpression) != nil
    }

    private static func inferMajorSection(from indexPrefix: String, name: String) -> String? {
        guard !indexPrefix.isEmpty, !indexPrefix.contains("-") else { return nil }
        if name.contains("白细胞") || name.contains("WBC") { return "白细胞" }
        if name.contains("红细胞") || name.contains("RBC") { return "红细胞" }
        if name.contains("血小板") || name.contains("PLT") { return "血小板" }
        return nil
    }

    private static func isReferenceRangeToken(_ text: String) -> Bool {
        let s = stripReferencePrefixAndUnit(normalizeReferenceString(text))
        if s.range(of: #"^-?\d+(?:\.\d+)?\s*(?:~|--|-)\s*-?\d+(?:\.\d+)?$"#, options: .regularExpression) != nil {
            return true
        }
        if s.range(of: #"^[<>≤≥]=?\s*-?\d+(?:\.\d+)?$"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    private static func stripReferencePrefixAndUnit(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixes = [
            "正常偏低:", "正常偏低：", "正常偏高:", "正常偏高：",
            "正常范围:", "正常范围：", "正常参考",
            "基础值:", "基础值：", "基础值",
            "参考值:", "参考值：", "参考值",
            "参考区间:", "参考区间：", "参考区间",
            "正常值:", "正常值：", "正常值",
            "正常:", "正常：", "参考:", "参考：",
            "偏低:", "偏低：", "偏高:", "偏高：",
            "低:", "低：", "高:", "高："
        ]
        for p in prefixes where s.hasPrefix(p) {
            s = String(s.dropFirst(p.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        return s
    }

    private static func normalizeReferenceString(_ text: String) -> String {
        var working = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"(?<=\d),(?=\d)"#, with: ".", options: .regularExpression)
            .replacingOccurrences(of: "～", with: "~")
            .replacingOccurrences(of: "—", with: "~")
            .replacingOccurrences(of: "–", with: "~")
            .replacingOccurrences(of: "·", with: "~")
            .replacingOccurrences(of: "•", with: "~")
            .replacingOccurrences(of: "・", with: "~")
            .replacingOccurrences(of: "‧", with: "~")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "－", with: "-")
            .replacingOccurrences(of: " ", with: "")
        // 对不含负号的非负区间把 "~" 统一显示为 "-"；含负号时保留 "~" 避免破坏负号
        if !working.hasPrefix("-") && !working.contains("~-") && !working.contains("--") {
            working = working.replacingOccurrences(of: "~", with: "-")
        }
        return working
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

        if s == "Ng/dL" || s == "Ng/dl" || s == "Ng/d1" || s == "Nq/dL" || s == "Nq/dl" || s == "Nq/d1" {
            return "μg/dL"
        }

        // 修复常见 OCR 单位识别错误
        let unitReplacements: [(String, String)] = [
            ("109/L", "10^9/L"),
            ("10^9/l", "10^9/L"),
            ("10^9/1", "10^9/L"),
            ("10^9/i", "10^9/L"),
            ("1049/L", "10^9/L"),
            ("1049/l", "10^9/L"),
            ("1049/1", "10^9/L"),
            ("104g/L", "10^9/L"),
            ("104q/L", "10^9/L"),
            ("10^C/L", "10^9/L"),
            ("10^g/L", "10^9/L"),
            ("10^q/L", "10^9/L"),
            ("10^a/L", "10^9/L"),
            ("10°/L", "10^9/L"),
            ("10°9/L", "10^9/L"),
            ("10*9/L", "10^9/L"),
            ("10A9/L", "10^9/L"),
            ("10⁹/L", "10^9/L"),
            ("10⁹/l", "10^9/L"),
            ("1012/L", "10^12/L"),
            ("10^12/l", "10^12/L"),
            ("10^12/1", "10^12/L"),
            ("10^12/i", "10^12/L"),
            ("10^I2/L", "10^12/L"),
            ("10^l2/L", "10^12/L"),
            ("10*12/L", "10^12/L"),
            ("10A12/L", "10^12/L"),
            ("10^1z/L", "10^12/L"),
            ("10¹²/L", "10^12/L"),
            ("10¹²/l", "10^12/L"),
            ("mg/l", "mg/L"),
            ("mg/1", "mg/L"),
            ("mg/dl", "mg/dL"),
            ("g/l", "g/L"),
            ("g/1", "g/L"),
            ("g/dl", "g/dL"),
            ("g/d1", "g/dL"),
            ("ug/dl", "μg/dL"),
            ("ug/d1", "μg/dL"),
            ("μg/dl", "μg/dL"),
            ("μg/d1", "μg/dL"),
            ("pg/dl", "μg/dL"),
            ("pg/d1", "μg/dL"),
            ("pq/dl", "μg/dL"),
            ("wg/dl", "μg/dL"),
            ("wg/d1", "μg/dL"),
            ("vg/dl", "μg/dL"),
            ("ig/dl", "μg/dL"),
            ("rg/dl", "μg/dL"),
            ("yg/dl", "μg/dL"),
            ("hg/dl", "μg/dL"),
            ("ag/dl", "μg/dL"),
            ("μq/dl", "μg/dL"),
            ("uq/dl", "μg/dL"),
            ("ng/ml", "ng/mL"),
            ("pg/ml", "pg/mL"),
            ("fl", "fL"),
            ("f1", "fL"),
            ("u/l", "U/L"),
            ("u/1", "U/L"),
            ("u/i", "U/L"),
            ("u/!", "U/L"),
            ("ual", "U/L"),
            ("iu/l", "IU/L"),
            ("iu/1", "IU/L"),
            ("iu/i", "IU/L"),
            ("mmol/l", "mmol/L"),
            ("umol/l", "umol/L"),
            ("μmol/l", "μmol/L"),
            ("nmol/l", "nmol/L"),
            ("nmol/1", "nmol/L"),
            ("pmol/l", "pmol/L"),
            ("mosm/l", "mOsm/L"),
            ("mosm/1", "mOsm/L"),
            ("mmhg", "mmHg"),
            ("个/lpf", "个/LPF"),
            ("个/1pf", "个/LPF"),
            ("个/lpe", "个/LPF"),
            ("个/ipf", "个/LPF"),
            ("个/hpf", "个/HPF"),
            ("个/hpe", "个/HPF"),
            ("个/ug", "个/ug"),
            ("个/μg", "个/ug"),
            ("个/uq", "个/ug"),
            ("个/u9", "个/ug"),
            ("个/wg", "个/ug"),
            ("个/vg", "个/ug"),
            ("个/pg", "个/ug"),
            ("个/ul", "个/uL"),
            ("个/μl", "个/μL")
        ]
        for (old, new) in unitReplacements {
            if s == old || s.caseInsensitiveCompare(old) == .orderedSame {
                s = new
            }
        }

        // 兜底匹配被误识上标或斜杠的 10^9/L 与 10^12/L（如 TO'9K、1049/L、10rgt、10"91、10'91、10°9/、10 9/），排除纯整数 1091/10121
        if s.range(of: #"^(?:10|T0|TO)['"°^\*~4]+(?:9|g|q)(?:/?[Ll1iIK]|/)?$"#, options: [.regularExpression, .caseInsensitive]) != nil
            || s.range(of: #"^(?:10|T0|TO)(?:9|g|q)/(?:[Ll1iIK])?$"#, options: [.regularExpression, .caseInsensitive]) != nil
            || s.range(of: #"^(?:10|T0|TO)(?:9|g|q)[LliIK]$"#, options: [.regularExpression, .caseInsensitive]) != nil
            || s.range(of: #"^10['"°^\*~]?rg[tl1]?$"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return "10^9/L"
        }
        if s.range(of: #"^(?:10|T0|TO)['"°^\*~4]+(?:12|I2|l2|1z)(?:/?[Ll1iIK]|/)?$"#, options: [.regularExpression, .caseInsensitive]) != nil
            || s.range(of: #"^(?:10|T0|TO)(?:12|I2|l2|1z)/(?:[Ll1iIK])?$"#, options: [.regularExpression, .caseInsensitive]) != nil
            || s.range(of: #"^(?:10|T0|TO)(?:12|I2|l2|1z)[LliIK]$"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return "10^12/L"
        }

        let unitPatterns = [
            #"^10\^?\d+/[Ll]$"#,
            #"^10[⁰¹²³⁴⁵⁶⁷⁸⁹]+/[Ll]$"#,
            #"^(?:mg|ug|μg|ng|pg|g|mmol|umol|μmol|nmol|pmol|IU|U|mIU|μIU|uIU|K|M|mOsm)/(?:L|dL|mL|uL|μL|kg)$"#,
            #"^(?:fL|pg|%|s|sec|mmHg|kPa|mEq/L|个|个/HP|个/LP|个/HPF|个/LPF|个/ug|个/μg|个/uL|个/μL|个/mL|个/g|Ratio)$"#
        ]
        for pat in unitPatterns {
            if s.range(of: pat, options: [.regularExpression, .caseInsensitive]) != nil {
                return s
            }
        }
        return nil
    }

    private static func isResultValueToken(_ text: String) -> Bool {
        let s = normalizeResultValueAndHint(text).value
        if s.range(of: #"^(?:[<>≤≥]=?)?-?\d+(?:\.\d+)?$"#, options: .regularExpression) != nil {
            return true
        }
        let qualitative = ["阴性", "阳性", "弱阳性", "强阳性", "未见", "正常", "异常", "+", "++", "+++", "-", "±"]
        return qualitative.contains(s)
    }

    private static func normalizeResultValueAndHint(_ text: String) -> (value: String, arrowHint: String) {
        var s = normalizeResultToken(text)
        var arrowHint = ""
        let downMarkers: Set<Character> = ["↓", "」", "』", "]", "】", "∨", "▼", "▽"]
        let upMarkers: Set<Character> = ["↑", "▲", "△", "^"]
        let leadingDownMarkers: Set<Character> = ["↓", "▼", "▽"]
        let leadingUpMarkers: Set<Character> = ["↑", "▲", "△"]
        let neutralTrailingNoise: Set<Character> = ["|", "!", "*", "•", "·"]
        while let first = s.first {
            if leadingDownMarkers.contains(first) {
                if arrowHint.isEmpty { arrowHint = "↓" }
                s.removeFirst()
            } else if leadingUpMarkers.contains(first) {
                if arrowHint.isEmpty { arrowHint = "↑" }
                s.removeFirst()
            } else {
                break
            }
        }
        while let last = s.last {
            if downMarkers.contains(last) {
                if arrowHint.isEmpty { arrowHint = "↓" }
                s.removeLast()
            } else if upMarkers.contains(last) {
                if arrowHint.isEmpty { arrowHint = "↑" }
                s.removeLast()
            } else if s.dropLast().last?.isNumber == true && (neutralTrailingNoise.contains(last) || last == "v" || last == "V") {
                if (last == "v" || last == "V") && arrowHint.isEmpty { arrowHint = "↓" }
                s.removeLast()
            } else {
                break
            }
        }
        return (s, arrowHint)
    }

    private static func normalizeResultToken(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "－", with: "-")
            .replacingOccurrences(of: " ", with: "")
    }

    private static func isStandaloneFlagToken(_ text: String) -> Bool {
        let upper = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let flags: Set<String> = ["H", "L", "HH", "LL", "↑", "↓", "」", "』", "]", "】", "∨", "▼", "▽", "▲", "△", "*", "偏高", "偏低", "高", "低"]
        return flags.contains(upper)
    }

    private static func isRightBarNoiseToken(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let noise: Set<String> = [
            "|", "||", "I", "l", "1", "0", "O", "o", "@", "e", "8", "9", "Q", "G", "g",
            "°", "®", "©", "*", "#", "+", "?", "[]", "[|]", "□", "口", "日", "-", "—", "."
        ]
        return noise.contains(trimmed)
    }

    private static func isPureNoiseFlagSymbol(_ text: String) -> Bool {
        // 最右侧低/正常/高条形图或爪印可能被 OCR 识别为无意义符号
        let noise: Set<String> = ["*", "•", "·", "~", "≈", "🐾", "@", "©", "®", "°", "|", "||", "/", "[]", "[|]", "□", "口", "日", "—"]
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

        let findingHeadings = ["腹部超声可见", "超声可见", "超声所见", "检查所见", "影像所见", "镜检可见", "镜检所见", "镜检结果", "显微镜检查", "显微镜所见"]
        let impressionHeadings = ["检查印象", "超声提示", "影像提示", "诊断印象", "诊断结论", "诊断意见"]
        let hintHeadings = ["临床诊断提示", "结果说明和临床意义", "临床意义", "结果说明"]

        for row in rows {
            let line = row.joinedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            // 忽略页眉/页脚模板、品牌仪器签名及免责声明行
            if line.contains("此报告仅对此样本负责")
                || line.contains("本检测结果仅对本样本负责")
                || line.contains("此化验报告仅对当前样本负责")
                || line.contains("该报告仅对此次结果负责")
                || line.contains("报告为人工手动输入")
                || line.contains("仅供临床医生参考")
                || line.contains("DROPHIL")
                || line.contains("EDAN")
                || line.contains("让精准")
                || line.contains("动物专用化学发光")
                || (line.contains("编号:") && (line.contains("宠物名:") || line.contains("报告时间:")))
                || line.range(of: #"^\d+/\d+$"#, options: .regularExpression) != nil {
                if currentSection != .none {
                    currentSection = .none
                }
                continue
            }

            if line.contains("报告医生:") || line.contains("报告时间:")
                || line.contains("检验医生:") || line.contains("审核医生:")
                || line.contains("检验医师:") || line.contains("审核医师:")
                || line.contains("打印日期:") || line.contains("打印时间:")
                || line.contains("采样时间:") || line.contains("地址:") || line.contains("电话:") {
                if currentSection != .none {
                    currentSection = .none
                }
                continue
            }

            if findingHeadings.contains(where: { line.contains($0) }) {
                currentSection = .findings
                let stripped = stripSectionHeading(line, headings: findingHeadings)
                if !stripped.isEmpty {
                    findingsLines.append(stripped)
                }
                continue
            }

            // 独立镜检报告结论行（如 "皮肤刮片镜检: 偶见马拉色真菌..."）直接归入检查所见
            if line.contains("皮肤刮片镜检:") || line.contains("耳道分泌物镜检:") || line.contains("粪便镜检:") || line.contains("细胞学镜检:") {
                currentSection = .findings
                findingsLines.append(line)
                continue
            }

            if impressionHeadings.contains(where: { line.contains($0) }) {
                currentSection = .impressions
                let stripped = stripSectionHeading(line, headings: impressionHeadings)
                if !stripped.isEmpty {
                    impressionLines.append(stripped)
                }
                continue
            }

            if line.contains("临床诊断提示") || line.contains("结果说明和临床意义") || line.hasPrefix("临床意义") || line.hasPrefix("结果说明") {
                currentSection = .clinicalHints
                let stripped = stripSectionHeading(line, headings: hintHeadings)
                if !stripped.isEmpty {
                    hintLines.append(stripped)
                }
                continue
            }

            if line.range(of: #"^注\s*:"#, options: .regularExpression) != nil && line.count >= 10 {
                currentSection = .clinicalHints
                hintLines.append(line)
                continue
            }

            if line.contains("换算单位:") || line.contains("单位换算:") {
                hintLines.append(line)
                continue
            }

            // 血常规仪表格下方散点图旁自动提示词（如 "淋巴细胞增加"、"单核细胞增加"、"白细胞增加"）
            if currentSection == .none && row.midY < 0.55
                && line.range(of: #"^[\u4e00-\u9fff]{2,10}(?:增加|减少|增多|减低|升高|降低|聚集|核左移)$"#, options: .regularExpression) != nil {
                hintLines.append(line)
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

        // 若 hintLines 含独立短提示（如血常规多行报警词或换算单位行），避免无序合并成同一句
        let mergedHints: [String]
        let allShortFlags = !hintLines.isEmpty && hintLines.allSatisfy {
            $0.range(of: #"^[\u4e00-\u9fff]{2,10}(?:增加|减少|增多|减低|升高|降低|聚集|核左移)$"#, options: .regularExpression) != nil
        }
        if allShortFlags {
            mergedHints = hintLines
        } else {
            var separatedHints: [String] = []
            var paragraphLines: [String] = []
            for h in hintLines {
                if h.contains("换算单位:") || h.contains("单位换算:") {
                    if !paragraphLines.isEmpty {
                        separatedHints.append(contentsOf: mergeNumberedItems(from: paragraphLines).map {
                            $0.index.isEmpty ? $0.body : "\($0.index). \($0.body)"
                        })
                        paragraphLines.removeAll()
                    }
                    separatedHints.append(h)
                } else {
                    paragraphLines.append(h)
                }
            }
            if !paragraphLines.isEmpty {
                separatedHints.append(contentsOf: mergeNumberedItems(from: paragraphLines)
                    .sorted { (Int($0.index) ?? Int.max) < (Int($1.index) ?? Int.max) }
                    .map { $0.index.isEmpty ? $0.body : "\($0.index). \($0.body)" })
            }
            mergedHints = separatedHints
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
            pattern: #"(?<=[\s。；;，,】\]\)）])(\d{1,2}[\.、]\s*(?=[\[【\u4e00-\u9fff]))"#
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
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{200C}", with: "")
            .replacingOccurrences(of: "\u{200D}", with: "")
            .replacingOccurrences(of: "\u{FEFF}", with: "")
        let replacements: [(String, String)] = [
            ("％", "%"),
            ("：", ":"),
            ("；", ";"),
            ("＞", ">"),
            ("＜", "<"),
            ("≥", ">="),
            ("≤", "<="),
            ("　", " "),
            ("⽬", "目"),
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
            ("细跑", "细胞"),
            ("血小扳", "血小板"),
            ("蛋白原", "蛋白"),
            ("轻度炎定", "轻度炎症"),
            ("酸减度", "酸碱度"),
            ("碳酸氢很", "碳酸氢根"),
            ("渗适压", "渗透压"),
            ("皮质醉", "皮质醇"),
            ("宠物医皖", "宠物医院"),
            ("宠物医阮", "宠物医院"),
            ("宠初医院", "宠物医院"),
            ("宠牧医院", "宠物医院"),
            ("动物医皖", "动物医院"),
            ("动物医阮", "动物医院"),
            ("总皖", "总院"),
            ("分皖", "分院"),
            ("电活", "电话"),
            ("地止", "地址"),
            ("检侧时间", "检测时间"),
            ("检测时问", "检测时间"),
            ("检測时间", "检测时间"),
            ("检侧时问", "检测时间"),
            ("检验时问", "检验时间"),
            ("报告时问", "报告时间"),
            ("打印时问", "打印时间"),
            ("样本编亏", "样本编号"),
            ("样本编弓", "样本编号"),
            ("检侧项目", "检测项目"),
            ("检測项目", "检测项目"),
            ("参考范固", "参考范围"),
            ("参考范图", "参考范围"),
            ("参考范田", "参考范围"),
            ("结呆值", "结果值"),
            ("检侧结果", "检测结果"),
            ("检測结果", "检测结果"),
            ("甲状滕", "甲状腺"),
            ("甲状線", "甲状腺"),
            ("马位色", "马拉色"),
            ("數", "数"),
            ("細", "细"),
            ("鹼", "碱"),
            ("紅", "红"),
            ("檢", "检"),
            ("検", "检"),
            ("測", "测"),
            ("項", "项"),
            ("結", "结"),
            ("驗", "验"),
            ("報", "报"),
            ("單", "单"),
            ("參", "参"),
            ("範", "范"),
            ("圍", "围"),
            ("維", "维"),
            ("網", "网"),
            ("乾", "干"),
            ("拋", "抛"),
            ("裡", "里"),
            ("嗜酸桂", "嗜酸性"),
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
