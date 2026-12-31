import ActivityKit
import Foundation

/// 与 Android 端实时通知字段对齐的灵动岛 Live Activity 属性。
/// 该文件同时编入 Runner 与 DjcRunWidget（共享定义，字段结构改动需两端重新构建）。
struct DjcRunAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// 当前状态描述（准备中 / 正在登录 1/2 / 账号 1/1 · xxx · 活动 2/10：xxx / 正在执行收尾流程…）
        var statusText: String
        /// 状态栏胶囊/锁屏短文本（如 `1/1 账号`）
        var shortText: String
        /// 总体进度 0-1
        var progress: Double
        /// 状态更新时间
        var updatedAt: Date
    }

    /// 本次运行开始时间（灵动岛计时器展示已用时）
    var startedAt: Date
}
