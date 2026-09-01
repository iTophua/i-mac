import Foundation

/// SSH 主机配置仓库（密码不落库——SSH 走密钥/交互式输入）
struct SSHHost: Identifiable, Codable, Hashable {
    var id: Int64
    var name: String
    var host: String
    var port: Int
    var user: String
    var keyPath: String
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

/// 刷新启动台里的 SSH 命令注册
@MainActor
enum SSHCommandRefresher {
    static func refresh() {
        // 先移除旧的
        let oldIDs = UserDefaults.standard.stringArray(forKey: "terminal.ssh.registeredIDs") ?? []
        for id in oldIDs {
            CommandRegistry.shared.unregister(id: "terminal.ssh.\(id)")
        }
        // 重新注册
        var newIDs: [String] = []
        for host in SSHStore.shared.all() {
            let commandID = "terminal.ssh.\(host.id)"
            CommandRegistry.shared.register(
                CommandRegistry.Command(
                    id: commandID,
                    title: "SSH: \(host.name)",
                    subtitle: "终端模块 · \(host.user)@\(host.host)\(host.port != 22 ? ":\(host.port)" : "")",
                    symbolName: "point.3.connected.trianglepath.dotted",
                    keywords: ["ssh", host.name.lowercased(), host.host]
                ) {
                    TerminalModule.shared.connectSSHPublic(host)
                }
            )
            newIDs.append(host.id.description)
        }
        UserDefaults.standard.set(newIDs, forKey: "terminal.ssh.registeredIDs")
    }
}
