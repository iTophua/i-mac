import AppKit
import Foundation

/// 命令注册中心：各模块把自身功能注册为命令，启动台命令面板统一消费。
/// 这是「八个功能一个 app」的核心组织方式。
@MainActor
final class CommandRegistry: ObservableObject {
    struct Command: Identifiable, Hashable {
        /// 唯一标识，惯例 "<module>.<action>"
        let id: String
        let title: String
        let subtitle: String
        let symbolName: String
        /// 搜索关键字（含拼音/英文缩写）
        let keywords: [String]
        /// 执行动作
        let action: () -> Void

        static func == (lhs: Command, rhs: Command) -> Bool { lhs.id == rhs.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    static let shared = CommandRegistry()

    @Published private(set) var commands: [Command] = []

    private init() {}

    func register(_ command: Command) {
        commands.removeAll { $0.id == command.id }
        commands.append(command)
        commands.sort { $0.title < $1.title }
    }

    func unregister(id: String) {
        commands.removeAll { $0.id == id }
    }

    func perform(id: String) {
        commands.first { $0.id == id }?.action()
    }
}
