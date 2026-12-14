import AppKit
import SwiftUI

/// 설정, 첫 실행 안내, 터치 시각화 창을 연다.
/// 평소에는 Dock 아이콘 없이(accessory) 지내다가, 창이 하나라도 열려 있으면 regular로 바꿔 포커스를 받는다.
@MainActor
final class WindowManager: NSObject, NSWindowDelegate {
    static let shared = WindowManager()

    enum Kind: String, CaseIterable {
        case settings, onboarding, visualizer

        var title: String {
            switch self {
            case .settings: String(localized: "Retouch 설정")
            case .onboarding: String(localized: "Retouch 시작하기")
            case .visualizer: String(localized: "터치 시각화")
            }
        }

        var size: NSSize {
            switch self {
            case .settings: NSSize(width: 820, height: 600)
            case .onboarding: NSSize(width: 620, height: 500)
            case .visualizer: NSSize(width: 960, height: 600)
            }
        }
    }

    private var windows: [Kind: NSWindow] = [:]

    var openKinds: Set<Kind> { Set(windows.keys) }

    func show(_ kind: Kind) {
        NSApp.setActivationPolicy(.regular)
        if let w = windows[kind] {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let w = makeWindow(kind)
        windows[kind] = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate()
        // accessory에서 막 바뀐 직후에는 앞으로 오지 않을 때가 있어 한 번 더 민다
        DispatchQueue.main.async {
            NSApp.activate()
            w.orderFrontRegardless()
        }
    }

    func showSettings(_ pane: SettingsPane? = nil) {
        if let pane { AppState.shared.settingsPane = pane }
        show(.settings)
    }

    func close(_ kind: Kind) {
        windows[kind]?.close()
    }

    private func makeWindow(_ kind: Kind) -> NSWindow {
        let state = AppState.shared
        let root: AnyView
        switch kind {
        case .settings: root = AnyView(SettingsView().environment(state))
        case .onboarding: root = AnyView(OnboardingView().environment(state))
        case .visualizer: root = AnyView(VisualizerView().environment(state))
        }
        let hc = NSHostingController(rootView: root)
        if kind == .settings {
            hc.sceneBridgingOptions = [.toolbars, .title]
        } else {
            hc.sceneBridgingOptions = []
        }
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        if kind == .settings { style.insert(.fullSizeContentView) }
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: kind.size), styleMask: style, backing: .buffered, defer: false)
        w.contentViewController = hc
        w.title = kind.title
        w.identifier = NSUserInterfaceItemIdentifier("retouch.\(kind.rawValue)")
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.setContentSize(kind.size)
        w.contentMinSize = NSSize(width: kind.size.width * 0.8, height: kind.size.height * 0.75)
        if kind == .settings { w.toolbarStyle = .unified }
        w.center()
        w.setFrameAutosaveName("Retouch.\(kind.rawValue)")
        return w
    }

    func windowWillClose(_ notification: Notification) {
        guard let w = notification.object as? NSWindow,
              let kind = windows.first(where: { $0.value === w })?.key else { return }
        windows[kind] = nil
        if kind == .onboarding { UserDefaults.standard.set(true, forKey: OnboardingView.doneKey) }
        DispatchQueue.main.async {
            // SwiftUI 화면을 바로 내려 시각화의 30Hz 질의 같은 작업을 멈춘다
            w.contentViewController = nil
            if self.windows.isEmpty { NSApp.setActivationPolicy(.accessory) }
        }
    }
}
