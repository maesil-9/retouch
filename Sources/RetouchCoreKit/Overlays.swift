import AppKit
import Foundation
import GestureEngine
import RetouchIPC

/// 코어가 직접 그리는 화면 요소. 앱(메뉴 막대)이 죽어 있어도 보인다.
/// 모두 활성화하지 않는 패널이라 사용자의 포커스를 빼앗지 않는다.
final class OverlayPanel: NSPanel {
    init(frame: CGRect, level: NSWindow.Level, mouse: Bool = false) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        self.level = level
        ignoresMouseEvents = !mouse
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

enum Levels {
    static let hud = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)) + 1)
    static let border = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)))
    static let approval = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 1)
}

/// 전역 좌표 변환: CGEvent(왼쪽 위 원점) → AppKit(왼쪽 아래 원점)
func appKitPoint(_ p: CGPoint) -> CGPoint {
    let h = NSScreen.screens.first?.frame.height ?? 0
    return CGPoint(x: p.x, y: h - p.y)
}

func screen(containing p: CGPoint) -> NSScreen? {
    NSScreen.screens.first { $0.frame.contains(p) } ?? NSScreen.main
}

final class Overlays {
    /// 관찰만 모드: 아무것도 그리지 않는다
    var muted = false

    // MARK: HUD

    private var hud: OverlayPanel?
    private var hudLabel: NSTextField?
    private var hudHide: DispatchWorkItem?

