import Foundation
import ImageIO
import UIKit
import Vision

/// 药品盒 / 驱虫盒 / 疫苗包装离线 OCR 识别结果
struct MedicineBoxOCRResult {
    var productName: String = ""
    var brand: String = ""
    var specification: String = ""
    var activeIngredient: String = ""
    var suggestedDosage: String = ""
    var suggestedFrequency: String = ""
    var targetWeightRange: String = ""
    var suggestedPreventiveCategory: PreventiveCategory? = nil
    var rawText: String = ""

    var hasAnyMatch: Bool {
        !productName.isEmpty
            || !brand.isEmpty
            || !specification.isEmpty
            || !suggestedDosage.isEmpty
            || !targetWeightRange.isEmpty
    }
}

/// 基于 Apple Vision 的宠物药盒与驱虫包装离线识别器（支持多方向自动重试与常用宠药词典）
enum MedicineBoxOCR {

    private struct TextBox {
        let text: String
        let normalized: String
        let box: CGRect
    }

    private struct KnownProductEntry {
        let keywords: [String]
        let productName: String
        let brand: String
        let ingredient: String
        let preventiveCategory: PreventiveCategory?
        let defaultDosage: String
        let defaultFrequency: String
    }

    private static let knownCatalog: [KnownProductEntry] = [
        // 常见内外同驱
        KnownProductEntry(keywords: ["超可信", "NexGard Spectra", "NexGardSpectra"], productName: "超可信", brand: "勃林格殷格翰", ingredient: "阿福拉纳/米尔贝肟", preventiveCategory: .combinedDeworm, defaultDosage: "1粒", defaultFrequency: "每月1次"),
        KnownProductEntry(keywords: ["大宠爱", "Revolution"], productName: "大宠爱", brand: "硕腾 Zoetis", ingredient: "塞拉菌素", preventiveCategory: .combinedDeworm, defaultDosage: "1支", defaultFrequency: "每月1次"),
        KnownProductEntry(keywords: ["爱沃克", "Advocate"], productName: "爱沃克", brand: "礼蓝 Elanco", ingredient: "吡虫啉/莫昔克丁", preventiveCategory: .combinedDeworm, defaultDosage: "1支", defaultFrequency: "每月1次"),
        KnownProductEntry(keywords: ["海乐妙"], productName: "海乐妙", brand: "海正动保", ingredient: "米尔贝肟/吡喹酮", preventiveCategory: .combinedDeworm, defaultDosage: "1片", defaultFrequency: "每月1次"),
        KnownProductEntry(keywords: ["博来恩", "Broadline"], productName: "博来恩", brand: "勃林格殷格翰", ingredient: "非泼罗尼/甲氧普烯/乙酰氨基阿维菌素/吡喹酮", preventiveCategory: .combinedDeworm, defaultDosage: "1支", defaultFrequency: "每月1次"),
        KnownProductEntry(keywords: ["心疥爽"], productName: "心疥爽", brand: "海正动保", ingredient: "吡虫啉/莫昔克丁", preventiveCategory: .combinedDeworm, defaultDosage: "1支", defaultFrequency: "每月1次"),

        // 常见体外驱虫
        KnownProductEntry(keywords: ["福来恩", "Frontline"], productName: "福来恩", brand: "勃林格殷格翰", ingredient: "非泼罗尼/甲氧普烯", preventiveCategory: .externalDeworm, defaultDosage: "1支", defaultFrequency: "每月1次"),
        KnownProductEntry(keywords: ["尼可信", "NexGard"], productName: "尼可信", brand: "勃林格殷格翰", ingredient: "阿福拉纳", preventiveCategory: .externalDeworm, defaultDosage: "1粒", defaultFrequency: "每月1次"),
        KnownProductEntry(keywords: ["贝卫多", "Bravecto"], productName: "贝卫多", brand: "默沙东 MSD", ingredient: "氟雷拉纳", preventiveCategory: .externalDeworm, defaultDosage: "1粒", defaultFrequency: "每12周1次"),
        KnownProductEntry(keywords: ["欣宠克", "Simparica"], productName: "欣宠克", brand: "硕腾 Zoetis", ingredient: "沙罗拉纳", preventiveCategory: .externalDeworm, defaultDosage: "1粒", defaultFrequency: "每月1次"),

        // 常见体内驱虫
        KnownProductEntry(keywords: ["拜宠清", "Drontal"], productName: "拜宠清", brand: "礼蓝/拜耳", ingredient: "非班太尔/双羟萘酸噻嘧啶/吡喹酮", preventiveCategory: .internalDeworm, defaultDosage: "按体重给药", defaultFrequency: "每3个月1次"),
        KnownProductEntry(keywords: ["犬心保", "Heartgard"], productName: "犬心保", brand: "勃林格殷格翰", ingredient: "伊维菌素/双羟萘酸噻嘧啶", preventiveCategory: .internalDeworm, defaultDosage: "1块", defaultFrequency: "每月1次"),
        KnownProductEntry(keywords: ["普拿杜"], productName: "普拿杜", brand: "大宠爱/动保", ingredient: "芬苯达唑", preventiveCategory: .internalDeworm, defaultDosage: "1片", defaultFrequency: "连续3天"),

        // 常见疫苗
        KnownProductEntry(keywords: ["卫佳捌", "卫佳8"], productName: "卫佳捌", brand: "硕腾 Zoetis", ingredient: "犬八联疫苗", preventiveCategory: .vaccine, defaultDosage: "1头份", defaultFrequency: "每年1次"),
        KnownProductEntry(keywords: ["卫佳伍", "卫佳5"], productName: "卫佳伍", brand: "硕腾 Zoetis", ingredient: "犬五联疫苗", preventiveCategory: .vaccine, defaultDosage: "1头份", defaultFrequency: "每年1次"),
        KnownProductEntry(keywords: ["妙三多", "Felocell"], productName: "妙三多", brand: "硕腾 Zoetis", ingredient: "猫三联疫苗", preventiveCategory: .vaccine, defaultDosage: "1头份", defaultFrequency: "每年1次"),
        KnownProductEntry(keywords: ["瑞比克", "Rabisin"], productName: "瑞比克狂犬疫苗", brand: "勃林格殷格翰", ingredient: "狂犬病灭活疫苗", preventiveCategory: .vaccine, defaultDosage: "1头份", defaultFrequency: "每年1次"),

        // 常见宠物临床药物
        KnownProductEntry(keywords: ["速诺", "Synulox"], productName: "速诺", brand: "硕腾 Zoetis", ingredient: "阿莫西林克拉维酸钾", preventiveCategory: nil, defaultDosage: "按体重给药", defaultFrequency: "每日2次"),
        KnownProductEntry(keywords: ["拜有利", "Baytril"], productName: "拜有利", brand: "礼蓝/拜耳", ingredient: "恩诺沙星", preventiveCategory: nil, defaultDosage: "按体重给药", defaultFrequency: "每日1次"),
        KnownProductEntry(keywords: ["莫比新", "Metacam"], productName: "莫比新", brand: "勃林格殷格翰", ingredient: "美洛昔康", preventiveCategory: nil, defaultDosage: "按体重给药", defaultFrequency: "每日1次"),
        KnownProductEntry(keywords: ["奥美拉唑"], productName: "奥美拉唑", brand: "", ingredient: "奥美拉唑", preventiveCategory: nil, defaultDosage: "按医嘱计量", defaultFrequency: "每日1次"),
        KnownProductEntry(keywords: ["蒙脱石散"], productName: "蒙脱石散", brand: "", ingredient: "蒙脱石", preventiveCategory: nil, defaultDosage: "按医嘱冲服", defaultFrequency: "每日2-3次"),
        KnownProductEntry(keywords: ["泼尼松龙"], productName: "泼尼松龙", brand: "", ingredient: "泼尼松龙", preventiveCategory: nil, defaultDosage: "按医嘱计量", defaultFrequency: "每日1-2次"),
        KnownProductEntry(keywords: ["多西环素"], productName: "多西环素", brand: "", ingredient: "多西环素", preventiveCategory: nil, defaultDosage: "按医嘱计量", defaultFrequency: "每日1-2次"),
        KnownProductEntry(keywords: ["甲硝唑"], productName: "甲硝唑", brand: "", ingredient: "甲硝唑", preventiveCategory: nil, defaultDosage: "按医嘱计量", defaultFrequency: "每日2次")
    ]

