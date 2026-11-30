import Foundation
import ImageIO
import SwiftUI
import UIKit
import Vision

/// 包装成分表离线 OCR 识别结果
struct NutritionOCRResult {
    var proteinPct: Double?
    var fatPct: Double?
    var fiberPct: Double?
    var ashPct: Double?
    var moisturePct: Double?
    var kcalPer100g: Double?
    var isDryMatterBasis: Bool = false
    var suggestedName: String?
    var suggestedSuitability: FoodSuitability?
    var suggestedCategory: FoodCategory?
    var rawText: String = ""

    var matchedNutrientCount: Int {
        [proteinPct, fatPct, fiberPct, ashPct, moisturePct].compactMap { $0 }.count
    }

    var hasAnyMatch: Bool {
        matchedNutrientCount > 0 || kcalPer100g != nil
    }
}

/// 基于 Apple Vision 的本地离线包装营养成分表识别与解析器
enum NutritionLabelOCR {

    private struct TextBox {
        let text: String
        let normalized: String
        let box: CGRect

        var midX: CGFloat { box.midX }
        var midY: CGFloat { box.midY }
    }

    static func recognize(image: UIImage) async throws -> NutritionOCRResult {
        guard let cgImage = normalizedCGImage(from: image) else {
            return NutritionOCRResult()
        }

        return try await Task.detached(priority: .userInitiated) {
            let baseOrientation = cgOrientation(from: image.imageOrientation)
            var bestResult = try parseImage(cgImage, orientation: baseOrientation)

            // 包装袋常横拍/倒拍，若首方向识别到的营养字段不足 3 项，自动尝试其余旋转方向取最优结果
            if bestResult.matchedNutrientCount < 3 {
                let candidateOrientations: [CGImagePropertyOrientation] = [.up, .left, .right, .down]
                    .filter { $0 != baseOrientation }

                for orientation in candidateOrientations {
                    if let candidate = try? parseImage(cgImage, orientation: orientation),
                       score(candidate) > score(bestResult) {
                        bestResult = candidate
                        if bestResult.matchedNutrientCount >= 5 {
                            break
                        }
                    }
                }
            }

            return bestResult
        }.value
    }

    // MARK: - Vision Request & Orientation Scoring

    private static func score(_ result: NutritionOCRResult) -> Int {
        var total = result.matchedNutrientCount * 10
        if result.kcalPer100g != nil { total += 5 }
        if result.isDryMatterBasis { total += 3 }
        if result.suggestedSuitability != nil { total += 2 }
        return total
    }

    private static func parseImage(_ cgImage: CGImage, orientation: CGImagePropertyOrientation) throws -> NutritionOCRResult {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.012

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        try handler.perform([request])

        let observations = request.results ?? []
        let boxes: [TextBox] = observations.compactMap { obs in
            guard let candidate = obs.topCandidates(1).first else { return nil }
            let raw = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return nil }
            return TextBox(text: raw, normalized: normalizeOCRText(raw), box: obs.boundingBox)
        }

