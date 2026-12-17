import SwiftUI

/// 速度分区的颜色和名字。v3.4 起宠物化（§0.6 D）：停留灰、嗅闻青、散步绿、小跑橙、冲刺红；
/// 分界由 `WalkIntensityProfile` 按这只宠物的品种/年龄/体重算，不传档案时是成年中型犬的
/// 0.3 / 0.75 / 1.5 / 3.5 m/s。直方图和秒数字段不变，只动展示
enum WalkSpeedZone {
    case stay      // < 0.3 m/s
    case sniff     // 0.3–嗅闻上界
    case stroll    // 嗅闻上界–中强度阈值
    case trot      // 中强度阈值–冲刺阈值
    case sprint    // ≥ 冲刺阈值

    init(speedMps: Double, profile: WalkIntensityProfile = .standard) {
        if speedMps < WalkTrackConstants.stationarySpeedMps {
            self = .stay
        } else if speedMps < profile.sniffUpperMps {
            self = .sniff
        } else if speedMps < profile.moderateThresholdMps {
            self = .stroll
        } else if speedMps < profile.sprintThresholdMps {
            self = .trot
        } else {
            self = .sprint
        }
    }

    var color: Color {
        switch self {
        case .stay: return Color(uiColor: .systemGray3)
        case .sniff: return Color(red: 0x14 / 255, green: 0xB8 / 255, blue: 0xA6 / 255)   // 青色 #14B8A6
        case .stroll: return AppTheme.success
        case .trot: return AppTheme.warning
        case .sprint: return AppTheme.danger
        }
    }

    /// 图例和分区行里的名字
    var label: String {
        switch self {
        case .stay: return "停留"
        case .sniff: return "嗅闻"
        case .stroll: return "散步"
        case .trot: return "小跑"
        case .sprint: return "冲刺"
        }
    }
}

/// 展示层的速度五桶与时间账本（§0.6 B/D）：数据层字段不动，全部从直方图和已有字段现算。
/// 五桶之和可能小于会话时长（乘车和定位丢失不在直方图里），分区条的停留桶用「时长减去四段移动」兜住差值
struct WalkZoneBreakdown {
    var stay: TimeInterval = 0
    var sniff: TimeInterval = 0
    var stroll: TimeInterval = 0
    var trot: TimeInterval = 0
    var sprint: TimeInterval = 0

    private let totalDuration: TimeInterval

    init(duration: TimeInterval, histogram: [Int], profile: WalkIntensityProfile = .standard) {
        totalDuration = duration
        // 移动区从 0.25 m/s 起算（下标 0 的 0–0.25 格仍归停留）；分界按这只宠物的阈值走，
        // 阈值落在格子中间时按格内线性比例折算，标准口径下和原来的整数格切分结果一致
        sniff = WalkIntensityProfile.secondsBetween(
            WalkIntensityProfile.histogramBinMps,
            profile.sniffUpperMps,
            histogram: histogram
        )
        stroll = WalkIntensityProfile.secondsBetween(
            profile.sniffUpperMps,
            profile.moderateThresholdMps,
            histogram: histogram
        )
        trot = WalkIntensityProfile.secondsBetween(
            profile.moderateThresholdMps,
            profile.sprintThresholdMps,
            histogram: histogram
        )
        sprint = WalkIntensityProfile.secondsAtOrAbove(profile.sprintThresholdMps, histogram: histogram)
        stay = max(0, duration - sniff - stroll - trot - sprint)
    }

    /// 时间账本六段（§6.3），加起来等于会话时长：有效步行 = 达到中强度阈值（标准口径 ≥1.5 m/s），
    /// 散步、嗅闻从直方图拆出，停留用停留判定的秒数，乘车是被判乘车的分钟数 × 60，
    /// 定位丢失是其余的部分（精度不合格、样本间隔断开、开头未满窗）
    func ledger(stopSeconds: TimeInterval, vehicleMinutes: [Int]) -> (brisk: TimeInterval, stroll: TimeInterval, sniff: TimeInterval, stay: TimeInterval, ride: TimeInterval, lost: TimeInterval) {
        let brisk = trot + sprint
        let ride = Double(vehicleMinutes.count) * 60
        let lost = max(0, totalDuration - brisk - stroll - sniff - stopSeconds - ride)
        return (brisk, stroll, sniff, stopSeconds, ride, lost)
    }
}

/// 路线图形的几何（方案 §11.3）：以某个原点做等距投影到米制平面，北朝上。
/// 纯 SwiftUI 画，不引入地图
struct WalkRouteProjection {
    /// 米制平面上的点
    var points: [CGPoint]
    /// 这些下标的点不和前一个点连线
    var breaks: Set<Int>
    /// 包围盒，单位米
    var bounds: CGRect

