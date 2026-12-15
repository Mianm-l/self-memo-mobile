import SwiftUI

/// 速度分区的颜色和名字（设计稿：低速绿、中速橙、高速红）
enum WalkSpeedZone {
    case stationary   // < 0.3 m/s
    case low          // 0.3–1.5
    case moderate     // 1.5–3.0
    case high         // ≥ 3.0

    init(speedMps: Double) {
        if speedMps < WalkTrackConstants.stationarySpeedMps {
            self = .stationary
        } else if speedMps < 1.5 {
            self = .low
        } else if speedMps < 3.0 {
            self = .moderate
        } else {
            self = .high
        }
    }

    var color: Color {
        switch self {
        case .stationary: return Color(uiColor: .systemGray3)
        case .low: return Color(hex: "#10B981")
        case .moderate: return Color(hex: "#F59E0B")
        case .high: return Color(hex: "#EF4444")
        }
    }

    /// 图例里的名字
    var label: String {
        switch self {
        case .stationary: return "静止"
        case .low: return "低速"
        case .moderate: return "中速"
        case .high: return "高速"
        }
    }

    /// 进行中面板上的叫法
    var paceLabel: String {
        switch self {
        case .stationary: return "静止"
        case .low: return "散步"
        case .moderate: return "快走"
        case .high: return "小跑"
        }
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

/// 按速度分区逐段着色的路线，详情页用
struct WalkRouteSpeedCanvas: View {
    let route: WalkRoute
    let speedByMinute: [Double]
    var lineWidth: CGFloat = 3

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
                    var segment = Path()
                    segment.move(to: points[index - 1])
                    segment.addLine(to: points[index])
                    context.stroke(
                        segment,
                        with: .color(WalkSpeedZone(speedMps: speed).color),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
                    )
                }
            }
        }
    }
}

/// 起点和终点的圆点，叠在路线图形上
struct WalkRouteEndpoints: View {
    let projection: WalkRouteProjection
    var inset: CGFloat = 6
    var diameter: CGFloat = 8

    var body: some View {
        GeometryReader { proxy in
            let points = projection.screenPoints(into: CGRect(origin: .zero, size: proxy.size), inset: inset)
            if let first = points.first {
                Circle().fill(Color(hex: "#10B981")).frame(width: diameter, height: diameter).position(first)
            }
            if let last = points.last {
                Circle().fill(Color(hex: "#EF4444")).frame(width: diameter, height: diameter).position(last)
            }
        }
    }
}

/// 速度分区条：静止 / 低速 / 中速 / 高速的占比
struct WalkZoneBar: View {
    let stationarySeconds: Double
    let lowSeconds: Double
    let moderateSeconds: Double
    let highSeconds: Double
    var height: CGFloat = 6
    var cornerRadius: CGFloat = 3

    private var moderatePlus: Double { moderateSeconds + highSeconds }
    private var total: Double { stationarySeconds + lowSeconds + moderatePlus }

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                if total > 0 {
                    WalkZoneBar.segment(WalkSpeedZone.stationary.color, of: stationarySeconds / total, in: proxy.size.width)
                    WalkZoneBar.segment(WalkSpeedZone.low.color, of: lowSeconds / total, in: proxy.size.width)
                    WalkZoneBar.segment(WalkSpeedZone.moderate.color, of: moderateSeconds / total, in: proxy.size.width)
                    WalkZoneBar.segment(WalkSpeedZone.high.color, of: highSeconds / total, in: proxy.size.width)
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
                    .fill(index < litCount ? WalkSpeedZone.moderate.color : Color(uiColor: .tertiarySystemFill))
                    .frame(width: 5, height: 10)
            }
        }
    }
}
