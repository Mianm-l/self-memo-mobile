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

    /// 没识别出数值的营养项名称，用于提示用户这几项保留的是原值、需要手动核对
    var missingNutrientLabels: [String] {
        var names: [String] = []
        if proteinPct == nil { names.append("粗蛋白") }
        if fatPct == nil { names.append("粗脂肪") }
        if fiberPct == nil { names.append("粗纤维") }
        if ashPct == nil { names.append("粗灰分") }
        if moisturePct == nil { names.append("水分") }
        return names
    }
}

/// 保证值表里需要提取的五项营养指标
private enum NutritionLabelKind: CaseIterable {
    case protein
    case fat
    case fiber
    case ash
    case moisture

    /// 取值合理区间，超出视为串位或误读
    var valueRange: ClosedRange<Double> {
        switch self {
        case .protein: return 0.1...95.0
        case .fat: return 0.1...80.0
        case .fiber: return 0.0...40.0
        case .ash: return 0.0...35.0
        case .moisture: return 0.0...95.0
        }
    }

    /// 标签匹配式：兼容繁体与常见形近误读（粗灰份/租纤维/水份…）。
    /// 三字词允许任一字误读，但要求至少两字对得上，「粗纤维」不会被当成「粗灰分」；
    /// 英文限定整词，避免命中 squash/fatty；单独出现的「蛋白质」「脂肪」「灰分」要求前面不紧挨其他汉字，
    /// 以免把「动物蛋白质」「鸡脂肪」这类原料描述当成保证值
    var labelPattern: String {
        switch self {
        case .protein:
            return #"[粗租杻祖组]\s*(?:[蛋旦]\s*[白自日目柏]|\p{Script=Han}\s*[白自日目柏]|[蛋旦]\s*\p{Script=Han})\s*质?|(?<!\p{Script=Han})[蛋旦]\s*[白自日目柏]\s*质|crude\s*protein|(?<![A-Za-z])proteins?(?![A-Za-z])"#
        case .fat:
            return #"[粗租杻祖组]\s*(?:[脂腊]\s*[肪防方坊房]|\p{Script=Han}\s*[肪防方坊房]|[脂腊]\s*\p{Script=Han})|(?<!\p{Script=Han})脂肪|crude\s*fats?(?![A-Za-z])|(?<![A-Za-z])fats?(?![A-Za-z])"#
        case .fiber:
            return #"[粗租杻祖组]\s*(?:[纤钎扦忏迁先纖]\s*[维推雉唯谁堆准淮維雄]|\p{Script=Han}\s*[维推雉唯谁堆准淮維雄]|[纤钎扦忏迁先纖]\s*\p{Script=Han})|膳\s*食\s*[纤钎扦忏迁先纖]\s*[维推雉唯谁堆准淮維雄]|crude\s*fib(?:er|re)s?(?![A-Za-z])|(?<![A-Za-z])fib(?:er|re)s?(?![A-Za-z])"#
        case .ash:
            return #"[粗租杻祖组总]\s*(?:[灰友厌厭反]\s*[分份兮芬公]|\p{Script=Han}\s*[分份兮芬公]|[灰友厌厭反]\s*\p{Script=Han})|(?<!\p{Script=Han})[灰友厌厭反]\s*[分份兮芬公]|crude\s*ash(?![A-Za-z])|(?<![A-Za-z])ash(?![A-Za-z])"#
        case .moisture:
            return #"[水永氺氷冰木]\s*[分份兮芬公今令]|moisture|moist(?![A-Za-z])"#
        }
    }
}

/// 基于 Apple Vision 的本地离线包装营养成分表识别与解析器
enum NutritionLabelOCR {

    /// OCR 文本中的一行（单行观测，或多行观测按行拆出的一行）
    private struct TextBox {
        /// 单行文本，保留原始字符与首尾空白，便于下标与 Vision 的子串框对齐
        let text: String
        let normalized: String
        /// 该行在图中的归一化框（Vision 坐标系，y=1 在顶部）
        let box: CGRect
        /// 是否为多行观测按行高切出的一行。这类行的横向范围只是整条观测的宽度，并不贴合本行文字，
        /// 拿不到精确子串框时不能据此判断词元的左右关系
        let isSubLine: Bool
        /// 行首（忽略空白）是否为文字
        let startsWithLetter: Bool
        /// Vision 的子串精确框，接口不可用或结果不可信时返回 nil
        private let exactBoxProvider: ((NSRange) -> CGRect?)?
        /// 逐 UTF-16 单元的版面宽度前缀和，用于按字宽比例估算子串横向位置
        private let widthPrefix: [CGFloat]
        /// 首尾非空白字符的单元区间
        private let contentUnits: Range<Int>
        /// 文字高度上限：到相邻行（横向重叠的框）的距离的 0.7 倍，全部行就位后由外部填入
        var heightCap: CGFloat = .greatestFiniteMagnitude

        var midX: CGFloat { box.midX }
        var midY: CGFloat { box.midY }

        /// 版面宽度单位：汉字/全角记 1，数字字母约 0.55，百分号 0.9，空白 0.3
        private static func unitWidth(_ unit: UInt16) -> CGFloat {
            switch unit {
            case 0...0x20: return 0.3
            case 0x25: return 0.9
            case 0x2E80...0xFFFF: return 1.0
            default: return 0.55
            }
        }

        init(text: String, box: CGRect, isSubLine: Bool, exactBoxProvider: ((NSRange) -> CGRect?)? = nil) {
            let unitCount = text.utf16.count
            var prefix: [CGFloat] = []
            prefix.reserveCapacity(unitCount + 1)
            prefix.append(0)
            var firstContent = unitCount
            var lastContent = 0
            for (index, unit) in text.utf16.enumerated() {
                prefix.append(prefix[index] + TextBox.unitWidth(unit))
                if unit > 0x20 {
                    firstContent = Swift.min(firstContent, index)
                    lastContent = index + 1
                }
            }

            self.text = text
            self.normalized = NutritionLabelOCR.normalizeOCRText(text)
            self.box = box
            self.isSubLine = isSubLine
            self.startsWithLetter = text.first(where: { !$0.isWhitespace })?.isLetter == true
            self.exactBoxProvider = exactBoxProvider
            self.widthPrefix = prefix
            self.contentUnits = firstContent < lastContent ? firstContent..<lastContent : 0..<unitCount
        }

