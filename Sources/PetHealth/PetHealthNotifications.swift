import Foundation
import SwiftUI
import UIKit
import UserNotifications

/// 推送落地的目标页：点通知直达对应宠物的异常详情
struct PetHealthDeepLink: Equatable {
    var petID: UUID?
    var alertID: UUID?
    var kind: HealthAlertKind?
}

/// APNs 与本机通知的桥接层。
/// AppDelegate 收到 deviceToken / 用户点通知后，都通过这里回传给 SwiftUI 层。
final class PetHealthPushBridge: NSObject, ObservableObject {

    static let shared = PetHealthPushBridge()

    @Published private(set) var deviceTokenHex: String = ""
    @Published var pendingLink: PetHealthDeepLink?
    /// 每次点通知自增，供 App 层做标签切换；pendingLink 会被业务视图消费后清空，不适合直接当切换信号
    @Published private(set) var tapTick: Int = 0
    @Published private(set) var authorizationGranted: Bool = false

    private override init() {
        super.init()
    }

    func handle(deviceToken data: Data) {
        let hex = data.map { String(format: "%02x", $0) }.joined()
        DispatchQueue.main.async {
            self.deviceTokenHex = hex
        }
    }

    func handleTap(userInfo: [AnyHashable: Any]) {
        let petID = (userInfo["pet_id"] as? String).flatMap(UUID.init(uuidString:))
        let alertID = (userInfo["alert_id"] as? String).flatMap(UUID.init(uuidString:))
        let kind = (userInfo["kind"] as? String).flatMap(HealthAlertKind.init(rawValue:))
        DispatchQueue.main.async {
            self.pendingLink = PetHealthDeepLink(petID: petID, alertID: alertID, kind: kind)
            self.tapTick += 1
        }
    }

    /// 由 URL Scheme 或推送统一调用的跳转入口
    func requestHealthTab(petID: UUID?) {
        pendingLink = PetHealthDeepLink(petID: petID, alertID: nil, kind: nil)
        tapTick += 1
    }

    func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            DispatchQueue.main.async {
                self.authorizationGranted = granted
                if granted {
                    UIApplication.shared.registerForRemoteNotifications()
                }
            }
        }
    }

    func refreshAuthorizationStatus() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            DispatchQueue.main.async {
                self.authorizationGranted = settings.authorizationStatus == .authorized
                    || settings.authorizationStatus == .provisional
            }
        }
    }

    /// 本地告警即时通知（未接入 APNs 时也能验证提醒链路）
    func scheduleLocalNotification(for alert: HealthAlert) {
        let content = UNMutableNotificationContent()
        content.title = alert.kind.title
        content.body = alert.message
        content.sound = .default
        content.userInfo = [
            "pet_id": alert.petID.uuidString,
            "alert_id": alert.id.uuidString,
            "kind": alert.kind.rawValue
        ]
        let request = UNNotificationRequest(
            identifier: "pet-health-\(alert.id.uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }
}

/// SwiftUI 生命周期下挂载 AppDelegate，只负责推送注册与通知回调转发
final class PetHealthAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        PetHealthPushBridge.shared.refreshAuthorizationStatus()

        // 冷启动：用户点通知把 App 从被杀状态拉起
        if let response = launchOptions?[.remoteNotification] as? [AnyHashable: Any] {
            PetHealthPushBridge.shared.handleTap(userInfo: response)
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PetHealthPushBridge.shared.handle(deviceToken: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // 模拟器或未开启 Push 能力时会走到这里，不阻断主流程
        print("[PetHealth] APNs 注册失败：\(error.localizedDescription)")
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .badge])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        PetHealthPushBridge.shared.handleTap(userInfo: response.notification.request.content.userInfo)
        completionHandler()
    }
}
