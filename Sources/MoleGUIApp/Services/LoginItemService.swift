import Foundation
import ServiceManagement

/// Wraps macOS `SMAppService.mainApp` for optional launch-at-login background SmartDelete listening.
/// Default is OFF. Never installs LaunchAgents manually.
@MainActor
@Observable
final class LoginItemService {
    enum Status: Equatable {
        case enabled
        case disabled
        case requiresApproval
        case notFound
    }

    var status: Status = .disabled
    var lastErrorMessage: String?

    var isEnabled: Bool {
        status == .enabled || status == .requiresApproval
    }

    init() {
        refreshStatus()
    }

    func refreshStatus() {
        switch SMAppService.mainApp.status {
        case .enabled:
            status = .enabled
        case .requiresApproval:
            status = .requiresApproval
        case .notRegistered:
            status = .disabled
        case .notFound:
            status = .notFound
        @unknown default:
            status = .disabled
        }
    }

    func setEnabled(_ enabled: Bool) {
        lastErrorMessage = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            lastErrorMessage = enabled
                ? "无法注册登录启动项（未签名或 ad-hoc 签名构建可能受 macOS 限制）：\(error.localizedDescription)"
                : "取消注册登录启动项失败：\(error.localizedDescription)"
        }
        refreshStatus()
    }

    func openSystemSettingsLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
