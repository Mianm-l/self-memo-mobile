import XCTest
@testable import MouseMemo

/// 营养标签里的数字解析：千分位逗号、全角分隔符和形近字符的还原规则
final class NutritionNumberParsingTests: XCTestCase {

    func testParsesPlainAndDecimalNumbers() {
        XCTAssertEqual(numbers(in: "粗蛋白 ≥38.5%"), [38.5])
        XCTAssertEqual(numbers(in: "粗纤维 ≤3.0%"), [3.0])
        // 小数点兼容半角逗号、全角句点和间隔号
        XCTAssertEqual(numbers(in: "粗脂肪 12,5%"), [12.5])
        XCTAssertEqual(numbers(in: "水分 78．0%"), [78.0])
        XCTAssertEqual(numbers(in: "灰分 3·5%"), [3.5])
    }

    func testThousandsSeparatorBecomesInteger() {
        // 1~3 位整数 + 逗号 + 恰好 3 位小数按千分位理解
        XCTAssertEqual(numbers(in: "代谢能 3,850 kcal/kg"), [3850])
        XCTAssertEqual(numbers(in: "12,345"), [12345])
        // 小数位不是 3 位，逗号按小数点理解
        XCTAssertEqual(numbers(in: "3,85"), [3.85])
        // 整数超过 3 位也不按千分位理解
        XCTAssertEqual(numbers(in: "1234,567"), [1234.567])
    }

    func testLookalikeDigitsRestoredBesideRealDigits() {
        // O→0、I/l→1、S→5、B→8：同一处数字里有真数字时才还原
        XCTAssertEqual(numbers(in: "粗蛋白 3S.O%"), [35.0])
        XCTAssertEqual(numbers(in: "粗灰分 lO.5%"), [10.5])
        XCTAssertEqual(numbers(in: "钙 B2%"), [82.0])
        XCTAssertEqual(numbers(in: "磷 O.8%"), [0.8])
    }

    func testLookalikeOnlyTextCountsOnlyBeforePercentSign() {
        // 整串都是形近字符时，只有紧跟百分号的才当数字（如 ≤S.O% 读作 5.0%）
        XCTAssertEqual(numbers(in: "水分 ≤S.O%"), [5.0])
        XCTAssertEqual(numbers(in: "水分 ≤S.O％"), [5.0])
        XCTAssertEqual(numbers(in: "水分 ≤S.O"), [])
        // 英文单词不是数字
        XCTAssertEqual(numbers(in: "liver oil salmon"), [])
    }

    // MARK: 夹具

    /// 与词元解析同一套规则：用数字正则逐个匹配，再按「后面是否紧跟百分号」解析
    private func numbers(in text: String) -> [Double] {
        let range = NSRange(location: 0, length: text.utf16.count)
        return NutritionLabelOCR.RegexSet().number?.matches(in: text, range: range).compactMap { match in
            NutritionLabelOCR.parseNumber(
                in: text,
                match: match,
                followedByPercent: NutritionLabelOCR.hasPercentSign(in: text, after: NSMaxRange(match.range))
            )
        } ?? []
    }
}
