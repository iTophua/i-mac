import AppKit
import Foundation
import SwiftUI

/// 命令入口自己声明的配色：注册方说明「我是什么颜色」，启动台原样使用——
/// 插件按清单里的 color 声明，启动台用它给插件的命令图标染色。内置模块不带它，
/// 由启动台按归属取内置配色。
struct CommandAccent: Equatable {
    /// 入口磁贴的渐变（左上 → 右下）
    let gradient: [Color]
    /// 磁贴的微光
    let glow: Color

    /// 由十六进制颜色来（`#RRGGBB` 或 `RRGGBB`，大小写都行）。
    /// 别的写法一律返回 nil——调用方退回默认配色，不让一个写错的颜色把入口弄没。
    ///
    /// 过亮 / 过暗的夹到中间亮度：磁贴上是白色符号，两头都压不住。上档夹在
    /// 0.45–0.84，下档再压到上档的 0.78，同一个颜色在浅色 / 深色面板上是同一块磁贴
    init?(hex text: String) {
        var digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.count == 6, digits.allSatisfy(\.isHexDigit), let value = UInt32(digits, radix: 16) else {
            return nil
        }
        let base = NSColor(
            calibratedRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        base.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        let top = min(max(brightness, 0.45), 0.84)
        let deep = top * 0.78
        gradient = [
            Color(NSColor(calibratedHue: hue, saturation: saturation, brightness: top, alpha: 1)),
            Color(NSColor(calibratedHue: hue, saturation: saturation, brightness: deep, alpha: 1)),
        ]
        glow = gradient[0]
    }
}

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
        /// 入口配色的可选声明（见 CommandAccent）：目前只有插件的命令按清单带上它；
        /// nil = 插件命令用插件模块的默认色，内置命令由启动台按归属取内置配色
        var accent: CommandAccent?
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