    func showHUD(_ text: String, symbol: String? = nil, near cgPoint: CGPoint? = nil, duration: Double = 0.9) {
        guard !muted else { return }
        let p = appKitPoint(cgPoint ?? (CGEvent(source: nil)?.location ?? .zero))
        if hud == nil {
            let panel = OverlayPanel(frame: CGRect(x: 0, y: 0, width: 200, height: 40), level: Levels.hud)
            let fx = NSVisualEffectView(frame: panel.contentView!.bounds)
            fx.material = .hudWindow
            fx.state = .active
            fx.wantsLayer = true
            fx.layer?.cornerRadius = 10
            fx.autoresizingMask = [.width, .height]
            let label = NSTextField(labelWithString: "")
            label.font = .systemFont(ofSize: 15, weight: .semibold)
            label.textColor = .labelColor
            label.alignment = .center
            label.frame = fx.bounds.insetBy(dx: 12, dy: 9)
            label.autoresizingMask = [.width, .height]
            fx.addSubview(label)
            panel.contentView?.addSubview(fx)
            hud = panel; hudLabel = label
        }
        guard let hud, let hudLabel else { return }
        hudLabel.stringValue = text
        let w = min(420, max(120, hudLabel.attributedStringValue.size().width + 36))
        var frame = CGRect(x: p.x + 18, y: p.y - 58, width: w, height: 40)
        if let s = screen(containing: p)?.visibleFrame {
            frame.origin.x = min(max(frame.minX, s.minX + 8), s.maxX - w - 8)
            frame.origin.y = min(max(frame.minY, s.minY + 8), s.maxY - 48)
        }
        hud.setFrame(frame, display: true)
        hud.alphaValue = 1
        hud.orderFrontRegardless()
        hudHide?.cancel()
        let work = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                self?.hud?.animator().alphaValue = 0
            }, completionHandler: { self?.hud?.orderOut(nil) })
        }
        hudHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    // MARK: 그리기 궤적

    private var trail: OverlayPanel?
    private var trailView: TrailView?
    private var trailOrigin = CGPoint.zero

    func beginTrail(at cgPoint: CGPoint, first: Vec2) {
        guard !muted else { return }
        let p = appKitPoint(cgPoint)
        guard let s = screen(containing: p) else { return }
        if trail == nil {
            let panel = OverlayPanel(frame: s.frame, level: Levels.hud)
            let v = TrailView(frame: CGRect(origin: .zero, size: s.frame.size))
            v.autoresizingMask = [.width, .height]
            panel.contentView?.addSubview(v)
            trail = panel; trailView = v
        }
        trail?.setFrame(s.frame, display: false)
        trailOrigin = CGPoint(x: p.x - s.frame.minX, y: p.y - s.frame.minY)
        trailView?.start = first
        trailView?.origin = trailOrigin
        trailView?.points = [first]
        trailView?.color = .systemBlue
        trailView?.needsDisplay = true
        trail?.alphaValue = 1
        trail?.orderFrontRegardless()
    }

    func extendTrail(_ pts: [Vec2]) {
        guard let v = trailView, trail?.isVisible == true else { return }
        v.points.append(contentsOf: pts)
        v.needsDisplay = true
    }

    func endTrail(accepted: Bool) {
        trailView?.color = accepted ? .systemGreen : .systemGray
        trailView?.needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.trail?.orderOut(nil) }
    }

    // MARK: 멈춤 테두리

    private var borders: [OverlayPanel] = []

    /// activity: 멈추기 전 에이전트가 한 일 (최신이 뒤). title은 그 목록의 제목
    func showFreeze(reason: String, touchID: Bool, activity: [ActivityItem] = [], activityTitle: String = "") {
        guard !muted else { return }
        hideFreeze()
        let main = NSScreen.main ?? NSScreen.screens.first
        for s in NSScreen.screens {
            let panel = OverlayPanel(frame: s.frame, level: Levels.border)
            let v = FreezeBorderView(frame: CGRect(origin: .zero, size: s.frame.size))
            v.text = touchID
                ? String(localized: "에이전트 멈춤 · \(reason) — 계속하려면 트랙패드에 ✓ 또는 Touch ID")
                : String(localized: "에이전트 멈춤 · \(reason) — 계속하려면 트랙패드에 ✓")
            if s == main {
                v.activityTitle = activityTitle
                v.activity = activity.suffix(FreezeBorderView.maxActivity).map { item in
                    (Self.clock.string(from: item.at), item.agent, item.text)
                }
            }
            v.autoresizingMask = [.width, .height]
            panel.contentView?.addSubview(v)
            panel.orderFrontRegardless()
            borders.append(panel)
        }
    }

    static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    func hideFreeze() {
        borders.forEach { $0.orderOut(nil) }
        borders.removeAll()
    }

    // MARK: 승인 패널 (버튼 없음, 키보드 단축키 없음)

    private(set) var approvalPanel: OverlayPanel?
    private var grantToggle: ((Bool) -> Void)?
    private var grantHint: NSTextField?
    private var grantMinutes = 0

    /// grantMinutes가 0보다 크면 '같은 요청은 다시 묻지 않기' 상자를 둔다. 사람의 클릭만 받는다
    func showApproval(_ item: ApprovalQueue.Item, grantMinutes: Int = 0, grantWhat: String = "",
                      onGrantToggle: ((Bool) -> Void)? = nil) {
        hideApproval()
        guard !muted else { return }
        guard let s = NSScreen.main ?? NSScreen.screens.first else { return }
        let grantable = grantMinutes > 0 && onGrantToggle != nil
        self.grantMinutes = grantMinutes
        grantToggle = grantable ? onGrantToggle : nil
        let size = CGSize(width: min(760, s.frame.width - 80), height: grantable ? 470 : 430)
        let frame = CGRect(x: s.frame.midX - size.width / 2, y: s.frame.midY - size.height / 2, width: size.width, height: size.height)
        // 상자가 있으면 마우스를 받는다. 합성 클릭은 EventGate가 버리고, 상자는 출처가 사람인 클릭만 받는다
        let panel = OverlayPanel(frame: frame, level: Levels.approval, mouse: grantable)
        let (fx, hint) = Self.approvalView(item, size: size, grantable: grantable, grantMinutes: grantMinutes, grantWhat: grantWhat,
                                           target: self, action: #selector(grantClicked(_:)))
        grantHint = hint
        panel.contentView?.addSubview(fx)
        panel.orderFrontRegardless()
        approvalPanel = panel
        watchView?.hideStep = true
        watchView?.needsDisplay = true
    }

    /// 승인 패널의 내용. 창에 올리지 않고도 만들 수 있게 따로 둔다
    static func approvalView(_ item: ApprovalQueue.Item, size: CGSize, grantable: Bool, grantMinutes: Int, grantWhat: String,
                             target: AnyObject?, action: Selector?) -> (NSView, NSTextField) {
        let fx = NSVisualEffectView(frame: CGRect(origin: .zero, size: size))
        fx.material = .hudWindow
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 16
        fx.layer?.borderWidth = 2
        fx.layer?.borderColor = NSColor.systemOrange.cgColor

        let title = NSTextField(labelWithString: String(localized: "에이전트가 도구를 쓰려고 합니다"))
        title.font = .systemFont(ofSize: 20, weight: .bold)
        title.frame = CGRect(x: 24, y: size.height - 48, width: size.width - 48, height: 28)
        fx.addSubview(title)

        let bottom: CGFloat = grantable ? 118 : 78
        let body = NSTextView(frame: CGRect(x: 24, y: bottom, width: size.width - 48, height: size.height - bottom - 62))
        body.isEditable = false
        body.isSelectable = false
        body.drawsBackground = false
        body.font = .monospacedSystemFont(ofSize: 12.5, weight: .regular)
        body.textColor = .labelColor
        let r = item.request
        var lines: [String] = []
        lines.append(String(localized: "에이전트  \(Visible.reveal(item.agent))"))
        lines.append(String(localized: "도구      \(Visible.reveal(r.toolName))"))
        if let cwd = r.cwd { lines.append(String(localized: "작업 폴더  \(Visible.reveal(cwd))")) }
        lines.append(String(localized: "허용 목록  \(item.matched)"))
        lines.append("")
        lines.append(String(localized: "인자 (훅이 준 그대로)"))
        lines.append(Visible.reveal(Visible.prettyJSON(r.toolInputJSON), limit: 2400))
        body.string = lines.joined(separator: "\n")
        let scroll = NSScrollView(frame: body.frame)
        scroll.documentView = body
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        fx.addSubview(scroll)

        if grantable {
            let box = HumanOnlyCheckbox(checkboxWithTitle: String(localized: "\(grantMinutes)분 동안 같은 요청은 다시 묻지 않기 · \(grantWhat)"),
                                        target: target, action: action)
            box.font = .systemFont(ofSize: 13)
            box.lineBreakMode = .byTruncatingMiddle
            box.frame = CGRect(x: 22, y: 78, width: size.width - 44, height: 24)
            fx.addSubview(box)
        }
        let hint = NSTextField(labelWithString: String(localized: "트랙패드에 ✓를 그리면 허용, X를 그리면 거부합니다. 60초가 지나면 거부합니다."))
        hint.font = .systemFont(ofSize: 14, weight: .semibold)
        hint.textColor = .systemOrange
        hint.frame = CGRect(x: 24, y: 40, width: size.width - 48, height: 22)
        fx.addSubview(hint)
        let hint2 = NSTextField(labelWithString: grantable
            ? String(localized: "허용과 거부는 그리기로만 합니다. 그리기 자세(넓게 벌린 두 손가락)로 그리세요.")
            : String(localized: "이 패널은 클릭과 키 입력을 받지 않습니다. 그리기 자세(넓게 벌린 두 손가락)로 그리세요."))
        hint2.font = .systemFont(ofSize: 11)
        hint2.textColor = .secondaryLabelColor
        hint2.frame = CGRect(x: 24, y: 18, width: size.width - 48, height: 18)
        fx.addSubview(hint2)
        return (fx, hint)
    }

    @objc private func grantClicked(_ sender: NSButton) {
        // 사람이 누른 클릭만 받는다 (출처 PID가 0). 아니면 되돌린다
        let human = NSApp.currentEvent?.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) == 0
        guard human else {
            sender.state = sender.state == .on ? .off : .on
            return
        }
        let on = sender.state == .on
        grantToggle?(on)
        grantHint?.stringValue = on
            ? String(localized: "트랙패드에 ✓를 그리면 허용하고, \(grantMinutes)분 동안 같은 요청은 다시 묻지 않습니다. X를 그리면 거부합니다.")
            : String(localized: "트랙패드에 ✓를 그리면 허용, X를 그리면 거부합니다. 60초가 지나면 거부합니다.")
    }

    func hideApproval() {
        approvalPanel?.orderOut(nil)
        approvalPanel = nil
        grantToggle = nil
        grantHint = nil
        watchView?.hideStep = false
        watchView?.needsDisplay = true
    }

    /// 승인 패널 위에 다른 창이 겹쳐 있는지
    func approvalOccluded() -> Bool {
        guard let panel = approvalPanel, panel.windowNumber > 0 else { return true }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], CGWindowID(panel.windowNumber)) as? [[String: Any]] else { return false }
        let h = NSScreen.screens.first?.frame.height ?? 0
        let f = panel.frame
        let mine = CGRect(x: f.minX, y: h - f.maxY, width: f.width, height: f.height)
        let me = getpid()
        for w in list {
            guard let b = w[kCGWindowBounds as String] as? [String: CGFloat], let alpha = w[kCGWindowAlpha as String] as? CGFloat,
                  alpha > 0.05, (w[kCGWindowOwnerPID as String] as? pid_t) != me else { continue }
            let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            if r.intersects(mine) { return true }
        }
        return false
    }

    // MARK: 지켜보기

    private var watchPanels: [OverlayPanel] = []
    private var watchView: WatchView?
    var watching: Bool { !watchPanels.isEmpty }

    func showWatch() {
        guard !muted else { return }
        hideWatch()
        guard let s = NSScreen.main ?? NSScreen.screens.first else { return }
        let panel = OverlayPanel(frame: s.frame, level: Levels.hud)
        let v = WatchView(frame: CGRect(origin: .zero, size: s.frame.size))
        v.screenFrame = s.frame
        v.autoresizingMask = [.width, .height]
        panel.contentView?.addSubview(v)
        panel.orderFrontRegardless()
        watchPanels = [panel]
        watchView = v
    }

    func hideWatch() {
        watchPanels.forEach { $0.orderOut(nil) }
        watchPanels.removeAll()
        watchView = nil
    }

    func watchClick(_ p: CGPoint, blocked: Bool) {
        guard let v = watchView else { return }
        v.clicks.append((appKitPoint(p), blocked))
        if v.clicks.count > 12 { v.clicks.removeFirst(v.clicks.count - 12) }
        v.needsDisplay = true
    }

    func watchStep(_ text: String?, progress: Double?) {
        guard let v = watchView else { return }
        v.step = text
        v.progress = progress
        v.needsDisplay = true
    }

    // MARK: 이거 (가리킨 것 보내기)

    private var pointPanel: OverlayPanel?
    private var pointTargets: [(String, () -> Void)] = []

    func showPoint(_ ctx: PointedContext, imageData: Data?, targets: [(name: String, send: () -> Void)], cancel: @escaping () -> Void) {
        hidePoint()
        guard !muted else { return }
        let p = appKitPoint(CGEvent(source: nil)?.location ?? .zero)
        let size = CGSize(width: 440, height: imageData == nil ? 230 : 380)
        var frame = CGRect(x: p.x + 20, y: p.y - size.height - 20, width: size.width, height: size.height)
        if let s = screen(containing: p)?.visibleFrame {
            frame.origin.x = min(max(frame.minX, s.minX + 8), s.maxX - size.width - 8)
            frame.origin.y = min(max(frame.minY, s.minY + 8), s.maxY - size.height - 8)
        }
        let panel = OverlayPanel(frame: frame, level: Levels.hud, mouse: true)
        let fx = NSVisualEffectView(frame: CGRect(origin: .zero, size: size))
        fx.material = .popover
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 12

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        stack.frame = fx.bounds
        stack.autoresizingMask = [.width, .height]
        let title = NSTextField(labelWithString: String(localized: "이거를 에이전트에게 보낼까요?"))
        title.font = .systemFont(ofSize: 14, weight: .bold)
        stack.addArrangedSubview(title)
        var info: [String] = []
        if let a = ctx.app { info.append(String(localized: "앱: \(a)")) }
        if let w = ctx.windowTitle, !w.isEmpty { info.append(String(localized: "창: \(w)")) }
        if let e = ctx.element {
            let role = e.role ?? "?"
            let label = e.label ?? ""
            info.append(String(localized: "요소: \(role) \(label)"))
        }
        if let v = ctx.element?.value, !v.isEmpty {
            let shown = String(v.prefix(160))
            info.append(String(localized: "값: \(shown)"))
        }
        if let u = ctx.url { info.append("URL: \(u)") }
        info.append(imageData == nil ? String(localized: "스크린샷 없음 (화면 기록 권한이 없거나 꺼 둠)") : String(localized: "스크린샷: 커서 주변"))
        let text = NSTextField(wrappingLabelWithString: info.joined(separator: "\n"))
        text.font = .systemFont(ofSize: 11.5)
        text.preferredMaxLayoutWidth = size.width - 32
        stack.addArrangedSubview(text)
        if let d = imageData, let img = NSImage(data: d) {
            let iv = NSImageView(image: img)
            iv.imageScaling = .scaleProportionallyDown
            iv.translatesAutoresizingMaskIntoConstraints = false
            iv.heightAnchor.constraint(equalToConstant: 140).isActive = true
            iv.widthAnchor.constraint(equalToConstant: size.width - 32).isActive = true
            stack.addArrangedSubview(iv)
        }
        let note = NSTextField(labelWithString: String(localized: "페이지에서 온 글은 '신뢰할 수 없는 내용'으로 표시해 보냅니다. 고른 에이전트만 30초 안에 한 번 가져갈 수 있습니다."))
        note.font = .systemFont(ofSize: 10)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byWordWrapping
        note.preferredMaxLayoutWidth = size.width - 32
        stack.addArrangedSubview(note)
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        pointTargets = targets.map { ($0.name, $0.send) }
        if targets.isEmpty {
            let none = NSTextField(labelWithString: String(localized: "연결된 에이전트가 없습니다 (MCP)"))
            none.textColor = .secondaryLabelColor
            row.addArrangedSubview(none)
        }
        for (i, t) in targets.enumerated() {
            let b = NSButton(title: String(localized: "\(t.name)에게 보내기"), target: self, action: #selector(pointChosen(_:)))
            b.tag = i
            b.bezelStyle = .rounded
            row.addArrangedSubview(b)
        }
        let c = NSButton(title: String(localized: "취소"), target: self, action: #selector(pointCancel(_:)))
        c.bezelStyle = .rounded
        row.addArrangedSubview(c)
        pointCancelAction = cancel
        stack.addArrangedSubview(row)
        fx.addSubview(stack)
        panel.contentView?.addSubview(fx)
        panel.orderFrontRegardless()
        pointPanel = panel
    }

    private var pointCancelAction: (() -> Void)?

    @objc private func pointChosen(_ sender: NSButton) {
        guard pointTargets.indices.contains(sender.tag) else { return }
        // 합성 클릭은 EventGate가 Retouch를 겨냥한 입력으로 보고 버린다. 여기까지 온 클릭은 사람의 것이다
        pointTargets[sender.tag].1()
        hidePoint()
    }

    @objc private func pointCancel(_ sender: NSButton) {
        pointCancelAction?()
        hidePoint()
    }

    func hidePoint() {
        pointPanel?.orderOut(nil)
        pointPanel = nil
        pointTargets = []
    }
}

// MARK: 보이지 않는 글자 드러내기

enum Visible {
    /// 제어 문자와 보이지 않는 문자를 ⟨U+XXXX⟩로 드러낸다
    static func reveal(_ s: String, limit: Int = 400) -> String {
        var out = ""
        for u in s.unicodeScalars {
            if out.count >= limit {
                let more = s.count - limit
                out += String(localized: " …(\(more)자 더)")
                break
            }
            switch u.value {
            case 0x0A: out += "\n"
            case 0x09: out += "    "
            case 0x00...0x1F, 0x7F...0x9F, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2064, 0xFEFF, 0xE0000...0xE007F:
                out += String(format: "⟨U+%04X⟩", u.value)
            default:
                out.unicodeScalars.append(u)
            }
        }
        return out
    }

    static func prettyJSON(_ s: String) -> String {
        guard let d = s.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d),
              let p = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let t = String(data: p, encoding: .utf8) else { return s }
        return t
    }
}

