import AppKit
import RetouchConfig
import RetouchCoreKit
import RetouchIPC

// Retouch 코어. 로그인 항목(LaunchAgent, KeepAlive)으로 돈다. 메뉴 막대 앱과 따로 돌아
// 앱이 죽어도 제스처, 멈춤, 승인 패널은 살아 있다.
//   --dry-run  관찰만 (이벤트를 막지 않고, 동작을 보내지 않고, 프로세스를 세우지 않음)
//   --no-gate  이벤트 탭을 쓰지 않음
//   --no-xpc   XPC 서비스를 열지 않음 (launchd 밖에서 시험할 때)
//   --exit-after 초   시험용: 그 시간이 지나면 스스로 끝냄
//   --home 폴더       시험용: 설정과 상태를 그 폴더 아래에 둠
setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let options = CoreOptions.parse(CommandLine.arguments)
// 설정 경로는 Core를 만들기 전에 정해야 한다 (Core의 저장소가 만들어질 때 경로를 읽는다)
if let h = options.home { RetouchPaths.overrideHome = URL(fileURLWithPath: h, isDirectory: true) }
/// 꺼 둔 상태에서 깨어났을 때 들어온 연결을 모두 거절한다
final class RejectAllConnections: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool { false }
}
// launchd 아래에서: 사람이 메뉴에서 껐거나 로그인할 때 열기가 꺼져 있으면 바로 끝낸다 (0으로 끝나 다시 뜨지 않는다)
if ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == RetouchIPC.coreLabel {
    let cfg = (try? Data(contentsOf: RetouchPaths.config)).flatMap { try? RetouchConfiguration.decode($0) } ?? RetouchConfiguration()
    guard CoreLaunch.shouldRunNow(openAtLogin: cfg.openAtLogin) else {
        FileHandle.standardError.write("Retouch 코어: 꺼 둔 상태라 뜨지 않음\n".data(using: .utf8)!)
        // 명령줄, 훅, MCP가 연결해서 깨웠을 수 있다. 그 연결을 받지 않고 끝나면 메시지가 launchd 큐에 남아
        // launchd가 10초마다 코어를 다시 띄운다. 거절해서 큐를 비운 뒤 끝낸다 (1.0.2). 연결한 쪽은 바로 실패를 받는다
        let rejecter = RejectAllConnections()
        let listener = NSXPCListener(machServiceName: RetouchIPC.machServiceName)
        listener.delegate = rejecter
        listener.resume()
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        exit(0)
    }
    CoreLaunch.markRunning()
}
let core = Core(options: options)
/// 코어는 Retouch.app 안의 NSApplication이라 LaunchServices에는 Retouch 앱으로 올라 있다.
/// Finder에서 Retouch를 열면 다시 열기가 코어로 올 수 있으니, 메뉴 막대 앱에 설정 창을 열게 넘긴다 (1.0.2)
final class CoreAppDelegate: NSObject, NSApplicationDelegate {
    let core: Core
    init(core: Core) { self.core = core }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        core.showSettingsInMenuApp()
        return false
    }
}
let delegate = CoreAppDelegate(core: core)
app.delegate = delegate
core.start()
app.run()