        /// 词元的框。横向范围来自精确子串框或按字宽估算，isExact 表示横向位置可信。
        /// 纵向范围：多行观测拆出的行，子串框确实落在本行内时直接采用；单行观测里的词元必然在同一行文字上，
        /// 纵向位置以整行的框为准、只借用子串框的高度：整行的框会随照片倾斜变高，直接用它会把上下相邻两行也当成同一行
        func frame(of range: NSRange) -> (xMin: CGFloat, xMax: CGFloat, isExact: Bool, yMin: CGFloat, yMax: CGFloat) {
            let unitCount = text.utf16.count
            let coversContent = range.location <= contentUnits.lowerBound && NSMaxRange(range) >= contentUnits.upperBound
            if !isSubLine, coversContent, range.length == unitCount {
                return (box.minX, box.maxX, true, box.minY, box.maxY)
            }
            // 接口若对任意子串都回整行框，说明不能用于行内定位，改走估算
            if let rect = exactBoxProvider?(range),
               rect.width > 0,
               rect.minX >= box.minX - 0.02,
               rect.maxX <= box.maxX + 0.02,
               coversContent || rect.width <= box.width * 0.92 {
                var yMin = box.minY
                var yMax = box.maxY
                if rect.height > 0, rect.height <= box.height * 1.5 {
                    if isSubLine {
                        if rect.minY >= box.minY - box.height * 0.35, rect.maxY <= box.maxY + box.height * 0.35 {
                            yMin = rect.minY
                            yMax = rect.maxY
                        }
                    } else {
                        let height = Swift.min(rect.height, box.height)
                        yMin = box.midY - height / 2
                        yMax = box.midY + height / 2
                    }
                }
                return (Swift.max(rect.minX, box.minX), Swift.min(rect.maxX, box.maxX), true, yMin, yMax)
            }

            let contentWidth = widthPrefix[contentUnits.upperBound] - widthPrefix[contentUnits.lowerBound]
            guard contentWidth > 0 else { return (box.minX, box.maxX, false, box.minY, box.maxY) }
            let start = Swift.max(0, Swift.min(range.location, unitCount))
            let end = Swift.max(0, Swift.min(NSMaxRange(range), unitCount))
            return (
                box.minX + box.width * (widthPrefix[start] - widthPrefix[contentUnits.lowerBound]) / contentWidth,
                box.minX + box.width * (widthPrefix[end] - widthPrefix[contentUnits.lowerBound]) / contentWidth,
                false,
                box.minY,
                box.maxY
            )
        }
    }

    /// 行内的一个词元：营养标签、其他词语（归属隔断）或数字，带横向位置
    private struct OCRToken {
        enum Kind: Equatable {
            case nutrient(NutritionLabelKind)
            case barrier
            case number
        }

        let kind: Kind
        let value: Double?
        /// 数字后紧跟 kcal/kJ 等能量单位，不能当作百分比
        let isEnergy: Bool
        /// 数字后紧跟百分号
        let isPercent: Bool
        let xMin: CGFloat
        let xMax: CGFloat
        let yMin: CGFloat
        let yMax: CGFloat
        /// 所属视觉行自上而下的序号，同分时取先出现者
        let order: Int
        /// 在所属文本行里的起始下标，即行内从左到右的次序
        let textOffset: Int
        /// 横向位置是否可信（精确子串框，或整行就是这个词元），不可信时只按阅读顺序归属
        let isPositionReliable: Bool

        var midX: CGFloat { (xMin + xMax) / 2 }
        var midY: CGFloat { (yMin + yMax) / 2 }
        var width: CGFloat { xMax - xMin }
        var height: CGFloat { yMax - yMin }

        /// 是否与另一词元处在同一视觉行
        func isOnRow(with other: OCRToken) -> Bool {
            abs(midY - other.midY) <= Swift.min(height, other.height) * 0.9 + 0.001
        }
    }

    /// 某个营养标签配到的数值候选
    private struct NutrientCandidate {
        let kind: NutritionLabelKind
        let value: Double
        let midY: CGFloat
        let height: CGFloat
        let order: Int
        /// 0 = 按行列版面配对；1 = 数字紧贴标签左侧的兜底配对
        let priority: Int
    }

    /// 一条 Vision 观测：整段文字、整体框，以及取子串精确框的接口
    private struct TextObservation {
        let text: String
        let box: CGRect
        let exactBox: (NSRange) -> CGRect?
    }

    /// 单次解析内复用的正则集合
    private struct RegexSet {
        let labels: [(kind: NutritionLabelKind, regex: NSRegularExpression)]
        let number: NSRegularExpression?
        let word: NSRegularExpression?

