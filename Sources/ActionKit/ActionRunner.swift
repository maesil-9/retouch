import AppKit
import ApplicationServices
import Foundation
import RetouchConfig

/// 동작을 실행할 때의 주변 사정
public struct ActionContext: Sendable {
    public var frontBundleID: String?
    /// 커서 위치 (전역, 왼쪽 위 원점. CGEvent와 같은 좌표)
    public var cursor: CGPoint
    /// 제스처가 덧붙인 정보 (예: Magic Mouse 창 이동의 "move" / "resize")
    public var info: String?
    public init(frontBundleID: String?, cursor: CGPoint, info: String? = nil) {
        self.frontBundleID = frontBundleID; self.cursor = cursor; self.info = info
    }

    public static func current(info: String? = nil) -> ActionContext {
        ActionContext(frontBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                      cursor: CGEvent(source: nil)?.location ?? .zero, info: info)
    }
}

public enum ActionOutcome: Sendable, Equatable {
    case done(String)
    /// 에이전트 동작은 코어가 처리한다
    case agent(Semantic)
    /// 창 이동과 크기 조절 모드를 시작해야 한다 (코어가 WindowMover를 돌린다)
    case startMoveResize
    case nothing
    case failed(String)
}

/// 의미 동작을 맨 앞 앱에 맞는 키로 번역해 실행한다.
public final class ActionRunner: @unchecked Sendable {
    /// 앱별 어댑터. 기본 키와 다른 앱만 적는다.
    public var adapters: [String: [Semantic: String]] = ActionRunner.builtinAdapters

    public static let defaultKeys: [Semantic: String] = [
        .tabNext: "ctrl+tab", .tabPrevious: "ctrl+shift+tab", .tabClose: "cmd+w", .tabReopen: "cmd+shift+t",
        .tabNew: "cmd+t", .pageReload: "cmd+r", .appQuit: "cmd+q", .windowMinimize: "cmd+m",
        .editCopy: "cmd+c", .editPaste: "cmd+v", .fileNew: "cmd+n", .fileOpen: "cmd+o", .fileSave: "cmd+s",
        .missionControl: "ctrl+up", .spaceLeft: "ctrl+left", .spaceRight: "ctrl+right",
    ]

    public static let builtinAdapters: [String: [Semantic: String]] = {
        let editorTabs: [Semantic: String] = [.tabNext: "cmd+opt+right", .tabPrevious: "cmd+opt+left"]
        let bracketTabs: [Semantic: String] = [.tabNext: "cmd+shift+]", .tabPrevious: "cmd+shift+["]
        return [
            "com.microsoft.VSCode": editorTabs,
            "com.microsoft.VSCodeInsiders": editorTabs,
            "com.todesktop.230313mzl4w4u92": editorTabs, // Grok Build (옛 Cursor)
            "com.exafunction.windsurf": editorTabs,
            "com.apple.Terminal": bracketTabs,
            "com.googlecode.iterm2": bracketTabs,
            "com.apple.dt.Xcode": bracketTabs.merging([.tabClose: "cmd+w"]) { $1 },
            "com.mitchellh.ghostty": bracketTabs,
            "dev.warp.Warp-Stable": bracketTabs,
            "com.jetbrains.intellij": [.tabNext: "ctrl+shift+right", .tabPrevious: "ctrl+shift+left", .tabClose: "cmd+w"],
        ]
    }()

    public let windows = WindowOps()

    public init() {}

    public func keys(for s: Semantic, bundleID: String?) -> String? {
        if let b = bundleID, let k = adapters[b]?[s] { return k }
        return Self.defaultKeys[s]
    }

    public func perform(_ spec: ActionSpec, _ ctx: ActionContext) -> ActionOutcome {
        if let s = spec.semantic { return perform(semantic: s, ctx) }
        if let k = spec.keys {
            guard let combo = KeyCombo(k) else { return .failed(String(localized: "단축키를 읽지 못함: \(k)")) }
            KeySender.send(combo)
            return .done(combo.display)
        }
        if let c = spec.click { return click(c, ctx) }
        if let l = spec.launch { return Launcher.launch(l) }
        if let u = spec.url { return Launcher.open(url: u) }
        if let s = spec.shortcut { return Launcher.runShortcut(s) }
        if let a = spec.appleScript { return Launcher.runAppleScript(a) }
        return .nothing
    }

    public func perform(semantic s: Semantic, _ ctx: ActionContext) -> ActionOutcome {
        if s.handledByCore { return .agent(s) }
        switch s {
        case .none:
            return .nothing
        case .linkOpenInNewTab:
            MouseSender.click(at: ctx.cursor, button: .left, flags: .maskCommand)
            return .done(s.name)
        case .tabSelectUnderCursor:
            MouseSender.click(at: ctx.cursor, button: .left, flags: [])
            return .done(s.name)
        case .windowZoom:
            return windows.zoom(at: ctx.cursor) ? .done(s.name) : .failed(String(localized: "창을 찾지 못함"))
        case .windowMinimize:
            // 커서 아래 창을 최소화한다. 창을 못 찾으면 ⌘M
            if windows.minimize(at: ctx.cursor) { return .done(s.name) }
        case .windowMaximize:
            return windows.maximize(at: ctx.cursor) ? .done(s.name) : .failed(String(localized: "창을 찾지 못함"))
        case .windowRestore:
            return windows.restore(at: ctx.cursor) ? .done(s.name) : .failed(String(localized: "되돌릴 크기가 없음"))
        case .windowLeftHalf, .windowRightHalf:
            return windows.half(at: ctx.cursor, left: s == .windowLeftHalf) ? .done(s.name) : .failed(String(localized: "창을 찾지 못함"))
        case .windowMoveResize:
            return .startMoveResize
        case .desktopShow:
            if SystemOps.dock("com.apple.showdesktop.awake") { return .done(s.name) }
            return .failed(String(localized: "데스크톱 보기를 보내지 못함"))
        case .missionControl:
            if SystemOps.dock("com.apple.expose.awake") { return .done(s.name) }
        case .launchBrowser:
            return Launcher.launch("defaultBrowser")
        case .launchFinder:
            return Launcher.launch("finder")
        default:
            break
        }
        guard let k = keys(for: s, bundleID: ctx.frontBundleID), let combo = KeyCombo(k) else {
            return .failed(String(localized: "\(s.name): 보낼 키가 없음"))
        }
        KeySender.send(combo)
        return .done(s.name)
    }

