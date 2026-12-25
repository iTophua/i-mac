import AppIntents
import Foundation

/// 快捷指令里的三个动作（对标 NookX 的同名动作）：开始 / 更新 / 结束实时活动。
/// 系统「快捷指令」App 会自动发现这几个 `AppIntent`（提取出的元数据在构建产物的
/// `Contents/Resources/Metadata.appintents` 里）。真正的活交给 `IslandLiveActivityCenter`

struct IslandStartLiveActivityIntent: AppIntent {
    static let title: LocalizedStringResource = "开始实时活动"
    static let description = IntentDescription("在灵动岛上显示一个实时活动：进度、倒计时或一行字。同一个标识再开始一次会替换原来的。")
    static let openAppWhenRun = false

    @Parameter(title: "标识", default: "default")
    var identifier: String

    @Parameter(title: "标题")
    var title: String

    @Parameter(title: "说明")
    var detail: String?

    @Parameter(title: "进度（0–1）")
    var progress: Double?

    @Parameter(title: "倒计时（秒）")
    var seconds: Int?

    @Parameter(title: "右侧文字")
    var value: String?

    @Parameter(title: "颜色", default: .pink)
    var color: IslandLiveActivityColor

    func perform() async throws -> some IntentResult {
        let identifier = identifier
        let title = title
        let detail = detail
        let progress = progress
        let seconds = seconds
        let value = value
        let color = color
        try await MainActor.run {
            try IslandLiveActivityCenter.shared.startFromIntent(
                identifier: identifier, title: title, detail: detail,
                progress: progress, seconds: seconds, value: value, color: color
            )
        }
        return .result()
    }
}

struct IslandUpdateLiveActivityIntent: AppIntent {
    static let title: LocalizedStringResource = "更新实时活动"
    static let description = IntentDescription("更新已开始的实时活动的进度、倒计时或文字。")
    static let openAppWhenRun = false

    @Parameter(title: "标识", default: "default")
    var identifier: String

    @Parameter(title: "进度（0–1）")
    var progress: Double?

    @Parameter(title: "倒计时（秒）")
    var seconds: Int?

    @Parameter(title: "标题")
    var title: String?

    @Parameter(title: "说明")
    var detail: String?

    @Parameter(title: "右侧文字")
    var value: String?

    func perform() async throws -> some IntentResult {
        let identifier = identifier
        let progress = progress
        let seconds = seconds
        let title = title
        let detail = detail
        let value = value
        try await MainActor.run {
            try IslandLiveActivityCenter.shared.updateFromIntent(
                identifier: identifier, progress: progress, seconds: seconds,
                title: title, detail: detail, value: value
            )
        }
        return .result()
    }
}

struct IslandEndLiveActivityIntent: AppIntent {
    static let title: LocalizedStringResource = "结束实时活动"
    static let description = IntentDescription("结束灵动岛上的一个实时活动。")
    static let openAppWhenRun = false

    @Parameter(title: "标识", default: "default")
    var identifier: String

    func perform() async throws -> some IntentResult {
        let identifier = identifier
        try await MainActor.run {
            try IslandLiveActivityCenter.shared.endFromIntent(identifier: identifier)
        }
        return .result()
    }
}