        init() {
            labels = NutritionLabelKind.allCases.compactMap { kind in
                guard let regex = try? NSRegularExpression(pattern: kind.labelPattern, options: .caseInsensitive) else { return nil }
                return (kind, regex)
            }
            // 数字兼容 OCR 把 0/1/5/8 认成 O/l/S/B；小数点兼容逗号、全角与间隔号
            number = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9.,，．])([0-9OoIlSsBb]+)(?:\s*([.,，．·])\s*([0-9OoIlSsBb]+))?"#)
            word = try? NSRegularExpression(pattern: #"\p{Script=Han}+|[A-Za-z]+"#)
        }
    }

    /// 夹在标签与数字之间、不改变归属的修饰词，不算隔断
    private static let chineseModifierWords: Set<String> = [
        "干物质", "以干物质计", "干基", "最低", "最高", "最小", "最大", "不低于", "不高于",
        "不少于", "不超过", "不大于", "至少", "以上", "以下", "含量", "实测", "为", "约", "含", "达", "达到"
    ]
    private static let latinModifierWords: Set<String> = [
        "min", "max", "minimum", "maximum", "content", "contents", "basis", "matter", "dry", "dmb", "dm",
        "not", "less", "more", "than", "no", "up", "to", "of", "as", "fed", "least", "most"
    ]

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

        var observations: [TextObservation] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let raw = candidate.string
            guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            observations.append(
                TextObservation(text: raw, box: observation.boundingBox) { range in
                    // 接口返回的是带四个角点的矩形观测，这里只取它的外接框
                    guard let swiftRange = Range(range, in: raw), let rect = try? candidate.boundingBox(for: swiftRange)?.boundingBox else {
                        return nil
                    }
                    return rect
                }
            )
        }

        return parseTextBoxes(observations)
    }

    // MARK: - Label Parsing

    /// 照片倾斜时同一行里离得越远的词元竖向偏移越大，竖排表的数值会「串」到相邻一行。
    /// 逐个用候选斜率把版面摆平后配对；斜率为 0 的排第一，后面的候选要有明确的证据才取代它
    private static let skewCandidates: [CGFloat] = [
        0, 0.035, -0.035, 0.07, -0.07, 0.105, -0.105, 0.14, -0.14, 0.18, -0.18, 0.22, -0.22,
    ]

    /// 把一个框按给定斜率「摆平」：y 随 x 平移；旋转会让外接框多出 宽×斜率 的高度，一并扣掉
    private static func flattened(_ rect: CGRect, slope: CGFloat) -> CGRect {
        guard slope != 0 else { return rect }
        let height = rect.height - Swift.min(rect.width * Swift.abs(slope), rect.height * 0.6)
        return CGRect(x: rect.minX, y: rect.midY + slope * (0.5 - rect.midX) - height / 2, width: rect.width, height: height)
    }

    private static func parseTextBoxes(_ observations: [TextObservation]) -> NutritionOCRResult {
        var result = NutritionOCRResult()

        // 1. 按版面把营养标签与数字配对，识别主要营养占比
        let regex = RegexSet()
        var bestRows: [[TextBox]] = []
        var bestValues: [NutritionLabelKind: Double] = [:]
        var bestKinds = -1
        for slope in skewCandidates {
            var boxes = observations.flatMap { observation in
                makeTextBoxes(text: observation.text, box: flattened(observation.box, slope: slope)) { range in
                    observation.exactBox(range).map { flattened($0, slope: slope) }
                }
            }
            // 文字不可能比到相邻行的距离还高：整行被识别成一个框、又拿不到子串框时，框随倾斜变高，以此封顶
            for i in boxes.indices {
                var gap = CGFloat.greatestFiniteMagnitude
                for (j, other) in boxes.enumerated() where j != i {
                    let overlap = Swift.min(boxes[i].box.maxX, other.box.maxX) - Swift.max(boxes[i].box.minX, other.box.minX)
                    let distance = abs(boxes[i].midY - other.midY)
                    if overlap >= 0.2 * Swift.min(boxes[i].box.width, other.box.width),
                       distance >= 0.25 * Swift.min(boxes[i].box.height, other.box.height) {
                        gap = Swift.min(gap, distance)
                    }
                }
                boxes[i].heightCap = gap * 0.7
            }

            let rows = readingRows(boxes)
            // 词元的 order 记的是视觉行序号，同一行里的多个观测共用
            var tokens: [OCRToken] = []
            for (rowIndex, row) in rows.enumerated() {
                for box in row {
                    tokens.append(contentsOf: tokenize(box, order: rowIndex, regex: regex, slope: slope))
                }
            }
            let values = resolveNutrientValues(tokens)
            // 后面的候选斜率要有明确的证据才取代已选中的：配上的营养项更多，或视觉行少了两行以上
            // （标签与数值分属两个框、照片倾斜时两者会错开成两行）；只少一行不算，那可能只是把两行并到了一起
            if bestKinds < 0 || values.count > bestKinds || rows.count <= bestRows.count - 2 {
                bestKinds = values.count
                bestRows = rows
                bestValues = values
            }
        }
        let sorted = bestRows.flatMap { $0 }
        result.rawText = sorted.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: "\n")
        let fullNormalized = sorted.map(\.normalized).joined(separator: "\n")

        result.proteinPct = bestValues[.protein]
        result.fatPct = bestValues[.fat]
        result.fiberPct = bestValues[.fiber]
        result.ashPct = bestValues[.ash]
        result.moisturePct = bestValues[.moisture]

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

    /// 阅读顺序：先按行高的一半聚类成视觉行（从上到下），行内再从左到右
    private static func readingRows(_ boxes: [TextBox]) -> [[TextBox]] {
        let sortedByY = boxes.sorted { lhs, rhs in
            if lhs.midY != rhs.midY { return lhs.midY > rhs.midY }
            return lhs.box.minX < rhs.box.minX
        }
        let heights = sortedByY.map(\.box.height).sorted()
        let medianHeight = heights.isEmpty ? 0.012 : heights[heights.count / 2]
        let tolerance = Swift.max(medianHeight * 0.5, 0.004)

        var rows: [[TextBox]] = []
        for box in sortedByY {
            if let anchor = rows.last?.first, abs(anchor.midY - box.midY) <= tolerance {
                rows[rows.count - 1].append(box)
            } else {
                rows.append([box])
            }
        }
        return rows.map { row in
            row.sorted { lhs, rhs in
                // 拆出的行不知左右位置：同一视觉行里按「文字行在前、数字行在后」排（标签在数值左边的常规写法），
                // 其余情况按横向位置
                if (lhs.isSubLine || rhs.isSubLine), lhs.startsWithLetter != rhs.startsWithLetter {
                    return lhs.startsWithLetter
                }
                return lhs.box.minX < rhs.box.minX
            }
        }
    }

    /// 一条 Vision 观测可能含多行文本：按行拆成独立 TextBox，多行时按行高估算各行纵向位置
    private static func makeTextBoxes(
        text rawText: String,
        box fullBox: CGRect,
        exactBox: @escaping (NSRange) -> CGRect?
    ) -> [TextBox] {
        var lineRanges: [NSRange] = []
        var rest = rawText.startIndex..<rawText.endIndex
        while let newline = rawText[rest].firstIndex(of: "\n") {
            lineRanges.append(NSRange(rest.lowerBound..<newline, in: rawText))
            rest = rawText.index(after: newline)..<rawText.endIndex
        }
        lineRanges.append(NSRange(rest, in: rawText))
        lineRanges.removeAll { lineRange in
            guard let swiftRange = Range(lineRange, in: rawText) else { return true }
            return rawText[swiftRange].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !lineRanges.isEmpty else { return [] }

        let isSubLine = lineRanges.count > 1
        let lineHeight = fullBox.height / CGFloat(lineRanges.count)
        var result: [TextBox] = []
        for (index, lineRange) in lineRanges.enumerated() {
            guard let swiftRange = Range(lineRange, in: rawText) else { continue }
            let top = fullBox.maxY - lineHeight * CGFloat(index)
            let lineBox = CGRect(x: fullBox.minX, y: top - lineHeight, width: fullBox.width, height: lineHeight)
            result.append(
                TextBox(text: String(rawText[swiftRange]), box: lineBox, isSubLine: isSubLine) { localRange in
                    let fullRange = NSRange(location: lineRange.location + localRange.location, length: localRange.length)
                    guard let rect = exactBox(fullRange) else { return nil }
                    // 多行观测里要求子串框落在本行的横向带内，否则 Vision 给的位置不可信
                    guard rect.midY >= lineBox.minY - lineHeight * 0.5, rect.midY <= lineBox.maxY + lineHeight * 0.5 else { return nil }
                    return rect
                }
            )
        }
        return result
    }

    // MARK: - Tokenizing

    /// 把一行文本拆成带横向位置的词元：营养标签、数字，以及其他词语（归属隔断），按行内从左到右排序
    private static func tokenize(_ box: TextBox, order: Int, regex: RegexSet, slope: CGFloat) -> [OCRToken] {
        let text = box.text
        guard !text.isEmpty else { return [] }

        // 标签重叠时只保留最长者（如 Crude Protein 与 Protein）
        var labels: [(kind: NutritionLabelKind, range: NSRange)] = []
        for entry in regex.labels {
            for match in allMatches(entry.regex, in: text) {
                labels.append((entry.kind, match.range))
            }
        }
        labels.sort { $0.range.location < $1.range.location }
        var keptLabels: [(kind: NutritionLabelKind, range: NSRange)] = []
        for label in labels {
            if let last = keptLabels.last, NSMaxRange(last.range) > label.range.location {
                if label.range.length > last.range.length {
                    keptLabels[keptLabels.count - 1] = label
                }
                continue
            }
            keptLabels.append(label)
        }

        var tokens: [OCRToken] = []
        for label in keptLabels {
            tokens.append(
                makeToken(
                    .nutrient(label.kind), value: nil, isEnergy: false, isPercent: false, range: label.range, in: box, order: order, slope: slope
                )
            )
        }

        if let numberRegex = regex.number {
            for match in allMatches(numberRegex, in: text) {
                let isEnergy = hasEnergyUnit(in: text, after: NSMaxRange(match.range))
                let isPercent = hasPercentSign(in: text, after: NSMaxRange(match.range))
                guard let value = parseNumber(in: text, match: match, followedByPercent: isPercent) else { continue }
                tokens.append(
                    makeToken(
                        .number, value: value, isEnergy: isEnergy, isPercent: isPercent, range: match.range, in: box, order: order, slope: slope
                    )
                )
            }
        }

        if let wordRegex = regex.word {
            for match in allMatches(wordRegex, in: text) {
                let range = match.range
                let overlapsLabel = keptLabels.contains { NSMaxRange($0.range) > range.location && NSMaxRange(range) > $0.range.location }
                guard !overlapsLabel, let word = substring(of: text, range: range), !isIgnorableWord(word) else { continue }
                tokens.append(
                    makeToken(.barrier, value: nil, isEnergy: false, isPercent: false, range: range, in: box, order: order, slope: slope)
                )
            }
        }
        return tokens.sorted { $0.textOffset < $1.textOffset }
    }

    private static func makeToken(
        _ kind: OCRToken.Kind,
        value: Double?,
        isEnergy: Bool,
        isPercent: Bool,
        range: NSRange,
        in box: TextBox,
        order: Int,
        slope: CGFloat
    ) -> OCRToken {
        let frame = box.frame(of: range)
        // 旋转后的外接框比文字本身高（多出 宽×斜率），扣掉后行内判定的容差才不会被放宽
        let inflation = Swift.min(
            (frame.isExact ? frame.xMax - frame.xMin : box.box.width) * Swift.abs(slope),
            (frame.yMax - frame.yMin) * 0.4
        )
        // 文字不可能比到相邻行的距离还高，以此封顶
        let height = Swift.min(frame.yMax - frame.yMin - inflation, box.heightCap)
        let mid = (frame.yMin + frame.yMax) / 2
        return OCRToken(
            kind: kind,
            value: value,
            isEnergy: isEnergy,
            isPercent: isPercent,
            xMin: frame.xMin,
            xMax: frame.xMax,
            yMin: mid - height / 2,
            yMax: mid + height / 2,
            order: order,
            textOffset: range.location,
            isPositionReliable: frame.isExact || !box.isSubLine
        )
    }

    /// 解析数字匹配；OCR 常把 0/1/5/8 认成 O/l/S/B，在数字上下文里按形近还原
    private static func parseNumber(in text: String, match: NSTextCheckingResult, followedByPercent: Bool) -> Double? {
        guard match.numberOfRanges >= 4,
              let integerText = substring(of: text, range: match.range(at: 1)) else { return nil }
        // 必须在还原之前就含有真正的数字，否则 liver / salmon / oil 这类英文词会被当成数字；
        // 唯一例外是后面紧跟百分号的（如 ≤S.O%，S、O 都是 5、0 的误读）
        var hasRealDigit = integerText.contains { $0.isNumber }
        let integerPart = normalizeDigits(integerText)
        var fractionPart: String?
        var separator: Character?
        if match.range(at: 2).location != NSNotFound,
           let separatorText = substring(of: text, range: match.range(at: 2)),
           let fractionText = substring(of: text, range: match.range(at: 3)) {
            separator = separatorText.first
            fractionPart = normalizeDigits(fractionText)
            hasRealDigit = hasRealDigit || fractionText.contains { $0.isNumber }
        }
        guard hasRealDigit || followedByPercent else { return nil }
        if let fraction = fractionPart {
            // 1~3 位整数 + 逗号 + 恰好 3 位小数，按千分位理解（如 3,850）
            if let separator, separator == "," || separator == "，", integerPart.count <= 3, fraction.count == 3 {
                return Double(integerPart + fraction)
            }
            return Double("\(integerPart).\(fraction)")
        }
        return Double(integerPart)
    }

    private static func normalizeDigits(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "O", "o": result.append("0")
            case "I", "l": result.append("1")
            case "S", "s": result.append("5")
            case "B", "b": result.append("8")
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    /// 数字后面紧跟能量单位（kcal/kJ/千卡/千焦）时不能当作百分比
    private static func hasEnergyUnit(in text: String, after location: Int) -> Bool {
        let units = Array(text.utf16)
        guard location < units.count else { return false }
        let tail = String(decoding: units[location...], as: UTF16.self)
            .trimmingCharacters(in: .whitespaces)
            .lowercased()
        return ["kcal", "kj", "千卡", "千焦", "cal"].contains { tail.hasPrefix($0) }
    }

    /// 数字后面是否紧跟百分号
    private static func hasPercentSign(in text: String, after location: Int) -> Bool {
        let units = Array(text.utf16)
        var index = location
        while index < units.count, units[index] == 32 || units[index] == 9 {
            index += 1
        }
        guard index < units.count else { return false }
        return units[index] == 0x25 || units[index] == 0xFF05
    }

    /// 修饰词（min/max/干物质…）与单个拉丁字母（单位、维生素编号）不算归属隔断
    private static func isIgnorableWord(_ word: String) -> Bool {
        if word.first?.isASCII == true {
            return word.count < 2 || latinModifierWords.contains(word.lowercased())
        }
        return chineseModifierWords.contains(word)
    }

    private static func allMatches(_ regex: NSRegularExpression, in text: String) -> [NSTextCheckingResult] {
        regex.matches(in: text, range: NSRange(location: 0, length: text.utf16.count))
    }

    private static func substring(of text: String, range: NSRange) -> String? {
        guard let swiftRange = Range(range, in: text) else { return nil }
        return String(text[swiftRange])
    }

    private static func nutrientKind(of token: OCRToken) -> NutritionLabelKind? {
        if case .nutrient(let kind) = token.kind { return kind }
        return nil
    }

    // MARK: - Pairing

    /// 把营养标签与数字按版面归属配对，再为每项挑一个最可信的值。依次尝试：
    /// 同一行内标签右侧的数字（阅读顺序）→ 紧贴标签左侧的数字（如宣传语「45%粗蛋白」，仅作兜底）
    /// → 标签所在行右侧没有数字时，到表头正下方一行按列对齐取数
    /// → 横向位置不可信时按阅读顺序归属
    private static func resolveNutrientValues(_ tokens: [OCRToken]) -> [NutritionLabelKind: Double] {
        var candidates: [NutrientCandidate] = []
        var claimedNumbers = Set<Int>()
        var handledLabels = Set<Int>()
        let labelIndices = tokens.indices.filter { nutrientKind(of: tokens[$0]) != nil }
        let hasUnreliablePositions = tokens.contains { !$0.isPositionReliable }

        func appendCandidate(labelIndex: Int, numberIndex: Int, priority: Int) {
            guard let kind = nutrientKind(of: tokens[labelIndex]), let value = tokens[numberIndex].value else { return }
            let label = tokens[labelIndex]
            candidates.append(
                NutrientCandidate(kind: kind, value: value, midY: label.midY, height: label.height, order: label.order, priority: priority)
            )
            claimedNumbers.insert(numberIndex)
            handledLabels.insert(labelIndex)
        }

        // A. 同一行：标签右侧、下一个词语之前的最近数字
        for labelIndex in labelIndices where tokens[labelIndex].isPositionReliable && !isValueFirstRow(labelIndex, tokens: tokens) {
            if let numberIndex = rowNumberIndex(afterLabel: labelIndex, tokens: tokens, excluding: claimedNumbers) {
                appendCandidate(labelIndex: labelIndex, numberIndex: numberIndex, priority: 0)
            }
        }

        // C. 兜底：数字紧贴标签左侧。这类写法（如「45%粗蛋白」）一行可能有多组，不参与表头列对齐，
        // 否则会把下一行开头的数字当成自己的值
        for labelIndex in labelIndices where !handledLabels.contains(labelIndex) && tokens[labelIndex].isPositionReliable {
            if let numberIndex = rowNumberIndex(beforeLabel: labelIndex, tokens: tokens, excluding: claimedNumbers) {
                appendCandidate(labelIndex: labelIndex, numberIndex: numberIndex, priority: 1)
            }
        }

        // B. 表头行：标签所在行右侧没有数字时，到正下方一行按列对齐取数
        let pending = labelIndices.filter { !handledLabels.contains($0) && tokens[$0].isPositionReliable }
        let ordered = pending.sorted { tokens[$0].midY > tokens[$1].midY }
        var groups: [[Int]] = []
        for index in ordered {
            if let anchor = groups.last?.first, tokens[anchor].isOnRow(with: tokens[index]) {
                groups[groups.count - 1].append(index)
            } else {
                groups.append([index])
            }
        }

        for group in groups {
            let anchor = tokens[group[0]]
            let rowHasNumber = tokens.contains { $0.kind == .number && !$0.isEnergy && $0.isPositionReliable && $0.isOnRow(with: anchor) }
            // 整行都是表头时把「项目」「钙」等普通词语也计入列数，列数才能与下方的数值个数对齐
            let cells = tokens.indices
                .filter { index in
                    let token = tokens[index]
                    guard token.kind != .number, token.isPositionReliable, token.isOnRow(with: anchor) else { return false }
                    if nutrientKind(of: token) != nil {
                        return group.contains(index)
                    }
                    return !rowHasNumber
                }
                .sorted { tokens[$0].xMin < tokens[$1].xMin }
            guard !cells.isEmpty else { continue }

            let cellTokens = cells.map { tokens[$0] }
            let rowHeight = cellTokens.map(\.height).max() ?? anchor.height
            let rowLeft = (cellTokens.map(\.xMin).min() ?? anchor.xMin) - 0.2
            let rowRight = (cellTokens.map(\.xMax).max() ?? anchor.xMax) + 0.2
            let rowWidth = rowRight - rowLeft - 0.4
            let maxGap = Swift.min(0.08, Swift.max(0.012, rowHeight * 6))

            // 位置不可信或已被占用的数字也参与「哪一行是数值行」的判断，免得跳过最近一行去拿更远的行
            var below: [(index: Int, gap: CGFloat, usable: Bool, claimed: Bool)] = []
            for (index, token) in tokens.enumerated() {
                guard token.kind == .number, token.value != nil, !token.isEnergy,
                      token.midX >= rowLeft, token.midX <= rowRight else { continue }
                // 以横向离该数字最近的表头格为基准量纵向间距，兼容整行轻微倾斜；
                // 横向是否真的对得上留给 matchHeaderCells 判断，这里不设阈值
                let ceiling = cellTokens.min { lhs, rhs in
                    abs(lhs.midX - token.midX) < abs(rhs.midX - token.midX)
                }?.yMin
                guard let ceiling else { continue }
                let gap = ceiling - token.yMax
                guard gap >= -rowHeight * 0.3, gap <= maxGap else { continue }
                below.append((index, gap, token.isPositionReliable, claimedNumbers.contains(index)))
            }
            guard let minGap = below.map(\.gap).min() else { continue }

            // 只取离表头最近的一行数值，再往下隔了一行的属于下一组表头；
            // 这一行里有位置不可信的数字时按列对齐不可靠，留给按阅读顺序的兜底；已被别的标签拿走的数字直接剔除
            let nearest = below.filter { $0.gap <= minGap + Swift.max(0.004, rowHeight * 0.8) }
            guard nearest.allSatisfy({ $0.usable }) else { continue }
            let numbers = nearest
                .filter { !$0.claimed }
                .map(\.index)
                .sorted { tokens[$0].xMin < tokens[$1].xMin }
            for (cell, number) in matchHeaderCells(cells, numbers: numbers, tokens: tokens, rowWidth: rowWidth) {
                appendCandidate(labelIndex: cell, numberIndex: number, priority: 0)
            }
        }

        // D. 位置不可信的兜底：多行观测拿不到精确子串框时，拆出的行只知上下次序、不知左右位置，
        // 此时按阅读顺序归属——先出现的标签配先出现的数字。表头行后跟数值行、竖表每行「标签 数值」都符合这一次序
        if hasUnreliablePositions {
            for labelIndex in labelIndices where !handledLabels.contains(labelIndex) {
                // 兜底会看本行与下方两行，这段范围里没有位置不可信的词元时说明几何配对已经作数，不再插手
                let lineOrder = tokens[labelIndex].order
                let nearUnreliable = tokens.contains {
                    !$0.isPositionReliable && $0.order >= lineOrder && $0.order <= lineOrder + 2
                }
                guard nearUnreliable else { continue }
                if let numberIndex = streamedNumberIndex(forLabel: labelIndex, tokens: tokens, claimed: claimedNumbers) {
                    let valueFirst = numberIndex < labelIndex
                    appendCandidate(labelIndex: labelIndex, numberIndex: numberIndex, priority: valueFirst ? 1 : 0)
                }
            }
        }

        return selectValues(candidates)
    }

    /// 标签右侧同一行内、下一个词语之前的最近数字（下一个词语之后的数字属于那个词）。
    /// 优先取与标签齐平的数字；照片略倾斜时同一行的数字会随横向距离整体偏移，此时退而取竖向偏移最小的一个。
    /// 正上方压着别的标签的数字属于那个标签，不取
    private static func rowNumberIndex(afterLabel labelIndex: Int, tokens: [OCRToken], excluding claimed: Set<Int>) -> Int? {
        let label = tokens[labelIndex]
        let leftEdge = label.xMax - 0.01
        var boundary = CGFloat.greatestFiniteMagnitude
        for token in tokens where token.kind != .number {
            guard token.isPositionReliable, token.xMin >= leftEdge, label.isOnRow(with: token) else { continue }
            boundary = Swift.min(boundary, token.xMin)
        }

        var bestIndex: Int?
        var bestGap = CGFloat.greatestFiniteMagnitude
        var fallbackIndex: Int?
        var fallbackOffset = CGFloat.greatestFiniteMagnitude
        for (index, token) in tokens.enumerated() {
            guard token.kind == .number, token.value != nil, !token.isEnergy, token.isPositionReliable,
                  !claimed.contains(index), token.xMin >= leftEdge, token.xMin < boundary,
                  token.xMin - label.xMax <= 0.6, label.isOnRow(with: token),
                  !isOwnedByLabelAbove(token, tokens: tokens) else { continue }
            let gap = token.xMin - label.xMax
            let offset = abs(token.midY - label.midY)
            if offset <= Swift.min(label.height, token.height) * 0.45 + 0.001 {
                if gap < bestGap {
                    bestGap = gap
                    bestIndex = index
                }
            } else if offset < fallbackOffset {
                fallbackOffset = offset
                fallbackIndex = index
            }
        }
        return bestIndex ?? fallbackIndex
    }

    /// 这一行是否「数字在前、标签在后」的写法（如「38%粗蛋白质 16%粗脂肪」）：行首是带百分号的数字且紧跟词语。
    /// 这类行里的数字属于其后的标签，不能按「标签右侧的数字」配给前面的标签
    private static func isValueFirstRow(_ labelIndex: Int, tokens: [OCRToken]) -> Bool {
        var rowStart = labelIndex
        while rowStart > 0, tokens[rowStart - 1].order == tokens[labelIndex].order {
            rowStart -= 1
        }
        guard rowStart + 1 < tokens.count else { return false }
        let first = tokens[rowStart]
        return first.kind == .number && first.isPercent
            && tokens[rowStart + 1].kind != .number
            && tokens[rowStart + 1].order == first.order
    }

    /// 数字正上方（横向重叠、紧挨着上一行）压着一个营养标签，而那一行整行没有数字（纯表头行）时，
    /// 这个数字是那个标签按列对齐的值，不能被左边的标签按同行规则拿走
    private static func isOwnedByLabelAbove(_ token: OCRToken, tokens: [OCRToken]) -> Bool {
        tokens.contains { other in
            guard nutrientKind(of: other) != nil, other.isPositionReliable,
                  other.xMin < token.xMax, token.xMin < other.xMax else { return false }
            let gap = other.yMin - token.yMax
            let height = Swift.max(other.height, token.height)
            guard gap >= -height * 0.3, gap <= height * 1.2 else { return false }
            return !tokens.contains { rowToken in
                rowToken.order == other.order && rowToken.kind == .number && !rowToken.isEnergy
            }
        }
    }

    /// 标签左侧同一行内、中间没有其他词语的最近数字
    private static func rowNumberIndex(beforeLabel labelIndex: Int, tokens: [OCRToken], excluding claimed: Set<Int>) -> Int? {
        let label = tokens[labelIndex]
        let rightEdge = label.xMin + 0.01
        var boundary = -CGFloat.greatestFiniteMagnitude
        for token in tokens where token.kind != .number {
            guard token.isPositionReliable, token.xMax <= rightEdge, label.isOnRow(with: token) else { continue }
            boundary = Swift.max(boundary, token.xMax)
        }

        let maxGap = Swift.max(0.15, label.height * 3)
        var bestIndex: Int?
        var bestGap = CGFloat.greatestFiniteMagnitude
        for (index, token) in tokens.enumerated() {
            guard token.kind == .number, token.value != nil, !token.isEnergy, token.isPositionReliable,
                  !claimed.contains(index), token.xMax <= rightEdge, token.xMax > boundary,
                  label.xMin - token.xMax <= maxGap, label.isOnRow(with: token) else { continue }
            let gap = label.xMin - token.xMax
            if gap < bestGap {
                bestGap = gap
                bestIndex = index
            }
        }
        return bestIndex
    }

    /// 按阅读顺序为标签找数字，只用于横向位置不可信的场景。行首若是数字，说明该行是「45%粗蛋白」写法，
    /// 数字属于紧随其后的标签；否则从标签所在行的行首起，把途经的标签与词语排成队列，每遇到一个数字就分给队首，
    /// 轮到本标签时即配对。只向下方多看两行
    private static func streamedNumberIndex(forLabel labelIndex: Int, tokens: [OCRToken], claimed: Set<Int>) -> Int? {
        let label = tokens[labelIndex]
        var lineStart = labelIndex
        while lineStart > 0, tokens[lineStart - 1].order == label.order {
            lineStart -= 1
        }

        func isPairable(_ index: Int) -> Bool {
            tokens[index].value != nil && !tokens[index].isEnergy && !claimed.contains(index)
        }

        let valueFirstLine = tokens[lineStart].kind == .number && tokens[lineStart].isPercent
        var queue: [Int] = []
        var queueHead = 0
        var aliasOf: [Int: Int] = [:]
        var didAlign = false
        var index = lineStart
        while index < tokens.count, tokens[index].order <= label.order + 2 {
            let token = tokens[index]
            let belongsToLabel: Bool
            if token.kind != .number {
                // 同一标签的中英文名连排（粗蛋白质 Crude Protein）算一格，只排队一次
                if index > lineStart,
                   let kind = nutrientKind(of: token),
                   nutrientKind(of: tokens[index - 1]) == kind,
                   tokens[index - 1].order == token.order {
                    aliasOf[index] = queue.last
                } else {
                    queue.append(index)
                }
                index += 1
                continue
            }

            // 遇到第一个数字时对齐一次。数值行行首的普通词语（「指标」「保证值」）是行头而不是表头格，不占队列；
            // 表头格比数值多出的只能是「项目」这类非营养表头，跳过它们
            if !didAlign {
                didAlign = true
                if token.order != label.order,
                   queue.last.map({ nutrientKind(of: tokens[$0]) == nil && tokens[$0].order == token.order }) == true {
                    queue.removeLast()
                }
                var runCount = 0
                var probe = index
                while probe < tokens.count, tokens[probe].kind == .number {
                    runCount += 1
                    probe += 1
                }
                let shift = queue.count - runCount
                if shift > 0, shift <= 2, queue.prefix(shift).allSatisfy({ nutrientKind(of: tokens[$0]) == nil }) {
                    queueHead = shift
                }
            }

            if valueFirstLine,
               index + 1 < tokens.count,
               tokens[index + 1].kind != .number,
               tokens[index + 1].order == token.order {
                belongsToLabel = index + 1 == labelIndex
            } else if queueHead < queue.count {
                // 每个数字都算队首标签的值，哪怕它已被占用或不合用，否则后面的标签会错位
                let current = queue[queueHead]
                queueHead += 1
                belongsToLabel = current == labelIndex || aliasOf[labelIndex] == current
            } else {
                belongsToLabel = false
            }

            if belongsToLabel {
                // 不合用的数字（能量值、已被占用）同样是本标签的值，不能跳过去拿别人的
                return isPairable(index) ? index : nil
            }
            index += 1
        }
        return nil
    }

    /// 表头格与下方数值行的对齐：列数一致（或仅多出最左侧的「项目」表头）时按顺序一一对应，
    /// 不依赖横向坐标精度（整行被识别成一个框时子串位置只能估算）；列数对不上时按横向距离顺序对齐
    private static func matchHeaderCells(
        _ cells: [Int],
        numbers: [Int],
        tokens: [OCRToken],
        rowWidth: CGFloat
    ) -> [(cell: Int, number: Int)] {
        guard !cells.isEmpty, !numbers.isEmpty else { return [] }
        func tolerance(_ cell: Int, _ number: Int) -> CGFloat {
            columnTolerance(cell: tokens[cell], number: tokens[number], rowWidth: rowWidth)
        }

        let leadingGeneric = nutrientKind(of: tokens[cells[0]]) == nil
        if cells.count == numbers.count || (cells.count == numbers.count + 1 && leadingGeneric) {
            let offset = cells.count - numbers.count
            var pairs: [(cell: Int, number: Int)] = []
            for (position, number) in numbers.enumerated() {
                let cell = cells[position + offset]
                // 顺序对应仍要求两列横向大致对齐，防止把无关的数字行当成本表的数值行
                if abs(tokens[cell].midX - tokens[number].midX) <= tolerance(cell, number) * 1.5 {
                    pairs.append((cell, number))
                }
            }
            return pairs
        }

        let matched = monotonicMatch(
            labelX: cells.map { tokens[$0].midX },
            numberX: numbers.map { tokens[$0].midX },
            tolerance: { tolerance(cells[$0], numbers[$1]) }
        )
        return matched.map { (cell: cells[$0.key], number: numbers[$0.value]) }
    }

    /// 表头格与数值允许的横向错位：表头行整体越宽，按字宽比例估算子串位置的误差也越大
    private static func columnTolerance(cell: OCRToken, number: OCRToken, rowWidth: CGFloat) -> CGFloat {
        Swift.max(0.02, Swift.max(cell.width, number.width), rowWidth * 0.12)
    }

    /// 顺序对齐：标签与数字各自按横向顺序排列，在允许距离内求总偏移最小的一一对应（允许个别漏配）
    private static func monotonicMatch(
        labelX: [CGFloat],
        numberX: [CGFloat],
        tolerance: (Int, Int) -> CGFloat
    ) -> [Int: Int] {
        let labelCount = labelX.count
        let numberCount = numberX.count
        guard labelCount > 0, numberCount > 0 else { return [:] }

        let unreachable = CGFloat.greatestFiniteMagnitude
        var costs = [[CGFloat]](repeating: [CGFloat](repeating: unreachable, count: numberCount), count: labelCount)
        for i in 0..<labelCount {
            for j in 0..<numberCount {
                let distance = abs(labelX[i] - numberX[j])
                let limit = tolerance(i, j)
                // 每个成功配对先扣掉一份「奖励」，距离越近奖励后的代价越小甚至为负，保证能配的尽量配上
                if distance <= limit {
                    costs[i][j] = distance - limit * 0.9
                }
            }
        }

        var table = [[CGFloat]](repeating: [CGFloat](repeating: 0, count: numberCount + 1), count: labelCount + 1)
        for i in 1...labelCount {
            for j in 1...numberCount {
                var best = Swift.min(table[i - 1][j], table[i][j - 1])
                if costs[i - 1][j - 1] < unreachable {
                    best = Swift.min(best, table[i - 1][j - 1] + costs[i - 1][j - 1])
                }
                table[i][j] = best
            }
        }

        var pairs: [Int: Int] = [:]
        var i = labelCount
        var j = numberCount
        while i > 0, j > 0 {
            if costs[i - 1][j - 1] < unreachable, table[i][j] == table[i - 1][j - 1] + costs[i - 1][j - 1] {
                pairs[i - 1] = j - 1
                i -= 1
                j -= 1
            } else if table[i][j] == table[i - 1][j] {
                i -= 1
            } else {
                j -= 1
            }
        }
        return pairs
    }

    /// 同一营养项有多个候选时，优先取周边营养项最集中的那一片（保证值表），其次配对优先级高者，再按阅读顺序
    private static func selectValues(_ candidates: [NutrientCandidate]) -> [NutritionLabelKind: Double] {
        let valid = candidates.filter { $0.kind.valueRange.contains($0.value) }
        var values: [NutritionLabelKind: Double] = [:]
        for kind in NutritionLabelKind.allCases {
            let options = valid.filter { $0.kind == kind }
            guard let first = options.first else { continue }
            var best = first
            for candidate in options.dropFirst() where shouldPrefer(candidate, over: best, in: valid) {
                best = candidate
            }
            values[kind] = best.value
        }
        return values
    }

    /// 候选 a 是否比 b 更可信：周边营养项更集中者优先，其次配对优先级高者，再按阅读顺序
    private static func shouldPrefer(_ a: NutrientCandidate, over b: NutrientCandidate, in candidates: [NutrientCandidate]) -> Bool {
        let supportA = support(of: a, in: candidates)
        let supportB = support(of: b, in: candidates)
        if supportA != supportB { return supportA > supportB }
        if a.priority != b.priority { return a.priority < b.priority }
        return a.order < b.order
    }

    /// 与该候选处在同一片表格区域（上下若干行内）的营养项种类数
    private static func support(of candidate: NutrientCandidate, in candidates: [NutrientCandidate]) -> Int {
        let nearby = candidates.filter { other in
            abs(other.midY - candidate.midY) <= Swift.max(0.06, 4 * Swift.max(other.height, candidate.height))
        }
        return Set(nearby.map(\.kind)).count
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