    private static let metersPerDegreeLat = 111_320.0

    /// 多条路线按同一个原点投影，才能叠在一张图上（统计页）。原点取第一条路线的第一个点
    static func project(routes: [WalkRoute]) -> [WalkRouteProjection] {
        let usable = routes.filter { $0.pointCount >= 2 }
        guard let first = usable.first else { return [] }
        let originLat = first.latitude[0]
        let originLon = first.longitude[0]
        let metersPerDegreeLon = metersPerDegreeLat * cos(originLat * .pi / 180)
        return usable.map { route in
            let count = route.pointCount
            let points = (0..<count).map { index in
                CGPoint(
                    x: (route.longitude[index] - originLon) * metersPerDegreeLon,
                    y: (route.latitude[index] - originLat) * metersPerDegreeLat
                )
            }
            let xs = points.map(\.x)
            let ys = points.map(\.y)
            let minX = xs.min() ?? 0
            let minY = ys.min() ?? 0
            return WalkRouteProjection(
                points: points,
                breaks: Set(route.breaks.filter { $0 > 0 && $0 < count }),
                bounds: CGRect(x: minX, y: minY, width: (xs.max() ?? 0) - minX, height: (ys.max() ?? 0) - minY)
            )
        }
    }

    /// 几条路线的总包围盒；没有可画的路线时为 nil
    static func unionBounds(_ projections: [WalkRouteProjection]) -> CGRect? {
        guard var bounds = projections.first?.bounds else { return nil }
        for projection in projections.dropFirst() {
            bounds = bounds.union(projection.bounds)
        }
        return bounds
    }

    /// 把米制平面上 bounds 这一块装进画框：等比缩放、保持纵横比、北朝上、居中。
    /// 返回的变换直接把米制坐标变成画框里的坐标
    static func transform(bounds: CGRect, into rect: CGRect, inset: CGFloat) -> CGAffineTransform {
        let width = max(bounds.width, 1)
        let height = max(bounds.height, 1)
        let availableWidth = max(rect.width - inset * 2, 1)
        let availableHeight = max(rect.height - inset * 2, 1)
        let scale = min(availableWidth / width, availableHeight / height)
        let drawnWidth = width * scale
        let drawnHeight = height * scale
        let originX = rect.midX - drawnWidth / 2 - bounds.minX * scale
        // 屏幕坐标 y 朝下：北（y 大）要在上面
        let originY = rect.midY - drawnHeight / 2 + bounds.maxY * scale
        return CGAffineTransform(scaleX: scale, y: -scale).concatenating(CGAffineTransform(translationX: originX, y: originY))
    }

    /// 这条路线自己装进画框时的坐标
    func screenPoints(into rect: CGRect, inset: CGFloat = 6) -> [CGPoint] {
        let transform = Self.transform(bounds: bounds, into: rect, inset: inset)
        return points.map { $0.applying(transform) }
    }
}

extension WalkRouteProjection {
    /// 单条路线：原点取它的第一个点。放在扩展里写，类型自己的成员初始化器就不会被顶掉
    init?(route: WalkRoute) {
        guard let shared = WalkRouteProjection.project(routes: [route]).first else { return nil }
        self = shared
    }
}

/// 一条路线：断点两侧不连线。不足两个点时不画
struct WalkRouteShape: Shape {
    var points: [CGPoint]
    var breaks: Set<Int>

    init(projection: WalkRouteProjection, in rect: CGRect, inset: CGFloat = 6) {
        points = projection.screenPoints(into: rect, inset: inset)
        breaks = projection.breaks
    }

    init(points: [CGPoint], breaks: Set<Int> = []) {
        self.points = points
        self.breaks = breaks
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard points.count >= 2 else { return path }
        path.move(to: points[0])
        for index in 1..<points.count {
            if breaks.contains(index) {
                path.move(to: points[index])
            } else {
                path.addLine(to: points[index])
            }
        }
        return path
    }
}

/// 按速度分区逐段着色的路线，详情页用。乘车段的分钟画虚线灰（§0.6 F），和停留的实线灰区分
struct WalkRouteSpeedCanvas: View {
    let route: WalkRoute
    let speedByMinute: [Double]
    var vehicleMinutes: Set<Int> = []
    var lineWidth: CGFloat = 3
    var profile: WalkIntensityProfile = .standard

