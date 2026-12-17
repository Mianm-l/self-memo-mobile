import XCTest
@testable import MouseMemo

/// 字体大小设置：刻度由区间推导、自定义 pt 校验与持久化
final class FontSizeSettingsTests: XCTestCase {
    private let config = FontSizeConfig.default

    /// 刻度从区间推导且包含两端，不写死档位
    func testTickValuesDerivedFromRange() {
        XCTAssertEqual(config.tickValues, [12, 14, 16, 18, 20, 22, 24])

        // 换一组区间，刻度自动跟随；末尾不对齐时补上最大值
        let odd = FontSizeConfig(minimumPt: 13, maximumPt: 21, standardPt: 17, tickStep: 2, sliderStep: 0.5)
        XCTAssertEqual(odd.tickValues, [13, 15, 17, 19, 21])
        let unaligned = FontSizeConfig(minimumPt: 13, maximumPt: 22, standardPt: 17, tickStep: 2, sliderStep: 0.5)
        XCTAssertEqual(unaligned.tickValues, [13, 15, 17, 19, 21, 22])
    }

    /// 刻度标注显示具体 pt
    func testTickLabelShowsPt() {
        XCTAssertEqual(config.tickLabel(for: 12), "12pt")
        XCTAssertEqual(config.tickLabel(for: 15.5), "15.5pt")
        XCTAssertEqual(config.valueLabel(for: 17), "标准 · 17pt")
        XCTAssertEqual(config.valueLabel(for: 15.5), "15.5pt")
    }

    /// 滑块吸附到 sliderStep 并夹在区间内
    func testSnapAndClamp() {
        XCTAssertEqual(config.snap(15.26), 15.5)
        XCTAssertEqual(config.snap(15.24), 15.0)
        XCTAssertEqual(config.snap(5), 12)
        XCTAssertEqual(config.snap(99), 24)
    }

    /// 自定义 pt：区间内任意值（含 1 位小数）通过，越界 / 非数字 / 空串拒绝
    func testParseCustomInput() {
        XCTAssertEqual(config.parseCustomInput("15.5"), 15.5)
        XCTAssertEqual(config.parseCustomInput(" 18 pt "), 18)
        XCTAssertEqual(config.parseCustomInput("12"), 12)
        XCTAssertEqual(config.parseCustomInput("24"), 24)
        XCTAssertNil(config.parseCustomInput("11.5"))
        XCTAssertNil(config.parseCustomInput("24.5"))
        XCTAssertNil(config.parseCustomInput("abc"))
        XCTAssertNil(config.parseCustomInput(""))
        XCTAssertNil(config.parseCustomInput("nan"))
    }

    /// 倍率以标准 17pt 为 1.0
    func testScale() {
        XCTAssertEqual(config.scale(for: 17), 1, accuracy: 1e-9)
        XCTAssertEqual(config.scale(for: 20.4), 1.2, accuracy: 1e-9)
    }

    /// 持久化：写入后新建实例能读回，越界值被夹到区间内
    func testStorePersistence() {
        let suiteName = "FontSizeSettingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = FontSizeStore(defaults: defaults)
        XCTAssertEqual(store.sizePt, config.standardPt)
        XCTAssertEqual(store.displayText, "17pt")

        store.setSize(15.5)
        XCTAssertEqual(store.sizePt, 15.5)
        XCTAssertEqual(store.displayText, "15.5pt")
        XCTAssertFalse(store.isStandard)

        let reloaded = FontSizeStore(defaults: defaults)
        XCTAssertEqual(reloaded.sizePt, 15.5)

        store.setSize(99)
        XCTAssertEqual(store.sizePt, 24)

        store.resetToStandard()
        XCTAssertEqual(store.sizePt, 17)
        XCTAssertTrue(store.isStandard)
    }
}
