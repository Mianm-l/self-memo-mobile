import SwiftUI
import UIKit

/// 补录弹窗的目标，包一层才有稳定的身份给 .sheet(item:) 用
struct WalkEntryTarget: Identifiable {
    let id = UUID()
    let mode: WalkEntrySheet.Mode
}

/// 能量结余的常数和先验（方案 §7）。结余分析器（阶段 3）和记录行上的粗估消耗都用它
enum WalkEnergyBalance {
    /// 遛狗系数的先验：每公斤体重每公里
    static let priorWalkCoefficient = 1.1
    /// 1 公斤体脂对应的热量，结余折算体重变化用
    static let kcalPerKgBodyFat = 7500.0
    /// 整体系数修正的先验：均值 0，标准差 0.15
    static let priorKMean = 0.0
    static let priorKStd = 0.15
    /// 遛狗系数的先验：均值 1.1，标准差 0.2（即原方案给的 0.7–1.4 范围）
    static let priorCMean = 1.1
    static let priorCStd = 0.2
    /// 有效日不少于这么多天，且 c 的后验标准差不超过 priorKStd，才算「已校准」
    static let minimumCalibrationDays = 14
    static let calibratedCStdCap = 0.15
}