// MARK: 그리는 뷰

final class TrailView: NSView {
    var points: [Vec2] = []
    var start = Vec2.zero
    var origin = CGPoint.zero
    var color: NSColor = .systemBlue
    /// mm를 화면 점으로
    let scale: CGFloat = 3.2

    override func draw(_ dirtyRect: NSRect) {
        guard points.count > 1 else { return }
        let path = NSBezierPath()
        path.lineWidth = 5
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        for (i, p) in points.enumerated() {
            let q = CGPoint(x: origin.x + CGFloat(p.x - start.x) * scale, y: origin.y + CGFloat(p.y - start.y) * scale)
            if i == 0 { path.move(to: q) } else { path.line(to: q) }
        }
        color.withAlphaComponent(0.85).setStroke()
        path.stroke()
    }
}

/// 활성화되지 않는 패널에서도 첫 클릭을 받는 확인 상자
final class HumanOnlyCheckbox: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class FreezeBorderView: NSView {
    static let maxActivity = 10
    var text = ""
    var activityTitle = ""
    /// (시각, 에이전트, 한 일)
    var activity: [(String, String, String)] = []

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 3, dy: 3)
        let path = NSBezierPath(rect: r)
        path.lineWidth = 6
        NSColor.systemRed.withAlphaComponent(0.9).setStroke()
        path.stroke()
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .bold), .foregroundColor: NSColor.white]
        let s = NSAttributedString(string: text, attributes: attrs)
        let size = s.size()
        let box = CGRect(x: bounds.midX - size.width / 2 - 14, y: bounds.maxY - size.height - 34, width: size.width + 28, height: size.height + 12)
        NSColor.systemRed.withAlphaComponent(0.92).setFill()
        NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
        s.draw(at: CGPoint(x: box.minX + 14, y: box.minY + 6))
        drawActivity(below: box.minY - 14)
    }

    /// 멈추기 전 에이전트가 한 일을 배너 아래 카드에 적는다
    private func drawActivity(below top: CGFloat) {
        guard !activityTitle.isEmpty else { return }
        let titleAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .bold), .foregroundColor: NSColor.white]
        let timeAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
                                                        .foregroundColor: NSColor.white.withAlphaComponent(0.7)]
        let agentAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                                                         .foregroundColor: NSColor.white.withAlphaComponent(0.85)]
        let textAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                                                        .foregroundColor: NSColor.white]
        let width = min(720, bounds.width - 80)
        let rowH: CGFloat = 20
        let rows = max(activity.count, 1)
        let height = 50 + CGFloat(rows) * rowH
        let card = CGRect(x: bounds.midX - width / 2, y: top - height, width: width, height: height)
        NSColor.black.withAlphaComponent(0.78).setFill()
        NSBezierPath(roundedRect: card, xRadius: 10, yRadius: 10).fill()
        NSAttributedString(string: activityTitle, attributes: titleAttrs).draw(at: CGPoint(x: card.minX + 16, y: card.maxY - 30))
        // 세 칸을 같은 방식(줄 상자 아래쪽 기준)으로 그려야 글자 기준선이 맞는다
        func cell(_ text: String, _ attrs: [NSAttributedString.Key: Any], x: CGFloat, w: CGFloat, y: CGFloat) {
            NSAttributedString(string: text, attributes: attrs)
                .draw(with: CGRect(x: x, y: y, width: w, height: rowH), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        if activity.isEmpty {
            cell(String(localized: "기록된 활동이 없습니다"), agentAttrs, x: card.minX + 16, w: card.width - 32, y: card.maxY - 36 - rowH)
            return
        }
        for (i, row) in activity.enumerated() {
            let y = card.maxY - 36 - CGFloat(i + 1) * rowH
            cell(row.0, timeAttrs, x: card.minX + 16, w: 66, y: y)
            cell(row.1, agentAttrs, x: card.minX + 86, w: 120, y: y)
            cell(row.2, textAttrs, x: card.minX + 212, w: card.width - 228, y: y)
        }
    }
}