    var body: some View {
        GeometryReader { proxy in
            Canvas { context, _ in
                guard let projection = WalkRouteProjection(route: route) else { return }
                let inner = CGRect(
                    x: lineWidth, y: lineWidth,
                    width: max(proxy.size.width - lineWidth * 2, 1),
                    height: max(proxy.size.height - lineWidth * 2, 1)
                )
                let points = projection.screenPoints(into: inner, inset: 0)
                var minute = 0
                for index in 1..<points.count {
                    // 这一段起点所在的分钟决定颜色
                    if index < route.secondOffsets.count {
                        minute = max(0, route.secondOffsets[index - 1] / 60)
                    }
                    guard !projection.breaks.contains(index) else { continue }
                    let speed = minute < speedByMinute.count ? speedByMinute[minute] : 0
                    let isVehicle = vehicleMinutes.contains(minute)
                    var segment = Path()
                    segment.move(to: points[index - 1])
                    segment.addLine(to: points[index])
                    context.stroke(
                        segment,
                        with: .color(isVehicle ? Color(uiColor: .systemGray) : WalkSpeedZone(speedMps: speed, profile: profile).color),
                        style: StrokeStyle(
                            lineWidth: lineWidth,
                            lineCap: .round,
                            lineJoin: .round,
                            dash: isVehicle ? [3, 3] : []
                        )
                    )
                }
            }
        }
    }
}

/// 起点和终点的圆点，叠在路线图形上。隐私模糊打开时画成模糊圆斑，不露出精确位置（§11.3）
struct WalkRouteEndpoints: View {
    let projection: WalkRouteProjection
    var inset: CGFloat = 6
    var diameter: CGFloat = 8
    var blursEndpoints = false

    var body: some View {
        GeometryReader { proxy in
            let points = projection.screenPoints(into: CGRect(origin: .zero, size: proxy.size), inset: inset)
            if let first = points.first {
                endpointDot(color: AppTheme.success, at: first)
            }
            if let last = points.last {
                endpointDot(color: AppTheme.danger, at: last)
            }
        }
    }

    private func endpointDot(color: Color, at point: CGPoint) -> some View {
        Group {
            if blursEndpoints {
                Circle()
                    .fill(color.opacity(0.35))
                    .frame(width: diameter * 3, height: diameter * 3)
                    .blur(radius: 6)
            } else {
                Circle().fill(color).frame(width: diameter, height: diameter)
            }
        }
        .position(point)
    }
}

/// 速度分区条：停留 / 嗅闻 / 散步 / 小跑 / 冲刺的占比（§0.6 D，五桶从直方图现算）
struct WalkZoneBar: View {
    let staySeconds: Double
    let sniffSeconds: Double
    let strollSeconds: Double
    let trotSeconds: Double
    let sprintSeconds: Double
    var height: CGFloat = 6
    var cornerRadius: CGFloat = 3

    private var total: Double { staySeconds + sniffSeconds + strollSeconds + trotSeconds + sprintSeconds }

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                if total > 0 {
                    WalkZoneBar.segment(WalkSpeedZone.stay.color, of: staySeconds / total, in: proxy.size.width)
                    WalkZoneBar.segment(WalkSpeedZone.sniff.color, of: sniffSeconds / total, in: proxy.size.width)
                    WalkZoneBar.segment(WalkSpeedZone.stroll.color, of: strollSeconds / total, in: proxy.size.width)
                    WalkZoneBar.segment(WalkSpeedZone.trot.color, of: trotSeconds / total, in: proxy.size.width)
                    WalkZoneBar.segment(WalkSpeedZone.sprint.color, of: sprintSeconds / total, in: proxy.size.width)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: cornerRadius))
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        }
        .frame(height: height)
    }

    private static func segment(_ color: Color, of fraction: Double, in width: CGFloat) -> some View {
        Rectangle().fill(color).frame(width: max(0, width * fraction))
    }
}

/// 记录行里的四格小条（▮▮▯▯）：按今天走过的时间里中高强度占的份数亮 1 到 4 格
struct WalkIntensityPips: View {
    let moderatePlusSeconds: Double
    let durationSeconds: Double

    private var litCount: Int {
        guard durationSeconds > 0 else { return 0 }
        let share = moderatePlusSeconds / durationSeconds
        if share >= 0.5 { return 4 }
        if share >= 0.3 { return 3 }
        if share >= 0.15 { return 2 }
        return moderatePlusSeconds > 0 ? 1 : 0
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<4, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1)
                    .fill(index < litCount ? WalkSpeedZone.trot.color : Color(uiColor: .tertiarySystemFill))
                    .frame(width: 5, height: 10)
            }
        }
    }
}
