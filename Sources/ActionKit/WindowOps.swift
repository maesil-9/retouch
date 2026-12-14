import AppKit
import ApplicationServices
import Foundation

/// 접근성 API로 창을 다룬다. 좌표는 전역, 왼쪽 위 원점 (CGEvent, AX와 같음).
public final class WindowOps: @unchecked Sendable {
    private var saved: [CFHashCode: CGRect] = [:]
    private let lock = NSLock()

    public init() {}

    /// 커서 아래 창. 없으면 맨 앞 앱의 포커스 창
    public func window(at p: CGPoint) -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        var el: AXUIElement?
        if AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &el) == .success, var cur = el {
            for _ in 0..<40 {
                if role(cur) == kAXWindowRole as String { return cur }
                if let w: AXUIElement = attr(cur, kAXWindowAttribute) { return w }
                guard let parent: AXUIElement = attr(cur, kAXParentAttribute) else { break }
                cur = parent
            }
        }
        return focusedWindow()
    }

    public func focusedWindow() -> AXUIElement? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let a = AXUIElementCreateApplication(app.processIdentifier)
        return attr(a, kAXFocusedWindowAttribute)
    }

    public func frame(_ w: AXUIElement) -> CGRect? {
        guard let pv: AXValue = attr(w, kAXPositionAttribute), let sv: AXValue = attr(w, kAXSizeAttribute) else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pv, .cgPoint, &p)
        AXValueGetValue(sv, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }

    @discardableResult
    public func setFrame(_ w: AXUIElement, _ r: CGRect) -> Bool {
        var p = r.origin, s = r.size
        guard let pv = AXValueCreate(.cgPoint, &p), let sv = AXValueCreate(.cgSize, &s) else { return false }
        // 크기를 먼저 바꾸면 화면 밖으로 밀려 위치가 거부될 수 있어 위치, 크기, 위치 순서로 둔다
        let a = AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, pv)
        let b = AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, sv)
        _ = AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, pv)
        return a == .success || b == .success
    }

    public func setPosition(_ w: AXUIElement, _ p: CGPoint) {
        var p = p
        if let v = AXValueCreate(.cgPoint, &p) { AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, v) }
    }

    public func setSize(_ w: AXUIElement, _ s: CGSize) {
        var s = s
        if let v = AXValueCreate(.cgSize, &s) { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, v) }
    }

    public func minimize(at p: CGPoint) -> Bool {
        guard let w = window(at: p) else { return false }
        return AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success
    }

    /// 창의 확대(초록) 버튼을 누른다. 전체 화면 앱은 건너뛴다.
    public func zoom(at p: CGPoint) -> Bool {
        guard let w = window(at: p) else { return false }
        if let full: Bool = attr(w, "AXFullScreen"), full { return false }
        guard let button: AXUIElement = attr(w, kAXZoomButtonAttribute) else { return false }
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }

    public func maximize(at p: CGPoint) -> Bool {
        guard let w = window(at: p), let f = frame(w), let vis = Self.visibleFrame(containing: CGPoint(x: f.midX, y: f.midY)) else { return false }
        remember(w, f)
        return setFrame(w, vis)
    }

    public func half(at p: CGPoint, left: Bool) -> Bool {
        guard let w = window(at: p), let f = frame(w), let vis = Self.visibleFrame(containing: CGPoint(x: f.midX, y: f.midY)) else { return false }
        remember(w, f)
        let half = CGRect(x: left ? vis.minX : vis.midX, y: vis.minY, width: vis.width / 2, height: vis.height)
        return setFrame(w, half)
    }

    public func restore(at p: CGPoint) -> Bool {
        guard let w = window(at: p) else { return false }
        lock.lock(); let r = saved.removeValue(forKey: CFHash(w)); lock.unlock()
        guard let r else { return false }
        return setFrame(w, r)
    }

    private func remember(_ w: AXUIElement, _ f: CGRect) {
        lock.lock(); defer { lock.unlock() }
        if saved[CFHash(w)] == nil { saved[CFHash(w)] = f }
    }

    /// 점이 있는 화면의 쓸 수 있는 영역 (메뉴 막대와 Dock 제외), 왼쪽 위 원점으로
    public static func visibleFrame(containing p: CGPoint) -> CGRect? {
        guard let primary = NSScreen.screens.first else { return nil }
        let h = primary.frame.height
        for s in NSScreen.screens {
            let f = s.frame
            let flipped = CGRect(x: f.minX, y: h - f.maxY, width: f.width, height: f.height)
            if flipped.contains(p) {
                let v = s.visibleFrame
                return CGRect(x: v.minX, y: h - v.maxY, width: v.width, height: v.height)
            }
        }
        let v = primary.visibleFrame
        return CGRect(x: v.minX, y: h - v.maxY, width: v.width, height: v.height)
    }

    func role(_ el: AXUIElement) -> String? { attr(el, kAXRoleAttribute) }

    func attr<T>(_ el: AXUIElement, _ name: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success, let v else { return nil }
        return v as? T
    }
}

/// 창 이동과 크기 조절 모드. 코어가 커서를 따라 update를 부른다.
public final class WindowMover: @unchecked Sendable {
    public enum Mode: Sendable { case move, resize }
    public private(set) var mode: Mode
    private let ops: WindowOps
    private let window: AXUIElement
    private var startCursor: CGPoint
    private var startFrame: CGRect

    public init?(at cursor: CGPoint, ops: WindowOps, mode: Mode = .move) {
        guard let w = ops.window(at: cursor), let f = ops.frame(w) else { return nil }
        self.ops = ops; window = w; startCursor = cursor; startFrame = f; self.mode = mode
    }

    public var title: String {
        var v: CFTypeRef?
        AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &v)
        return (v as? String) ?? ""
    }

    public func toggle(cursor: CGPoint) {
        mode = mode == .move ? .resize : .move
        startCursor = cursor
        startFrame = ops.frame(window) ?? startFrame
    }

    public func update(cursor: CGPoint) {
        let d = CGPoint(x: cursor.x - startCursor.x, y: cursor.y - startCursor.y)
        switch mode {
        case .move:
            ops.setPosition(window, CGPoint(x: startFrame.minX + d.x, y: startFrame.minY + d.y))
        case .resize:
            ops.setSize(window, CGSize(width: max(160, startFrame.width + d.x), height: max(100, startFrame.height + d.y)))
        }
    }
}
