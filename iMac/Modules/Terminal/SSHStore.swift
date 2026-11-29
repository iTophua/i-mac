import Foundation

/// SSH 主机配置仓库（密码不落库——SSH 走密钥/交互式输入）
struct SSHHost: Identifiable, Codable, Hashable {
    var id: Int64
    var name: String
    var host: String
    var port: Int
    var user: String
    var keyPath: String

    /// 存库前去掉首尾空白——带进 ssh 命令就是另一个主机名 / 用户名
    var trimmed: SSHHost {
        var copy = self
        copy.name = name.trimmingCharacters(in: .whitespaces)
        copy.host = host.trimmingCharacters(in: .whitespaces)
        copy.user = user.trimmingCharacters(in: .whitespaces)
        copy.keyPath = keyPath.trimmingCharacters(in: .whitespaces)
        return copy
    }

    /// 能拼出一条有效的 ssh 命令：名称、主机、用户名非空，主机 / 用户名中间不含空白
    /// （ssh root@my server 连不上任何东西）
    var isValid: Bool {
        let copy = trimmed
        return !copy.name.isEmpty && !copy.host.isEmpty && !copy.user.isEmpty
            && !copy.host.contains(where: \.isWhitespace)
            && !copy.user.contains(where: \.isWhitespace)
    }
}

final class SSHStore {
    static let shared = SSHStore()

    private let key = "terminal.sshHosts"

    private init() {}

    func all() -> [SSHHost] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let hosts = try? JSONDecoder().decode([SSHHost].self, from: data)
        else { return [] }
        return hosts
    }

    func save(_ hosts: [SSHHost]) {
        if let data = try? JSONEncoder().encode(hosts) {
            UserDefaults.standard.set(data, forKey: key)
        }
        // 刷新启动台 SSH 命令
        Task { @MainActor in
            SSHCommandRefresher.refresh()
        }
    }

    func add(_ host: SSHHost) {
        var hosts = all()
        hosts.removeAll { $0.id == host.id }
        hosts.append(host)
        save(hosts)
    }

    func delete(id: Int64) {
        var hosts = all()
        hosts.removeAll { $0.id == id }
        save(hosts)
    }
}

/// 启动台里的 SSH 直连命令（终端模块启用期间注册）
@MainActor
enum SSHCommandRefresher {
    static let commandIDPrefix = "terminal.ssh."

    static func command(for host: SSHHost) -> CommandRegistry.Command {
        CommandRegistry.Command(
            id: commandIDPrefix + host.id.description,
            title: "SSH: \(host.name)",
            subtitle: "终端模块 · \(host.user)@\(host.host)\(host.port != 22 ? ":\(host.port)" : "")",
            symbolName: "point.3.connected.trianglepath.dotted",
            keywords: ["ssh", host.name.lowercased(), host.host]
        ) {
            TerminalModule.shared.connectSSHPublic(host)
        }
    }

    /// 按 id 前缀整批摘掉（不另存一份 id 清单，清单和实际注册的会走散）
    static func unregisterAll() {
        for command in CommandRegistry.shared.commands where command.id.hasPrefix(commandIDPrefix) {
            CommandRegistry.shared.unregister(id: command.id)
        }
    }

    static func refresh() {
        unregisterAll()
        // 终端模块停用时不在启动台挂 SSH 命令——点了会拉起一个已停用模块的抽屉
        guard ModuleRegistry.shared.isEnabled("terminal") else { return }
        for host in SSHStore.shared.all() {
            CommandRegistry.shared.register(command(for: host))
        }
    }
}