    private func click(_ kind: String, _ ctx: ActionContext) -> ActionOutcome {
        switch kind {
        case "middle": MouseSender.click(at: ctx.cursor, button: .center, flags: [])
        case "right": MouseSender.click(at: ctx.cursor, button: .right, flags: [])
        case "cmd": MouseSender.click(at: ctx.cursor, button: .left, flags: .maskCommand)
        default: return .failed(String(localized: "알 수 없는 클릭: \(kind)"))
        }
        return .done(String(localized: "클릭"))
    }
}

// MARK: 키와 마우스

public enum KeySender {
    /// 물리 키보드의 수정 키 상태와 섞이지 않게 별도 상태의 원천을 쓴다
    static let source = CGEventSource(stateID: .privateState)

    public static func flags(_ m: KeyCombo.Modifiers) -> CGEventFlags {
        var f: CGEventFlags = []
        if m.contains(.command) { f.insert(.maskCommand) }
        if m.contains(.shift) { f.insert(.maskShift) }
        if m.contains(.option) { f.insert(.maskAlternate) }
        if m.contains(.control) { f.insert(.maskControl) }
        if m.contains(.function) { f.insert(.maskSecondaryFn) }
        return f
    }

    public static func send(_ combo: KeyCombo) {
        let f = flags(combo.modifiers)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: combo.keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: combo.keyCode, keyDown: false) else { return }
        // 화살표 키는 숫자 키패드와 기능 키 표시가 함께 있어야 스페이스 이동 같은 시스템 단축키가 받는다
        let arrowFlags: CGEventFlags = (123...126).contains(combo.keyCode) ? [.maskNumericPad, .maskSecondaryFn] : []
        down.flags = f.union(arrowFlags)
        up.flags = f.union(arrowFlags)
        post(down)
        post(up)
    }

    static func post(_ e: CGEvent) {
        e.setIntegerValueField(.eventSourceUserData, value: RetouchMarker.userData)
        e.post(tap: .cghidEventTap)
    }
}

public enum MouseSender {
    public static func click(at p: CGPoint, button: CGMouseButton, flags: CGEventFlags) {
        let (downT, upT): (CGEventType, CGEventType) = switch button {
        case .left: (.leftMouseDown, .leftMouseUp)
        case .right: (.rightMouseDown, .rightMouseUp)
        default: (.otherMouseDown, .otherMouseUp)
        }
        let src = KeySender.source
        guard let down = CGEvent(mouseEventSource: src, mouseType: downT, mouseCursorPosition: p, mouseButton: button),
              let up = CGEvent(mouseEventSource: src, mouseType: upT, mouseCursorPosition: p, mouseButton: button) else { return }
        down.flags = flags; up.flags = flags
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        KeySender.post(down)
        KeySender.post(up)
    }
}

// MARK: Dock 알림 (Mission Control, 데스크톱 보기)

public enum SystemOps {
    private typealias SendFn = @convention(c) (CFString, Int32) -> Void
    private static let sendNotification: SendFn? = {
        guard let h = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY),
              let sym = dlsym(h, "CoreDockSendNotification") else { return nil }
        return unsafeBitCast(sym, to: SendFn.self)
    }()

    /// Dock에 알림을 보낸다. 비공개 함수라 없으면 false (그때는 단축키로 대신한다)
    @discardableResult
    public static func dock(_ name: String) -> Bool {
        guard let f = sendNotification else { return false }
        f(name as CFString, 0)
        return true
    }
}

// MARK: 앱, URL, 단축어, AppleScript

public enum Launcher {
    public static func launch(_ target: String) -> ActionOutcome {
        let ws = NSWorkspace.shared
        let url: URL?
        switch target {
        case "defaultBrowser": url = ws.urlForApplication(toOpen: URL(string: "https://example.com")!)
        case "finder": url = ws.urlForApplication(withBundleIdentifier: "com.apple.finder")
        default:
            if target.hasSuffix(".app") || target.hasPrefix("/") { url = URL(fileURLWithPath: target) }
            else { url = ws.urlForApplication(withBundleIdentifier: target) }
        }
        guard let url else { return .failed(String(localized: "앱을 찾지 못함: \(target)")) }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        ws.openApplication(at: url, configuration: cfg) { _, _ in }
        return .done(String(localized: "실행: \(url.deletingPathExtension().lastPathComponent)"))
    }

    public static func open(url text: String) -> ActionOutcome {
        guard let u = URL(string: text), let scheme = u.scheme, !scheme.isEmpty else { return .failed(String(localized: "URL이 아님: \(text)")) }
        NSWorkspace.shared.open(u)
        return .done(String(localized: "열기: \(u.host ?? text)"))
    }

    public static func runShortcut(_ name: String) -> ActionOutcome {
        run("/usr/bin/shortcuts", ["run", name])
        return .done(String(localized: "단축어: \(name)"))
    }

    public static func runAppleScript(_ source: String) -> ActionOutcome {
        run("/usr/bin/osascript", ["-e", source])
        return .done("AppleScript")
    }

    private static func run(_ exe: String, _ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }
}