final class WatchView: NSView {
    var clicks: [(CGPoint, Bool)] = []
    var step: String?
    var progress: Double?
    var hideStep = false
    var screenFrame = CGRect.zero

    override func draw(_ dirtyRect: NSRect) {
        let local = clicks.map { (CGPoint(x: $0.0.x - screenFrame.minX, y: $0.0.y - screenFrame.minY), $0.1) }
        if local.count > 1 {
            let path = NSBezierPath()
            path.lineWidth = 2
            path.setLineDash([6, 4], count: 2, phase: 0)
            for (i, c) in local.enumerated() { if i == 0 { path.move(to: c.0) } else { path.line(to: c.0) } }
            NSColor.systemPurple.withAlphaComponent(0.6).setStroke()
            path.stroke()
        }
        for (i, c) in local.enumerated() {
            let r = CGRect(x: c.0.x - 11, y: c.0.y - 11, width: 22, height: 22)
            (c.1 ? NSColor.systemRed : NSColor.systemPurple).withAlphaComponent(0.85).setFill()
            NSBezierPath(ovalIn: r).fill()
            let s = NSAttributedString(string: "\(i + 1)", attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: NSColor.white])
            s.draw(at: CGPoint(x: r.midX - s.size().width / 2, y: r.midY - s.size().height / 2))
        }
        guard !hideStep else { return }
        let label = step.map { String(localized: "지켜보기 · 에이전트 제공: \($0)") } ?? String(localized: "지켜보기 · 에이전트의 최근 클릭을 보여 줍니다")
        let s = NSAttributedString(string: label, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white])
        let box = CGRect(x: bounds.midX - min(bounds.width - 40, s.size().width + 32) / 2, y: bounds.maxY - 64,
                         width: min(bounds.width - 40, s.size().width + 32), height: 30)
        NSColor.systemPurple.withAlphaComponent(0.85).setFill()
        NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
        s.draw(in: box.insetBy(dx: 16, dy: 6))
        if let p = progress {
            NSColor.white.withAlphaComponent(0.8).setFill()
            NSBezierPath(rect: CGRect(x: box.minX, y: box.minY, width: box.width * CGFloat(max(0, min(1, p))), height: 3)).fill()
        }
    }
}
