import AppKit
import ApplicationServices
import CoreGraphics
import ScreenCaptureKit

/// 权限管理：辅助功能 / 屏幕录制 的检测、申请与系统设置跳转。
/// 检测均为轻量调用，供设置界面与模块启动前检查使用。
@MainActor
final class PermissionManager: ObservableObject {
    static let shared = PermissionManager()

    enum Permission: String, CaseIterable {
        case accessibility = "辅助功能"
        case screenRecording = "屏幕录制"

        var systemSettingsURL: URL? {
            switch self {
            case .accessibility:
                return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
            case .screenRecording:
                return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
            }
        }
    }

    @Published private(set) var accessibilityGranted: Bool
    @Published private(set) var screenRecordingGranted: Bool

    /// 屏幕录制授权在 app 运行中完成、且实测本进程仍截不了屏时置位
    /// （部分系统版本授权即生效——实测能截就不标记，免重启）
    @Published private(set) var needsRelaunchForScreenRecording = false

    /// 屏幕录制实效性探测（模块注入，CoreKit 不直接依赖 ScreenCaptureKit）：
    /// 返回 true = 本进程已可截屏。未注入时按"不可用"处理（保守走重启引导）
    var screenCaptureEffectivenessProbe: (() async -> Bool)?

    nonisolated static let accessibilityDidChange = Notification.Name("iMac.accessibilityDidChange")

    private var pollTimer: Timer?

    private init() {
        accessibilityGranted = Self.checkAccessibility()
        screenRecordingGranted = Self.checkScreenRecording()
    }

    // MARK: - 检测（静态，供任意处调用）

    nonisolated static func checkAccessibility() -> Bool {
        AXIsProcessTrusted()
    }

    nonisolated static func checkScreenRecording() -> Bool {
        // CGPreflightScreenCaptureAccess 为官方推荐检测方式（macOS 10.15+）
        CGPreflightScreenCaptureAccess()
    }

    /// 全盘访问检测：探测一个仅在全盘访问授权后可读的系统文件。
    /// TCC 拦截 stat/read——读不到即未授权（清理模块扫废纸篓等需要它）
    nonisolated static func checkFullDiskAccess() -> Bool {
        FileManager.default.isReadableFile(atPath: "/Library/Preferences/com.apple.Bluetooth.plist")
    }

    /// 全盘访问的系统设置直达链接
    nonisolated static let fullDiskAccessSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles"
    )

    // MARK: - 申请

    /// 弹出系统辅助功能授权引导（带提示弹窗），随后轮询状态直到授权
    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        accessibilityGranted = AXIsProcessTrustedWithOptions(options)
        startPolling(.accessibility)
    }

    /// 请求屏幕录制权限。CGRequestScreenCaptureAccess() 在新版 macOS 上
    /// 不可靠（参考 Thaw：改用 SCShareableContent 触发系统授权弹窗）；
    /// 弹窗只出现一次，用户在系统设置中开启后由轮询探测接管。
    func requestScreenRecording() {
        SCShareableContent.getWithCompletionHandler { _, _ in
            // 空回调：仅为触发系统的屏幕录制授权引导
        }
        startPolling(.screenRecording)
    }

    func openSystemSettings(for permission: Permission) {
        if let url = permission.systemSettingsURL {
            NSWorkspace.shared.open(url)
            startPolling(permission)
        }
    }

    /// 立即刷新一次全部状态；翻转时广播并联动依赖系统
    func refresh() {
        let oldAX = accessibilityGranted
        let oldSR = screenRecordingGranted
        accessibilityGranted = Self.checkAccessibility()
        screenRecordingGranted = Self.checkScreenRecording()

        if accessibilityGranted != oldAX {
            // 辅助功能授权即时生效；重初始化依赖 AX 的系统（Thaw 菜单栏管理等）
            NotificationCenter.default.post(name: Self.accessibilityDidChange, object: nil)
        }
        if screenRecordingGranted != oldSR, screenRecordingGranted {
            // 授权在运行中完成：系统设置里打开开关 ≠ 本进程立刻可截屏。
            // 实测抓一帧判定——能截就免重启生效；实测仍不行才标记，
            // 由各截图入口的 gate 弹一键重启。
            probeScreenCaptureEffectiveness()
        }
    }

    /// 授权翻转后的实效性探测去重
    private var isProbingScreenCapture = false

    private func probeScreenCaptureEffectiveness() {
        guard !isProbingScreenCapture else { return }
        isProbingScreenCapture = true
        Task { [weak self] in
            guard let self else { return }
            var effective = await (self.screenCaptureEffectivenessProbe?() ?? false)
            if !effective {
                // 授权传播可能有短暂延迟：失败后稍候重试一次再下结论
                try? await Task.sleep(for: .milliseconds(600))
                effective = await (self.screenCaptureEffectivenessProbe?() ?? false)
            }
            self.isProbingScreenCapture = false
            self.needsRelaunchForScreenRecording = !effective
        }
    }

    /// 重启 app（屏幕录制授权生效需新进程）
    func relaunchToApplyPermissions() {
        guard let bundleURL = Bundle.main.bundleURL as URL? else { return }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        Task {
            _ = try? await NSWorkspace.shared.openApplication(at: bundleURL, configuration: cfg)
            try? await Task.sleep(for: .milliseconds(300))
            NSApp.terminate(nil)
        }
    }

    /// 模块启动前的权限校验：缺失时返回 false 并触发引导
    func ensure(_ permissions: [Permission]) -> Bool {
        refresh()
        var allGranted = true
        for permission in permissions {
            switch permission {
            case .accessibility:
                if !accessibilityGranted {
                    requestAccessibility()
                    allGranted = false
                }
            case .screenRecording:
                if !screenRecordingGranted {
                    requestScreenRecording()
                    allGranted = false
                }
            }
        }
        return allGranted
    }

    /// 屏幕录制"已授权但本进程实测仍截不了屏"的拦截（探测见
    /// probeScreenCaptureEffectiveness）。返回 false 表示本次操作不继续；
    /// 弹窗一键重启，免去用户手动退出再打开（设置页也有同样入口）。
    /// 必须在 ensure(.screenRecording) 通过后调用。
    @discardableResult
    func gateScreenRecordingEffectiveness() -> Bool {
        guard needsRelaunchForScreenRecording else { return true }
        let alert = NSAlert()
        alert.messageText = "重启 iMac 以生效屏幕录制授权"
        alert.informativeText = "屏幕录制权限已在系统设置中开启，但本进程实测仍无法截屏，需要重启一次。重启后无需再次授权。"
        alert.addButton(withTitle: "立即重启")
        alert.addButton(withTitle: "稍后")
        alert.alertStyle = .informational
        if alert.runModal() == .alertFirstButtonReturn {
            relaunchToApplyPermissions()
        }
        return false
    }

    // MARK: - 轮询（授权流程完成后自动停止）

    private func startPolling(_ permission: Permission) {
        pollTimer?.invalidate()
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.refresh()
                let granted: Bool
                switch permission {
                case .accessibility: granted = self.accessibilityGranted
                case .screenRecording: granted = self.screenRecordingGranted
                }
                if granted {
                    self.pollTimer?.invalidate()
                    self.pollTimer = nil
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }
}