    static func recognize(image: UIImage) async throws -> MedicineBoxOCRResult {
        guard let cgImage = normalizedCGImage(from: image) else {
            return MedicineBoxOCRResult()
        }

        return try await Task.detached(priority: .userInitiated) {
            let baseOrientation = cgOrientation(from: image.imageOrientation)
            var best = try parseImage(cgImage, orientation: baseOrientation)

            // 药盒常横拍或斜拍，首方向命中较少字段时自动旋转尝试
            if score(best) < 12 {
                let candidateOrientations: [CGImagePropertyOrientation] = [.up, .left, .right, .down]
                    .filter { $0 != baseOrientation }
                for orientation in candidateOrientations {
                    if let candidate = try? parseImage(cgImage, orientation: orientation),
                       score(candidate) > score(best) {
                        best = candidate
                        if score(best) >= 24 {
                            break
                        }
                    }
                }
            }
            return best
        }.value
    }

    private static func score(_ result: MedicineBoxOCRResult) -> Int {
        var total = 0
        if !result.productName.isEmpty { total += 10 }
        if !result.brand.isEmpty { total += 6 }
        if !result.specification.isEmpty { total += 6 }
        if !result.targetWeightRange.isEmpty { total += 5 }
        if !result.suggestedDosage.isEmpty { total += 4 }
        return total
    }

