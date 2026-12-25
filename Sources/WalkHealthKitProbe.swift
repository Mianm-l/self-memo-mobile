import CoreLocation
import HealthKit
import SwiftUI

/// 遛狗方案阶段 0 的验证页：确认带 HealthKit 权限的包侧载后读得到体能训练和路线，
/// 读到的设备名就是狗的表的名字。只读不写，读到的数据不保存。
/// 正式的手表导入器做好后删掉这一页。
struct WalkHealthKitProbeView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var isRunning = false
    @State private var workoutText = ""
    @State private var routeText = ""
    @State private var errorText = ""

    private static var isAvailable: Bool {
        HKHealthStore.isHealthDataAvailable()
    }

    /// 体能训练路线的类型，申请读取权限和查路线都用它
    private static let routeType = HKSeriesType.workoutRoute()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if isRunning {
                        HStack {
                            ProgressView()
                            Text("正在读取…").appFont(.footnote)
                        }
                    } else {
                        Button("申请读取权限并读最近一条训练") {
                            runProbe()
                        }
                        .disabled(!Self.isAvailable)
                    }
                } header: {
                    Text("手表读取验证")
                } footer: {
                    Text("先在表上录一次户外步行，回家等它同步进「健康」再点。会弹出健康读取授权；只读，不写入，读到的内容也不保存。")
                }
                .listRowBackground(AppTheme.cardBackground)

                if !errorText.isEmpty {
                    Section("出错") {
                        Text(errorText)
                            .appFont(.footnote)
                            .foregroundStyle(AppTheme.danger)
                    }
                    .listRowBackground(AppTheme.cardBackground)
                }
                if !workoutText.isEmpty {
                    Section("最近一条训练") {
                        Text(workoutText).appFont(.footnote)
                    }
                    .listRowBackground(AppTheme.cardBackground)
                }
                if !routeText.isEmpty {
                    Section("这条训练的路线") {
                        Text(routeText).appFont(.footnote)
                    }
                    .listRowBackground(AppTheme.cardBackground)
                }
            }
            .appFormSurface()
            .contentMargins(.bottom, 24, for: .scrollContent)
            .navigationTitle("遛狗 · 阶段 0 验证")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func runProbe() {
        guard Self.isAvailable else {
            errorText = "这台设备不支持 Apple 健康"
            return
        }
        isRunning = true
        workoutText = ""
        routeText = ""
        errorText = ""

        let store = HKHealthStore()
        // toShare 传 nil：只申请读，不申请写
        store.requestAuthorization(
            toShare: nil,
            read: [HKObjectType.workoutType(), Self.routeType]
        ) { _, error in
            DispatchQueue.main.async {
                if let error = error {
                    let text = "申请权限出错：\(error.localizedDescription)"
                    // 侧载签名缺 entitlement 是安装方式的限制，把解释一起给出来，别让人对着权限开关折腾
                    if let diagnosis = HealthWorkoutImporter.missingEntitlementDiagnosis(for: error) {
                        self.finish(errorText: text + "\n\n" + diagnosis)
                    } else {
                        self.finish(errorText: text)
                    }
                    return
                }
                self.loadLatestWorkout()
            }
        }
    }

    private func loadLatestWorkout() {
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)
        let query = HKSampleQuery(
            sampleType: HKObjectType.workoutType(),
            predicate: nil,
            limit: 1,
            sortDescriptors: [sort]
        ) { _, results, error in
            DispatchQueue.main.async {
                if let error = error {
                    self.finish(errorText: "查训练出错：\(error.localizedDescription)")
                    return
                }
                guard let workout = results?.first as? HKWorkout else {
                    self.finish(
                        errorText: "健康里没有读到训练。可能是授权时关掉了「体能训练」，也可能手表还没同步到手机。"
                    )
                    return
                }
                self.workoutText = Self.describe(workout)
                self.loadRoute(for: workout)
            }
        }
        HKHealthStore().execute(query)
    }

    private func loadRoute(for workout: HKWorkout) {
        // 写法照 Apple 的「Reading route data」：不设 updateHandler，查一次就结束
        let query = HKAnchoredObjectQuery(
            type: Self.routeType,
            predicate: HKQuery.predicateForObjects(from: workout),
            anchor: nil,
            limit: HKObjectQueryNoLimit
        ) { _, results, _, _, error in
            DispatchQueue.main.async {
                if let error = error {
                    self.finish(errorText: "查路线出错：\(error.localizedDescription)")
                    return
                }
                let routes = results as? [HKWorkoutRoute] ?? []
                guard let route = routes.first else {
                    self.finish(routeText: "这条训练在健康里没有路线。多半是室内训练，或者路线还没同步完。")
                    return
                }
                self.readLocations(of: route)
            }
        }
        HKHealthStore().execute(query)
    }

    private func readLocations(of route: HKWorkoutRoute) {
        // 回调会分多次给点，done 为 true 才是全部。回调是 @Sendable 闭包，不能在里面改捕获的局部变量，
        // 所以把点攒在一个引用类型里；HealthKit 串行回调，不存在并发写
        let box = WalkProbeLocationBox()
        let query = HKWorkoutRouteQuery(route: route) { _, locations, done, error in
            box.points.append(contentsOf: locations ?? [])
            guard done else { return }
            DispatchQueue.main.async {
                if let error = error {
                    self.finish(errorText: "读路线点出错：\(error.localizedDescription)")
                    return
                }
                self.finish(routeText: Self.describe(locations: box.points))
            }
        }
        HKHealthStore().execute(query)
    }

    private func finish(errorText newError: String = "", routeText newRoute: String = "") {
        isRunning = false
        if !newError.isEmpty { errorText = newError }
        if !newRoute.isEmpty { routeText = newRoute }
    }

    private static func describe(_ workout: HKWorkout) -> String {
        let start = DateFormatter()
        start.dateFormat = "M月d日 HH:mm"
        let end = DateFormatter()
        end.dateFormat = "HH:mm"
        let minutes = Int(workout.duration / 60)

        var lines = [
            "开始 \(start.string(from: workout.startDate))，结束 \(end.string(from: workout.endDate))",
            "时长 \(minutes) 分钟",
            "类型 \(activityName(workout.workoutActivityType))"
        ]
        if let distance = workout.totalDistance {
            let km = distance.doubleValue(for: .meter()) / 1000
            lines.append(String(format: "手表记的距离 %.2f km", km))
        } else {
            lines.append("手表记的距离 无")
        }
        let deviceName = workout.device?.name ?? "（无）"
        let manufacturer = workout.device?.manufacturer ?? "（无）"
        let model = workout.device?.model ?? "（无）"
        lines.append("设备名 \(deviceName)")
        lines.append("厂商 \(manufacturer)，型号 \(model)")
        let sourceName = workout.sourceRevision.source.name
        let sourceBundle = workout.sourceRevision.source.bundleIdentifier
        lines.append("来源 App \(sourceName)（\(sourceBundle)）")
        return lines.joined(separator: "\n")
    }

    private static func describe(locations: [CLLocation]) -> String {
        guard let first = locations.first, let last = locations.last else {
            return "路线读到了，但是空的（0 个点）"
        }
        let minutes = last.timestamp.timeIntervalSince(first.timestamp) / 60
        let lines = [
            "\(locations.count) 个路线点，跨 \(Int(minutes)) 分钟",
            String(format: "起点 %.5f, %.5f", first.coordinate.latitude, first.coordinate.longitude),
            String(format: "终点 %.5f, %.5f", last.coordinate.latitude, last.coordinate.longitude),
            "起点定位精度 \(Int(first.horizontalAccuracy)) 米"
        ]
        return lines.joined(separator: "\n")
    }

    private static func activityName(_ type: HKWorkoutActivityType) -> String {
        switch type {
        case .walking: return "步行"
        case .running: return "跑步"
        case .hiking: return "徒步"
        case .cycling: return "骑行"
        default: return "类型编号 \(type.rawValue)"
        }
    }
}

/// 阶段 0 的空页签：只用来看第 6 个标签在系统标签栏里怎么显示
struct WalkTabPlaceholderView: View {
    var body: some View {
        NavigationStack {
            Text("遛狗功能还在做。这一页先用来验证第 6 个页签的显示。")
                .appFont(.footnote)
                .foregroundStyle(.secondary)
                .navigationTitle("遛狗")
        }
    }
}

/// 攒路线点用的盒子，见 `readLocations(of:)`
private final class WalkProbeLocationBox: @unchecked Sendable {
    var points: [CLLocation] = []
}