        return parseTextBoxes(boxes)
    }

    // MARK: - Label Parsing

    private static func parseTextBoxes(_ boxes: [TextBox]) -> NutritionOCRResult {
        var result = NutritionOCRResult()

        // 按视觉阅读顺序（从上到下、从左到右）排序，Vision 坐标系 y=1 在顶部
        let sorted = boxes.sorted { lhs, rhs in
            if abs(lhs.midY - rhs.midY) > 0.025 {
                return lhs.midY > rhs.midY
            }
            return lhs.box.minX < rhs.box.minX
        }
        result.rawText = sorted.map(\.text).joined(separator: "\n")
        let fullNormalized = sorted.map(\.normalized).joined(separator: "\n")

        // 1. 识别主要营养占比
        result.proteinPct = extractNutrient(
            keywords: ["粗蛋白", "蛋白质", "Crude Protein", "Protein"],
            range: 0.1...95.0,
            boxes: sorted
        )
        result.fatPct = extractNutrient(
            keywords: ["粗脂肪", "脂肪", "Crude Fat", "Fat"],
            range: 0.1...80.0,
            boxes: sorted
        )
        result.fiberPct = extractNutrient(
            keywords: ["粗纤维", "膳食纤维", "Crude Fiber", "Fiber"],
            range: 0.0...40.0,
            boxes: sorted
        )
        result.ashPct = extractNutrient(
            keywords: ["粗灰分", "灰分", "Crude Ash", "Ash"],
            range: 0.0...35.0,
            boxes: sorted
        )
        result.moisturePct = extractNutrient(
            keywords: ["水分", "Moisture"],
            range: 0.0...95.0,
            boxes: sorted
        )

        // 2. 尝试识别代谢能 (kcal/kg 或 kcal/100g)
        result.kcalPer100g = extractEnergyKcalPer100g(from: fullNormalized)

        // 3. 判断是否「以干物质计」
        if fullNormalized.contains("干物质") || fullNormalized.contains("干基") || fullNormalized.contains("Dry Matter") {
            result.isDryMatterBasis = true
        } else if let protein = result.proteinPct, let moisture = result.moisturePct, protein + moisture > 100.0 {
            // 湿基下蛋白与水分不可能超过 100%，常见于主食湿粮包以干物质标注
            result.isDryMatterBasis = true
        }

        // 4. 推测适用物种与品类
        let hasCat = fullNormalized.contains("猫") || fullNormalized.localizedCaseInsensitiveContains("CAT")
        let hasDog = fullNormalized.contains("犬") || fullNormalized.contains("狗") || fullNormalized.localizedCaseInsensitiveContains("DOG")
        if hasDog && !hasCat {
            result.suggestedSuitability = .dog
        } else if hasCat && !hasDog {
            result.suggestedSuitability = .cat
        } else if hasCat && hasDog {
            result.suggestedSuitability = .both
        }

        if fullNormalized.contains("冻干") {
            result.suggestedCategory = .freeze
        } else if (result.moisturePct ?? 0) >= 60
            || fullNormalized.contains("湿粮")
            || fullNormalized.contains("罐头")
            || fullNormalized.contains("主食餐包")
            || fullNormalized.contains("主食包") {
            result.suggestedCategory = .wet
        } else if result.hasAnyMatch {
            result.suggestedCategory = .dry
        }

        // 5. 提取可能的产品标题行
        result.suggestedName = extractProductName(from: sorted)

        return result
    }

    private static func extractNutrient(
        keywords: [String],
        range: ClosedRange<Double>,
        boxes: [TextBox]
    ) -> Double? {
        for (index, box) in boxes.enumerated() {
            for keyword in keywords {
                guard let keywordRange = box.normalized.range(of: keyword, options: .caseInsensitive) else {
                    continue
                }

                // 场景 A：关键词和百分比数字在同一识别行里（截断到下一个指标关键词之前，避免串格）
                let tail = String(box.normalized[keywordRange.upperBound...])
                let boundedTail = trimBeforeNextNutrientKeyword(tail, excluding: keywords)
                if let value = firstNumber(in: boundedTail, allowPercentOnlyHint: false), range.contains(value) {
                    return value
                }

                // 场景 B：表格分格识别时，数值在右侧同一水平行或正下方相邻框内
                let neighborMatches = boxes.enumerated().compactMap { candIndex, cand -> (distance: CGFloat, value: Double)? in
                    guard candIndex != index else { return nil }
                    // 如果候选框本身包含其他营养标签词，优先跳过（避免抓错列）
                    if containsOtherNutrientKeyword(cand.normalized, excluding: keywords) {
                        return nil
                    }
                    guard let value = firstNumber(in: cand.normalized, allowPercentOnlyHint: true), range.contains(value) else {
                        return nil
                    }

                    let sameRow = abs(cand.midY - box.midY) < Swift.max(box.box.height, cand.box.height) * 0.9
                        && cand.box.minX >= box.box.minX - 0.02
                        && (cand.box.minX - box.box.maxX) < 0.22
                    if sameRow {
                        return (distance: abs(cand.box.minX - box.box.maxX), value: value)
                    }

                    let sameColumnBelow = abs(cand.midX - box.midX) < Swift.max(box.box.width, cand.box.width) * 0.85
                        && (box.box.minY - cand.midY) > -0.01
                        && (box.box.minY - cand.midY) < 0.12
                    if sameColumnBelow {
                        return (distance: abs(box.box.minY - cand.midY) + 0.05, value: value)
                    }

                    return nil
                }

                if let best = neighborMatches.min(by: { $0.distance < $1.distance }) {
                    return best.value
                }
            }
        }
        return nil
    }

    private static func trimBeforeNextNutrientKeyword(_ text: String, excluding currentKeywords: [String]) -> String {
        let stops = ["粗蛋白", "粗脂肪", "粗纤维", "粗灰分", "水分", "钙", "总磷", "牛磺酸", "水溶性", "代谢能", "Crude Protein", "Crude Fat", "Crude Fiber", "Crude Ash", "Moisture"]
        var earliest = text.endIndex
        for stop in stops {
            let isCurrentAlias = currentKeywords.contains {
                $0.localizedCaseInsensitiveCompare(stop) == .orderedSame
                    || stop.localizedCaseInsensitiveContains($0)
            }
            if isCurrentAlias { continue }
            if let r = text.range(of: stop, options: .caseInsensitive), r.lowerBound < earliest {
                earliest = r.lowerBound
            }
        }
        return String(text[..<earliest])
    }

    private static func containsOtherNutrientKeyword(_ text: String, excluding currentKeywords: [String]) -> Bool {
        let allKeywords = ["粗蛋白", "粗脂肪", "粗纤维", "粗灰分", "水分", "总磷", "牛磺酸", "钙", "Protein", "Fat", "Fiber", "Ash", "Moisture"]
        return allKeywords.contains { kw in
            let isCurrent = currentKeywords.contains { $0.localizedCaseInsensitiveContains(kw) }
            return !isCurrent && text.localizedCaseInsensitiveContains(kw)
        }
    }

    private static func firstNumber(in text: String, allowPercentOnlyHint: Bool) -> Double? {
        let pattern = allowPercentOnlyHint
            ? #"[≥≤><=:：\s]*([0-9]+(?:\.[0-9]+)?)\s*%"#
            : #"[≥≤><=:：\s]*([0-9]+(?:\.[0-9]+)?)\s*%?"#

        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let numRange = Range(match.range(at: 1), in: text),
           let val = Double(text[numRange]) {
            return val
        }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if allowPercentOnlyHint,
           !trimmed.isEmpty,
           let fallbackRegex = try? NSRegularExpression(pattern: #"^[≥≤><=\s]*([0-9]+(?:\.[0-9]+)?)$"#),
           let match = fallbackRegex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let numRange = Range(match.range(at: 1), in: trimmed) {
            return Double(trimmed[numRange])
        }
        return nil
    }

    private static func extractEnergyKcalPer100g(from text: String) -> Double? {
        let patterns: [(pattern: String, multiplier: Double)] = [
            (#"([0-9]+(?:\.[0-9]+)?)\s*kcal\s*/\s*kg"#, 0.1),
            (#"([0-9]+(?:\.[0-9]+)?)\s*千卡\s*/\s*(?:千克|kg)"#, 0.1),
            (#"([0-9]+(?:\.[0-9]+)?)\s*kcal\s*/\s*100\s*g"#, 1.0),
            (#"([0-9]+(?:\.[0-9]+)?)\s*千卡\s*/\s*100\s*克"#, 1.0),
            (#"([0-9]+(?:\.[0-9]+)?)\s*kJ\s*/\s*100\s*g"#, 1.0 / 4.184),
        ]
        for entry in patterns {
            if let regex = try? NSRegularExpression(pattern: entry.pattern, options: .caseInsensitive),
               let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let range = Range(match.range(at: 1), in: text),
               let value = Double(text[range]) {
                let converted = value * entry.multiplier
                if (10.0...900.0).contains(converted) {
                    return converted
                }
            }
        }
        return nil
    }

    private static func extractProductName(from boxes: [TextBox]) -> String? {
        let titleKeywords = ["全价", "主食", "猫粮", "狗粮", "犬粮", "猫罐", "犬罐", "冻干"]
        for box in boxes {
            let clean = box.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard clean.count >= 3 && clean.count <= 26 else { continue }
            if clean.contains("保证值") || clean.contains("原料") || clean.contains("喂食") || clean.contains("生产") {
                continue
            }
            if titleKeywords.contains(where: { clean.contains($0) }) {
                return clean
            }
        }
        return nil
    }

    // MARK: - OCR Text Normalization

    private static func normalizeOCRText(_ input: String) -> String {
        var s = input
        let replacements: [(String, String)] = [
            ("％", "%"),
            ("：", ":"),
            ("＞", ">"),
            ("＜", "<"),
            ("≥", ">="),
            ("≤", "<="),
            ("，", "."),
            ("粗蛋自", "粗蛋白"),
            ("租蛋白", "粗蛋白"),
            ("粗蛋白质", "粗蛋白"),
            ("粗脂防", "粗脂肪"),
            ("租脂肪", "粗脂肪"),
            ("粗纤維", "粗纤维"),
            ("租纤维", "粗纤维"),
            ("粗灰份", "粗灰分"),
            ("租灰分", "粗灰分"),
            ("水份", "水分"),
            ("于物质", "干物质"),
            ("千物质", "干物质"),
        ]
        for (old, new) in replacements {
            s = s.replacingOccurrences(of: old, with: new)
        }
        // 清理数字中间被 OCR 误拆出的小数点空格，如 "45 . 0" -> "45.0"
        if let regex = try? NSRegularExpression(pattern: #"(\d)\s*[,\.]\s*(\d)"#) {
            let range = NSRange(s.startIndex..., in: s)
            s = regex.stringByReplacingMatches(in: s, range: range, withTemplate: "$1.$2")
        }
        return s
    }

    // MARK: - Image Orientation Helpers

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

/// 包装系统相机拍照选择器
struct CameraImagePicker: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let onImageCaptured: (UIImage) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let parent: CameraImagePicker

        init(parent: CameraImagePicker) {
            self.parent = parent
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage {
                parent.onImageCaptured(image)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