    private static func parseImage(_ cgImage: CGImage, orientation: CGImagePropertyOrientation) throws -> MedicineBoxOCRResult {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.01

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        try handler.perform([request])

        let observations = request.results ?? []
        let boxes: [TextBox] = observations.compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            let raw = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return nil }
            return TextBox(text: raw, normalized: normalizeOCRText(raw), box: obs.boundingBox)
        }

        return parseBoxes(boxes)
    }

    private static func parseBoxes(_ boxes: [TextBox]) -> MedicineBoxOCRResult {
        var result = MedicineBoxOCRResult()
        guard !boxes.isEmpty else { return result }

        let sorted = boxes.sorted { lhs, rhs in
            if abs(lhs.box.midY - rhs.box.midY) > 0.025 {
                return lhs.box.midY > rhs.box.midY
            }
            return lhs.box.minX < rhs.box.minX
        }
        result.rawText = sorted.map(\.text).joined(separator: "\n")
        let fullText = sorted.map(\.normalized).joined(separator: "\n")

        // 1. 优先匹配常见宠物药品 / 驱虫 / 疫苗词典
        if let known = knownCatalog.first(where: { entry in
            entry.keywords.contains { fullText.localizedCaseInsensitiveContains($0) }
        }) {
            result.productName = known.productName
            result.brand = known.brand
            result.activeIngredient = known.ingredient
            result.suggestedPreventiveCategory = known.preventiveCategory
            result.suggestedDosage = known.defaultDosage
            result.suggestedFrequency = known.defaultFrequency
        }

        // 2. 识别包装规格 / 单支或单片剂量（如 50mg×10片 / 0.7ml×3支 / 250mg）
        result.specification = extractSpecification(from: fullText)

        // 3. 识别适用宠物体重区间（驱虫药常见：2.5-5kg / 10~20公斤）
        result.targetWeightRange = extractWeightRange(from: fullText)

        // 4. 若词典未命中品牌或药名，用通用规则从盒面提取
        if result.brand.isEmpty {
            result.brand = extractBrand(from: fullText)
        }
        if result.activeIngredient.isEmpty,
           let ingredient = extractLabeledSegment(keys: ["主要成分", "主要成份", "有效成分", "通用名称", "通用名"], from: fullText) {
            result.activeIngredient = ingredient
        }
        if result.productName.isEmpty {
            result.productName = extractProminentProductTitle(from: sorted)
        }

        // 5. 提取用法用量与频次
        let usage = extractDosageAndFrequency(from: fullText)
        if !usage.dosage.isEmpty {
            result.suggestedDosage = usage.dosage
        } else if result.suggestedDosage.isEmpty {
            result.suggestedDosage = extractSingleUnitFallback(from: result.specification)
        }
        if !usage.frequency.isEmpty {
            result.suggestedFrequency = usage.frequency
        }

        // 6. 若未从词典推断出驱虫分类，结合文本关键词辅助推断
        if result.suggestedPreventiveCategory == nil {
            if fullText.contains("体内外") || fullText.contains("内外同驱") {
                result.suggestedPreventiveCategory = .combinedDeworm
            } else if fullText.contains("体外") && fullText.contains("驱虫") {
                result.suggestedPreventiveCategory = .externalDeworm
            } else if fullText.contains("体内") && fullText.contains("驱虫") {
                result.suggestedPreventiveCategory = .internalDeworm
            } else if fullText.contains("疫苗") {
                result.suggestedPreventiveCategory = .vaccine
            }
        }

        return result
    }

    private static func extractSpecification(from text: String) -> String {
        if let labeled = extractLabeledSegment(keys: ["规格", "包装规格", "装量"], from: text), !labeled.isEmpty {
            return labeled
        }
        let patterns = [
            #"\d+(?:\.\d+)?\s*(?:mg|g|ml|mL|ug|μg|IU|万IU)\s*[×xX\*\/]\s*\d+\s*(?:片|粒|支|袋|包|滴管|丸|瓶)"#,
            #"\d+(?:\.\d+)?\s*(?:mg|g|ml|mL|ug|μg|IU)(?:\s*/\s*(?:片|粒|支|袋|包|丸|瓶|mL|ml))?"#,
            #"\d+\s*(?:片|粒|支|袋|包|滴管|丸)\s*/\s*(?:盒|瓶|板)"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
               let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let range = Range(match.range, in: text) {
                return String(text[range]).replacingOccurrences(of: " ", with: "")
            }
        }
        return ""
    }

    private static func extractWeightRange(from text: String) -> String {
        let patterns = [
            #"(?:体重\s*)?(\d+(?:\.\d+)?\s*[-~～至]\s*\d+(?:\.\d+)?\s*(?:kg|公斤))"#,
            #"(?:[><≤≥]\s*\d+(?:\.\d+)?\s*(?:kg|公斤))"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
               let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let range = Range(match.range, in: text) {
                return String(text[range])
                    .replacingOccurrences(of: "体重", with: "")
                    .replacingOccurrences(of: "公斤", with: "kg")
                    .replacingOccurrences(of: " ", with: "")
            }
        }
        return ""
    }

    private static func extractBrand(from text: String) -> String {
        let knownBrands: [(keyword: String, label: String)] = [
            ("Zoetis", "硕腾 Zoetis"), ("硕腾", "硕腾 Zoetis"),
            ("Boehringer", "勃林格殷格翰"), ("勃林格", "勃林格殷格翰"),
            ("Elanco", "礼蓝 Elanco"), ("礼蓝", "礼蓝 Elanco"), ("拜耳", "礼蓝/拜耳"),
            ("MSD", "默沙东 MSD"), ("默沙东", "默沙东 MSD"),
            ("Virbac", "维克 Virbac"), ("维克", "维克 Virbac"),
            ("海正", "海正动保"), ("瑞普", "瑞普生物"), ("普莱柯", "普莱柯")
        ]
        for entry in knownBrands where text.localizedCaseInsensitiveContains(entry.keyword) {
            return entry.label
        }
        if let labeled = extractLabeledSegment(keys: ["生产企业", "制造商", "出品", "品牌"], from: text), !labeled.isEmpty {
            return labeled
        }
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if (trimmed.contains("药业") || trimmed.contains("制药") || trimmed.contains("动保") || trimmed.contains("生物科技")) && trimmed.count <= 26 {
                return trimmed
            }
        }
        return ""
    }

    private static func extractProminentProductTitle(from boxes: [TextBox]) -> String {
        if let explicit = extractLabeledSegment(keys: ["商品名", "产品名称", "药品名称", "通用名称"], from: boxes.map(\.normalized).joined(separator: "\n")),
           !explicit.isEmpty {
            return explicit
        }

        let skipWords = ["兽用", "处方药", "非处方药", "OTC", "国药准字", "兽药字", "批准文号", "说明书", "注意事项", "贮藏", "有效期", "生产日期", "净含量", "规格", "生产企业"]
        let candidates = boxes
            .filter { box in
                let t = box.normalized.trimmingCharacters(in: .whitespacesAndNewlines)
                guard t.count >= 2 && t.count <= 20 else { return false }
                guard !skipWords.contains(where: { t.localizedCaseInsensitiveContains($0) }) else { return false }
                // 跳过纯数字或纯规格
                return t.rangeOfCharacter(from: .letters) != nil || containsCJK(t)
            }
            .sorted { $0.box.height > $1.box.height }

        return candidates.first?.text ?? ""
    }

    private static func extractDosageAndFrequency(from text: String) -> (dosage: String, frequency: String) {
        var dosage = ""
        var frequency = ""

        if let freqRegex = try? NSRegularExpression(pattern: #"(?:每|一)(?:日|天)\s*\d+(?:-\d+)?\s*次|每\s*\d+\s*(?:小时|天|周|月)\s*1\s*次"#),
           let match = freqRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let r = Range(match.range, in: text) {
            frequency = String(text[r]).replacingOccurrences(of: " ", with: "")
        }

        if let doseRegex = try? NSRegularExpression(pattern: #"(?:每次|一次|口服|外用)\s*(\d+(?:\.\d+)?(?:-\d+(?:\.\d+)?)?\s*(?:片|粒|支|袋|包|滴|丸|ml|mL|mg))"#),
           let match = doseRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let r = Range(match.range(at: 1), in: text) {
            dosage = String(text[r]).replacingOccurrences(of: " ", with: "")
        }

        return (dosage, frequency)
    }

    private static func extractSingleUnitFallback(from spec: String) -> String {
        guard !spec.isEmpty else { return "" }
        if spec.contains("支") || spec.contains("滴管") { return "1支" }
        if spec.contains("粒") { return "1粒" }
        if spec.contains("片") { return "1片" }
        if spec.contains("袋") || spec.contains("包") { return "1袋" }
        return ""
    }

    private static func extractLabeledSegment(keys: [String], from text: String) -> String? {
        for key in keys {
            let escaped = NSRegularExpression.escapedPattern(for: key)
            let pattern = "\(escaped)\\s*[:：]\\s*([^\\n]+)"
            if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
               let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let r = Range(match.range(at: 1), in: text) {
                let val = String(text[r])
                    .trimmingCharacters(in: CharacterSet(charactersIn: " 。；;，,\t\n"))
                if !val.isEmpty && val.count <= 32 {
                    return val
                }
            }
        }
        return nil
    }

    private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }

    private static func normalizeOCRText(_ input: String) -> String {
        var s = input
        let replacements: [(String, String)] = [
            ("：", ":"),
            ("％", "%"),
            ("×", "×"),
            ("　", " "),
            ("规洛", "规格"),
            ("规恪", "规格"),
            ("用去", "用法"),
            ("剂星", "剂量"),
            ("体熏", "体重")
        ]
        for (old, new) in replacements {
            s = s.replacingOccurrences(of: old, with: new)
        }
        return s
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

    private static func cgOrientation(from uiOrientation: UIImage.Orientation) -> CGImagePropertyOrientation {
        switch uiOrientation {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .upMirrored: return .upMirrored
        case .downMirrored: return .downMirrored
        case .leftMirrored: return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }
}
