import Foundation
import RetouchIPC
import ServiceManagement

/// 로그인 항목. 코어는 SMAppService.agent(KeepAlive LaunchAgent), 메뉴 막대 앱은 SMAppService.mainApp.
enum LoginItems {
    static let corePlist = "local.retouch.core.plist"

    enum State: Equatable {
        case notRegistered, enabled, requiresApproval, notFound

        init(_ s: SMAppService.Status) {
            switch s {
            case .enabled: self = .enabled
            case .requiresApproval: self = .requiresApproval
            case .notFound: self = .notFound
            default: self = .notRegistered
            }
        }

        var text: String {
            switch self {
            case .notRegistered: String(localized: "등록 안 됨")
            case .enabled: String(localized: "켜짐")
            case .requiresApproval: String(localized: "시스템 설정에서 허용 필요")
            case .notFound: String(localized: "번들에서 찾을 수 없음")
            }
        }
    }

    static var core: SMAppService { SMAppService.agent(plistName: corePlist) }

    static var coreState: State { State(core.status) }
    static var mainAppState: State { State(SMAppService.mainApp.status) }

    /// 코어를 등록해 launchd에 올린다.
    /// 등록이 이미 켜짐인데 launchd에 작업이 없으면(`launchctl bootout`으로 내린 경우) 등록을 지웠다가 다시 해서 올린다.
    /// 켜짐이면 register를 부르지 않으므로, 이렇게 하지 않으면 다음 로그인까지 아무도 코어를 띄우지 않는다 (1.0.2)
    static func registerCore() throws {
        if core.status == .enabled {
            guard !coreJobLoaded else { return }
            try? core.unregister()
        }
        try core.register()
    }

    /// launchd의 사용자 영역에 코어 작업이 올라 있는지 (`launchctl print gui/<uid>/local.retouch.core`).
    /// 알 수 없으면 올라 있다고 본다. 멀쩡히 도는 코어의 등록을 지우지 않게
    static var coreJobLoaded: Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["print", "gui/\(getuid())/\(RetouchIPC.coreLabel)"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch { return true }
        guard done.wait(timeout: .now() + 2) == .success else { p.terminate(); return true }
        return p.terminationStatus == 0
    }

    static func unregisterCore() throws {
        guard core.status != .notRegistered else { return }
        try core.unregister()
    }

    static func registerMainApp() throws {
        guard SMAppService.mainApp.status != .enabled else { return }
        try SMAppService.mainApp.register()
    }

    static func unregisterMainApp() throws {
        guard SMAppService.mainApp.status != .notRegistered else { return }
        try SMAppService.mainApp.unregister()
    }

    static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
