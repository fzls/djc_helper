import ActivityKit
import Foundation
import UserNotifications

/// 运行中灵动岛 Live Activity 管理（对齐 Android 端 DjcRunService 超级岛实时通知）。
/// 仅在 iOS 16.2+ 生效；所有方法线程安全（ActivityKit 调用统一走主线程 Task）。
@available(iOS 16.2, *)
final class DjcLiveActivityManager {
    static let shared = DjcLiveActivityManager()

    private var activity: Activity<DjcRunAttributes>?
    private var lastProgress: Double = 0

    /// 运行开始：请求系统启动 Live Activity（未授权/系统关闭 Live Activities 时静默跳过）
    func start(startedAt: Date) {
        guard activity == nil else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let attributes = DjcRunAttributes(startedAt: startedAt)
        let state = DjcRunAttributes.ContentState(
            statusText: "正在准备运行…",
            shortText: "准备中",
            progress: 0,
            updatedAt: Date()
        )
        activity = try? Activity<DjcRunAttributes>.request(
            attributes: attributes,
            content: .init(state: state, staleDate: nil)
        )
    }

    /// 运行进度刷新（与 Android 端 buildRunNotificationArgs 的文案口径一致）
    func update(statusText: String, shortText: String, progressPerMille: Int) {
        let progress = Double(max(0, min(progressPerMille, 1000))) / 1000.0
        lastProgress = progress
        update(state: .init(
            statusText: statusText,
            shortText: shortText,
            progress: progress,
            updatedAt: Date()
        ))
    }

    /// 点了停止按钮：文案切「正在停止…」，保持 Live Activity 直到收尾
    func markStopping() {
        update(state: .init(
            statusText: "已请求停止，等待当前活动结束后停止",
            shortText: "停止中",
            progress: lastProgress,
            updatedAt: Date()
        ))
    }

    /// 运行收尾：先以完成态保留约 2.5 秒（岛上有结束态），再按系统策略移除；
    /// 仅当定时触发或 App 退到后台时（notifyResult）另发本地结果通知（用户手动划掉，点击回 App）。
    func finish(notifyResult: Bool, title: String, summary: String, shortText: String, recordId: String) {
        let finalState = DjcRunAttributes.ContentState(
            statusText: "\(title)（\(summary)）",
            shortText: shortText.isEmpty ? "已结束" : shortText,
            progress: lastProgress,
            updatedAt: Date()
        )
        if let activity = activity {
            self.activity = nil
            let dismissal = Date().addingTimeInterval(2.5)
            Task {
                await activity.end(
                    .init(state: finalState, staleDate: nil),
                    dismissalPolicy: .after(dismissal)
                )
            }
        }
        if notifyResult {
            postResultNotification(title: title, body: summary, recordId: recordId)
        }
    }

    private func update(state: DjcRunAttributes.ContentState) {
        guard let activity = activity else { return }
        Task {
            await activity.update(.init(state: state, staleDate: nil))
        }
    }

    /// 运行结果本地通知（对齐 Android djc_helper_result 渠道：静音、非常驻、点击回 App）
    private func postResultNotification(title: String, body: String, recordId: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = nil
        content.userInfo = recordId.isEmpty ? [:] : ["djc_run_record_id": recordId]
        let request = UNNotificationRequest(
            identifier: "djc_run_result-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }
}
