import ActivityKit
import SwiftUI
import WidgetKit

/// 运行中灵动岛 / 锁屏 Live Activity（对齐 Android 端超级岛实时通知）。
struct DjcRunLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DjcRunAttributes.self) { context in
            // 锁屏 Live Activity / 顶部横幅
            LockScreenRunView(context: context)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 3) {
                        Label("小助手运行中", systemImage: "figure.run")
                            .font(.caption.bold())
                            .foregroundStyle(.green)
                        Text(context.attributes.startedAt, style: .timer)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.shortText)
                        .font(.caption.bold())
                        .foregroundStyle(.green)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(context.state.statusText)
                            .font(.footnote)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        ProgressView(value: context.state.progress)
                            .tint(.green)
                    }
                }
            } compactLeading: {
                Image(systemName: "figure.run")
                    .font(.caption2.bold())
                    .foregroundStyle(.green)
            } compactTrailing: {
                Text(context.state.shortText)
                    .font(.caption2.bold())
                    .foregroundStyle(.green)
                    .frame(maxWidth: 64)
            } minimal: {
                Image(systemName: "figure.run")
                    .font(.caption2.bold())
                    .foregroundStyle(.green)
            }
            .widgetURL(URL(string: "djcmobile://run"))
            .keylineTint(.green)
        }
    }
}

private struct LockScreenRunView: View {
    let context: ActivityViewContext<DjcRunAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center) {
                Label("小助手运行中", systemImage: "figure.run")
                    .font(.footnote.bold())
                    .foregroundStyle(.green)
                Spacer()
                Text(context.state.shortText)
                    .font(.caption.bold())
                    .foregroundStyle(.green)
            }
            Text(context.state.statusText)
                .font(.subheadline)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            ProgressView(value: context.state.progress)
                .tint(.green)
            HStack {
                Text("已用时")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(context.attributes.startedAt, style: .timer)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Text(context.state.updatedAt, style: .time)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
    }
}
