import AppKit
import ApplicationServices
import CoreGraphics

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

    // MARK: - 申请

    /// 弹出系统辅助功能授权引导（带提示弹窗），随后轮询状态直到授权
    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        accessibilityGranted = AXIsProcessTrustedWithOptions(options)
        startPolling(.accessibility)
    }

    /// 请求屏幕录制权限（系统弹窗只出现一次；用户需在系统设置中手动开启后重启 app）
    func requestScreenRecording() {
        screenRecordingGranted = CGRequestScreenCaptureAccess()
        startPolling(.screenRecording)
    }

    func openSystemSettings(for permission: Permission) {
        if let url = permission.systemSettingsURL {
            NSWorkspace.shared.open(url)
            startPolling(permission)
        }
    }

    /// 立即刷新一次全部状态
    func refresh() {
        accessibilityGranted = Self.checkAccessibility()
        screenRecordingGranted = Self.checkScreenRecording()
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
