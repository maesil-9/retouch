import AppKit
import RetouchConfig
import RetouchIPC
import SwiftUI

/// Retouch.app: 메뉴 막대와 설정 창. 권한이 필요 없고, 제스처는 코어(RetouchCore)가 처리한다.
/// 이 앱을 끄거나 이 앱이 죽어도 제스처와 멈춤은 그대로 동작한다.
@main
struct RetouchMenuBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private var state: AppState { AppState.shared }

    init() {
        Snapshot.prepareHome()
        if !Snapshot.active { SingleInstance.claim() }
    }

    var body: some Scene {
        MenuBarExtra(isInserted: .constant(!Snapshot.active)) {
            MenuBarContent()
                .environment(state)
        } label: {
            MenuBarLabel()
                .environment(state)
        }
        .menuBarExtraStyle(.menu)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("설정…") { WindowManager.shared.show(.settings) }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .appTermination) {
                Button("Retouch 끄기") { AppState.shared.quitRetouch() }
                    .keyboardShortcut("q", modifiers: .command)
            }
        }
    }
}

/// 메뉴 막대 앱은 하나만 뜬다. 다른 메뉴 막대 앱이 이미 떠 있으면 메뉴 막대 아이콘을 만들기 전에 끝나고,
/// 사람이 연 것이면 떠 있는 앱에 설정 창을 열게 한다
enum SingleInstance {
    nonisolated(unsafe) private static var lockFD: Int32 = -1

    static func claim() {
        // 언어를 바꾸려고 다시 시작할 때는 앞의 앱이 아직 끝나는 중일 수 있어 3초까지 기다린다
        switch MenuAppLock.acquire(wait: 3) {
        case .acquired(let fd):
            lockFD = fd
        case .unavailable:
            NSLog("Retouch: 메뉴 막대 앱 잠금 파일을 열 수 없어 잠금 없이 뜸")
        case .heldByAnother:
            if !CommandLine.arguments.contains("--background") {
                DistributedNotificationCenter.default().postNotificationName(
                    .init(RetouchIPC.showSettingsNotification), object: nil, userInfo: nil, deliverImmediately: true)
            }
            exit(0)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // 창을 닫고 끈 뒤 다시 켤 때 창이 저절로 열리지 않게 한다
        UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": false])
        NSApp.setActivationPolicy(.accessory)
    }

    @MainActor
    func applicationDidFinishLaunching(_ notification: Notification) {
        if Snapshot.active { Snapshot.run(); return }
        // 코어가 사람의 요청으로 끝나면 이 앱도 끝난다
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(RetouchIPC.didQuitNotification), object: nil, queue: .main
        ) { _ in NSApp.terminate(nil) }
        // Finder에서 연 것이 코어로 가면 코어가 이 알림으로 설정 창을 열게 한다
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(RetouchIPC.showSettingsNotification), object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { WindowManager.shared.show(.settings) } }
        // 코어가 띄웠으면(--background) 창을 열지 않는다. 사람이 열었으면 코어도 띄운다
        let background = CommandLine.arguments.contains("--background")
        // 코어가 Finder의 다시 열기를 받아 이 앱을 띄웠으면 설정 창을 연다 (코어는 이미 떠 있다)
        let fromCore = CommandLine.arguments.contains("--settings")
        // 언어를 바꾸려고 다시 시작했으면 설정 창을 다시 연다
        let relaunched = UserDefaults.standard.bool(forKey: RelaunchFlag.key)
        if relaunched { UserDefaults.standard.removeObject(forKey: RelaunchFlag.key) }
        if fromCore || relaunched { WindowManager.shared.show(.settings) }
        if !background && !fromCore {
            CoreLaunch.requestStart()
            // launchd에서 내려간 코어(launchctl bootout)를 다시 올린다. 등록이 켜짐일 때만 (처음 설치는 안내 창이 등록한다)
            if LoginItems.coreState == .enabled {
                do { try LoginItems.registerCore() } catch { NSLog("Retouch: 코어를 다시 올리지 못함: \(error)") }
            }
        }
        let state = AppState.shared
        state.startPolling()
        if !background && !UserDefaults.standard.bool(forKey: OnboardingView.doneKey) {
            WindowManager.shared.show(.onboarding)
        }
    }

    @MainActor
    func applicationWillTerminate(_ notification: Notification) {
        AppState.shared.flushPendingSave()
    }

    /// 마지막 창을 닫아도 메뉴 막대 앱은 남는다
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Finder에서 앱을 다시 열면 설정 창을 보여 준다
    @MainActor
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { WindowManager.shared.show(.settings) }
        return true
    }
}
