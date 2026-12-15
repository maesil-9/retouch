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
            // 긴 알림은 여러 줄로 접는다
            label.usesSingleLineMode = false
            label.cell?.wraps = true
            label.cell?.isScrollable = false
            label.maximumNumberOfLines = 3
            label.frame = fx.bounds.insetBy(dx: 12, dy: 9)
            label.autoresizingMask = [.width, .height]
            fx.addSubview(label)
            panel.contentView?.addSubview(fx)
            hud = panel; hudLabel = label
        }
        guard let hud, let hudLabel else { return }
        hudLabel.stringValue = text
        let fit = hudLabel.attributedStringValue.boundingRect(with: NSSize(width: 420 - 36, height: 200), options: [.usesLineFragmentOrigin])
        let w = min(420, max(120, ceil(fit.width) + 36))
        let h = max(40, ceil(fit.height) + 21)
        var frame = CGRect(x: p.x + 18, y: p.y - 18 - h, width: w, height: h)
        if let s = screen(containing: p)?.visibleFrame {
            frame.origin.x = min(max(frame.minX, s.minX + 8), s.maxX - w - 8)
            frame.origin.y = min(max(frame.minY, s.minY + 8), s.maxY - h - 8)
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
            v.screenFrame = s.frame
            v.marks = pointerMarks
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
            borderViews.append(v)
        }
    }

    static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    /// 끝나는 때를 '14:30' 또는 오늘이 아니면 '12월 16일 14:30'처럼
    static func untilText(_ d: Date) -> String {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate(Calendar.current.isDateInToday(d) ? "Hmm" : "MMMdHmm")
        return f.string(from: d)
    }

    func hideFreeze() {
        borders.forEach { $0.orderOut(nil) }
        borders.removeAll()
        borderViews.removeAll()
        pointerMarks.removeAll()
        markTimer?.invalidate()
        markTimer = nil
    }

    // MARK: 마지막 포인터 표시 (멈춤 화면 위)

    private var borderViews: [FreezeBorderView] = []
    private var pointerMarks: [FreezeBorderView.ShownMark] = []
    private var markTimer: Timer?

    /// 멈춘 순간의 표시(누른 곳, 누르기 전에 멈춘 곳)를 띄우거나 고친다. 잠깐 보인 뒤 사라진다.
    /// 막은 클릭 표시는 그대로 두고, 이미 떠 있던 같은 표시는 다시 퍼지지 않게 처음 시각을 이어 쓴다
    func showPointerMarks(_ marks: [PointerMark]) {
        guard !muted, !borderViews.isEmpty else { return }
        let now = Date()
        let kept = pointerMarks.filter { $0.mark.kind == .blocked }
        let fresh = marks.map { m in
            FreezeBorderView.ShownMark(mark: m, point: appKitPoint(m.location),
                                       shown: pointerMarks.first { $0.mark.kind == m.kind && $0.mark.location == m.location }?.shown ?? now)
        }
        pointerMarks = fresh + kept
        pushMarks(changed: true)
    }

    /// 멈춘 뒤에 생긴 표시(막은 클릭)를 더한다
    func addPointerMark(_ mark: PointerMark) {
        guard !muted, !borderViews.isEmpty else { return }
        pointerMarks.append(FreezeBorderView.ShownMark(mark: mark, point: appKitPoint(mark.location), shown: Date()))
        if pointerMarks.count > 8 { pointerMarks.removeFirst(pointerMarks.count - 8) }
        pushMarks(changed: true)
    }

    private func pushMarks(changed: Bool = false) {
        let now = Date()
        let count = pointerMarks.count
        pointerMarks.removeAll { now.timeIntervalSince($0.shown) > FreezeBorderView.markHold + FreezeBorderView.markFade }
        // 퍼지는 동안과 사라지는 동안만 다시 그린다
        let animating = pointerMarks.contains {
            let t = now.timeIntervalSince($0.shown)
            return t < FreezeBorderView.markPulse || t > FreezeBorderView.markHold
        }
        if changed || animating || pointerMarks.count != count {
            for v in borderViews {
                let before = v.markRegion()
                v.marks = pointerMarks
                let region = before.union(v.markRegion())
                if !region.isNull { v.setNeedsDisplay(region) }
            }
        }
        if pointerMarks.isEmpty {
            markTimer?.invalidate()
            markTimer = nil
        } else if markTimer == nil {
            markTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.pushMarks() }
        }
    }

    // MARK: 승인 패널 (버튼 없음, 키보드 단축키 없음)

    private(set) var approvalPanel: OverlayPanel?
    private var grantToggle: ((Bool) -> Void)?
    private var autoToggle: ((Bool) -> Void)?
    private var deferAction: (() -> Void)?
    private var approvalParts: ApprovalParts?
    private var approvalState = ApprovalHintState()

    /// 패널 안에서 목록이 바뀔 때 고쳐 쓰는 부분
    struct ApprovalParts {
        let title: NSTextField
        let body: NSTextView
        let hint: NSTextField
        let grantBox: NSButton?
    }

    /// 아래쪽 안내문을 정하는 상태
    struct ApprovalHintState {
        var permission = false
        var count = 1
        var grantOn = false
        var grantMinutes = 0
        var autoOn = false
        var autoMinutes = 0
        /// 자동 승인 중에도 항상 묻기 목록에 맞는 요청은 묻는다
        var autoExcept = false
    }

    /// grantMinutes가 0보다 크면 '같은 요청은 다시 묻지 않기' 상자를, autoMinutes가 0보다 크면 '자동 승인' 상자를 둔다.
    /// onDefer가 있으면 '에이전트 창에서 답하기' 단추를 둔다. 모두 사람의 클릭만 받는다
    func showApproval(_ items: [ApprovalQueue.Item], grantMinutes: Int = 0, autoMinutes: Int = 0, autoExcept: Bool = false,
                      onGrantToggle: ((Bool) -> Void)? = nil, onAutoToggle: ((Bool) -> Void)? = nil, onDefer: (() -> Void)? = nil) {
        hideApproval()
        guard !muted, !items.isEmpty else { return }
        // 사람이 보고 있는 화면에 띄운다. 키보드 초점이 있는 화면(NSScreen.main)은 모니터가 여럿이면 다른 화면일 수 있다
        guard let s = Self.pointerScreen() else { return }
        let grantable = grantMinutes > 0 && onGrantToggle != nil
        let autoable = autoMinutes > 0 && onAutoToggle != nil
        grantToggle = grantable ? onGrantToggle : nil
        autoToggle = autoable ? onAutoToggle : nil
        deferAction = onDefer
        approvalState = ApprovalHintState(permission: items.contains { $0.request.isPermissionRequest }, count: items.count,
                                          grantMinutes: grantable ? grantMinutes : 0, autoMinutes: autoable ? autoMinutes : 0,
                                          autoExcept: autoExcept)
        let boxes = (grantable ? 1 : 0) + (autoable ? 1 : 0)
        let size = CGSize(width: min(760, s.frame.width - 80), height: CGFloat(430 + 34 * boxes))
        let frame = CGRect(x: s.frame.midX - size.width / 2, y: s.frame.midY - size.height / 2, width: size.width, height: size.height)
        // 상자나 단추가 있으면 마우스를 받는다. 합성 클릭은 EventGate가 버리고, 상자와 단추는 출처가 사람인 클릭만 받는다
        let panel = OverlayPanel(frame: frame, level: Levels.approval, mouse: boxes > 0 || onDefer != nil)
        let (fx, parts) = Self.approvalView(items, size: size, grantable: grantable, grantMinutes: grantMinutes,
                                            autoable: autoable, autoMinutes: autoMinutes, autoExcept: autoExcept,
                                            deferrable: onDefer != nil, target: self,
                                            grantSelector: #selector(grantClicked(_:)), autoSelector: #selector(autoClicked(_:)),
                                            deferSelector: #selector(deferClicked(_:)))
        approvalParts = parts
        panel.contentView?.addSubview(fx)
        panel.orderFrontRegardless()
        approvalPanel = panel
        watchView?.hideStep = true
        watchView?.needsDisplay = true
    }

    /// 포인터가 있는 화면
    static func pointerScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// 패널이 떠 있는 채로 보이는 요청이 바뀌었다 (한꺼번에 승인할 때 새 요청이 오거나, 에이전트가 거뒀다)
    func updateApproval(_ items: [ApprovalQueue.Item]) {
        guard let parts = approvalParts, !items.isEmpty else { return }
        approvalState.count = items.count
        approvalState.permission = items.contains { $0.request.isPermissionRequest }
        parts.title.stringValue = Self.approvalTitle(items)
        parts.body.string = Self.approvalBody(items)
        parts.grantBox?.title = Self.grantTitle(items, minutes: approvalState.grantMinutes)
        parts.hint.stringValue = Self.hintText(approvalState)
    }

    static func approvalTitle(_ items: [ApprovalQueue.Item]) -> String {
        let permission = items.contains { $0.request.isPermissionRequest }
        if items.count > 1 {
            return permission ? String(localized: "에이전트가 권한 \(items.count)개를 묻습니다")
                              : String(localized: "에이전트가 도구 \(items.count)개를 쓰려고 합니다")
        }
        return permission ? String(localized: "에이전트가 권한을 묻습니다") : String(localized: "에이전트가 도구를 쓰려고 합니다")
    }

    static func approvalBody(_ items: [ApprovalQueue.Item]) -> String {
        var lines: [String] = []
        if items.count == 1, let item = items.first {
            let r = item.request
            lines.append(String(localized: "에이전트  \(Visible.reveal(item.agent))"))
            lines.append(String(localized: "도구      \(Visible.reveal(r.toolName))"))
            if let cwd = r.cwd { lines.append(String(localized: "작업 폴더  \(Visible.reveal(cwd))")) }
            lines.append(r.isPermissionRequest ? String(localized: "출처      에이전트의 권한 확인 창")
                                               : String(localized: "허용 목록  \(item.matched)"))
            if item.askedDuringAuto, let ask = item.alwaysAsk {
                lines.append(String(localized: "항상 묻기  \(ask) (자동 승인 중에도 묻습니다)"))
            }
            lines.append("")
            lines.append(String(localized: "인자 (훅이 준 그대로)"))
            lines.append(Visible.reveal(Visible.prettyJSON(r.toolInputJSON), limit: 2400))
            return lines.joined(separator: "\n")
        }
        for (k, item) in items.enumerated() {
            let r = item.request
            let source = r.isPermissionRequest ? String(localized: "권한 확인") : String(localized: "허용 목록 \(item.matched)")
            let ask = item.askedDuringAuto ? item.alwaysAsk.map { " · " + String(localized: "항상 묻기 \($0)") } ?? "" : ""
            lines.append("[\(k + 1)] \(Visible.reveal(r.toolName)) · \(source)\(ask)")
            lines.append(String(localized: "    에이전트  \(Visible.reveal(item.agent))"))
            if let cwd = r.cwd { lines.append(String(localized: "    작업 폴더  \(Visible.reveal(cwd))")) }
            let args = Visible.reveal(Visible.prettyJSON(r.toolInputJSON), limit: 700)
            lines.append(args.split(separator: "\n", omittingEmptySubsequences: false).map { "    " + $0 }.joined(separator: "\n"))
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    static func grantTitle(_ items: [ApprovalQueue.Item], minutes: Int) -> String {
        let what = items.count == 1 ? ApprovalQueue.grantKey(items[0].request).what : String(localized: "보이는 요청 \(items.count)개")
        return String(localized: "\(minutes)분 동안 같은 요청은 다시 묻지 않기 · \(what)")
    }

    /// 분을 '30분', '2시간', '1시간 30분'처럼
    static func durationText(minutes: Int) -> String {
        if minutes < 60 { return String(localized: "\(minutes)분") }
        if minutes % 60 == 0 { return String(localized: "\(minutes / 60)시간") }
        return String(localized: "\(minutes / 60)시간 \(minutes % 60)분")
    }

    /// 승인 패널의 내용. 창에 올리지 않고도 만들 수 있게 따로 둔다
    static func approvalView(_ items: [ApprovalQueue.Item], size: CGSize, grantable: Bool, grantMinutes: Int,
                             autoable: Bool = false, autoMinutes: Int = 0, autoExcept: Bool = false,
                             deferrable: Bool = false, target: AnyObject?,
                             grantSelector: Selector? = nil, autoSelector: Selector? = nil,
                             deferSelector: Selector? = nil) -> (NSView, ApprovalParts) {
        let fx = NSVisualEffectView(frame: CGRect(origin: .zero, size: size))
        fx.material = .hudWindow
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 16
        fx.layer?.borderWidth = 2
        fx.layer?.borderColor = NSColor.systemOrange.cgColor

        let title = NSTextField(labelWithString: approvalTitle(items))
        title.font = .systemFont(ofSize: 20, weight: .bold)
        title.frame = CGRect(x: 24, y: size.height - 48, width: size.width - 48 - (deferrable ? 220 : 0), height: 28)
        fx.addSubview(title)
        if deferrable {
            let b = HumanOnlyButton(title: String(localized: "에이전트 창에서 답하기"), target: target, action: deferSelector)
            b.bezelStyle = .rounded
            b.controlSize = .large
            b.frame = CGRect(x: size.width - 24 - 210, y: size.height - 52, width: 210, height: 32)
            fx.addSubview(b)
        }

        let boxes = (grantable ? 1 : 0) + (autoable ? 1 : 0)
        let bottom = CGFloat(78 + 34 * boxes) + (boxes > 0 ? 6 : 0)
        let body = NSTextView(frame: CGRect(x: 24, y: bottom, width: size.width - 48, height: size.height - bottom - 62))
        body.isEditable = false
        body.isSelectable = false
        body.drawsBackground = false
        body.font = .monospacedSystemFont(ofSize: 12.5, weight: .regular)
        body.textColor = .labelColor
        body.string = approvalBody(items)
        let scroll = NSScrollView(frame: body.frame)
        scroll.documentView = body
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        fx.addSubview(scroll)

        var y: CGFloat = 78
        var grantBox: NSButton?
        if autoable {
            let text = autoExcept
                ? String(localized: "앞으로 \(durationText(minutes: autoMinutes)) 동안 승인 요청을 묻지 않고 허용 (항상 묻기 목록은 빼고, 멈추면 끝남)")
                : String(localized: "앞으로 \(durationText(minutes: autoMinutes)) 동안 모든 승인 요청을 묻지 않고 허용 (멈추면 끝남)")
            let box = HumanOnlyCheckbox(checkboxWithTitle: text, target: target, action: autoSelector)
            box.font = .systemFont(ofSize: 13, weight: .semibold)
            box.contentTintColor = .systemRed
            box.frame = CGRect(x: 22, y: y, width: size.width - 44, height: 24)
            fx.addSubview(box)
            y += 34
        }
        if grantable {
            let box = HumanOnlyCheckbox(checkboxWithTitle: grantTitle(items, minutes: grantMinutes), target: target, action: grantSelector)
            box.font = .systemFont(ofSize: 13)
            box.lineBreakMode = .byTruncatingMiddle
            box.frame = CGRect(x: 22, y: y, width: size.width - 44, height: 24)
            fx.addSubview(box)
            grantBox = box
        }
        let state = ApprovalHintState(permission: items.contains { $0.request.isPermissionRequest }, count: items.count,
                                      grantMinutes: grantMinutes, autoMinutes: autoMinutes)
        let hint = NSTextField(labelWithString: hintText(state))
        hint.font = .systemFont(ofSize: 14, weight: .semibold)
        hint.textColor = .systemOrange
        hint.lineBreakMode = .byTruncatingTail
        hint.frame = CGRect(x: 24, y: 40, width: size.width - 48, height: 22)
        fx.addSubview(hint)
        let hint2 = NSTextField(labelWithString: boxes > 0 || deferrable
            ? String(localized: "허용과 거부는 그리기로만 합니다. 그리기 자세(넓게 벌린 두 손가락)로 그리세요.")
            : String(localized: "이 패널은 클릭과 키 입력을 받지 않습니다. 그리기 자세(넓게 벌린 두 손가락)로 그리세요."))
        hint2.font = .systemFont(ofSize: 11)
        hint2.textColor = .secondaryLabelColor
        hint2.frame = CGRect(x: 24, y: 18, width: size.width - 48, height: 18)
        fx.addSubview(hint2)
        return (fx, ApprovalParts(title: title, body: body, hint: hint, grantBox: grantBox))
    }

    /// 상자를 사람이 눌렀는지. 아니면 상자를 되돌린다
    private func humanClick(_ sender: NSButton) -> Bool {
        // 사람이 누른 클릭만 받는다 (출처 PID가 0)
        guard NSApp.currentEvent?.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) == 0 else {
            sender.state = sender.state == .on ? .off : .on
            return false
        }
        return true
    }

    @objc private func grantClicked(_ sender: NSButton) {
        guard humanClick(sender) else { return }
        approvalState.grantOn = sender.state == .on
        grantToggle?(approvalState.grantOn)
        approvalParts?.hint.stringValue = Self.hintText(approvalState)
    }

    @objc private func autoClicked(_ sender: NSButton) {
        guard humanClick(sender) else { return }
        approvalState.autoOn = sender.state == .on
        autoToggle?(approvalState.autoOn)
        approvalParts?.hint.stringValue = Self.hintText(approvalState)
    }

    static func hintText(_ s: ApprovalHintState) -> String {
        if s.autoOn {
            return s.autoExcept
                ? String(localized: "✓를 그리면 허용하고, 앞으로 \(durationText(minutes: s.autoMinutes)) 동안 항상 묻기 목록 밖의 요청은 묻지 않고 허용합니다.")
                : String(localized: "✓를 그리면 허용하고, 앞으로 \(durationText(minutes: s.autoMinutes)) 동안 모든 승인 요청을 묻지 않고 허용합니다. 멈추면 끝납니다.")
        }
        if s.count > 1 {
            return s.grantOn
                ? String(localized: "✓를 그리면 \(s.count)개를 모두 허용하고, \(s.grantMinutes)분 동안 같은 요청은 다시 묻지 않습니다. X를 그리면 모두 거부합니다.")
                : String(localized: "트랙패드에 ✓를 그리면 \(s.count)개를 모두 허용, X를 그리면 모두 거부합니다.")
        }
        if s.grantOn {
            return String(localized: "트랙패드에 ✓를 그리면 허용하고, \(s.grantMinutes)분 동안 같은 요청은 다시 묻지 않습니다. X를 그리면 거부합니다.")
        }
        return s.permission
            ? String(localized: "트랙패드에 ✓를 그리면 허용, X를 그리면 거부합니다. 에이전트 창의 확인에 답해도 됩니다.")
            : String(localized: "트랙패드에 ✓를 그리면 허용, X를 그리면 거부합니다. 60초가 지나면 거부합니다.")
    }

    @objc private func deferClicked(_ sender: NSButton) {
        // 사람이 누른 클릭만 받는다 (출처 PID가 0)
        guard NSApp.currentEvent?.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) == 0 else { return }
        deferAction?()
    }

    func hideApproval() {
        approvalPanel?.orderOut(nil)
        approvalPanel = nil
        grantToggle = nil
        autoToggle = nil
        deferAction = nil
        approvalParts = nil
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

final class HumanOnlyButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class FreezeBorderView: NSView {
    static let maxActivity = 10
    /// 포인터 표시를 또렷이 보이는 시간과 사라지는 시간
    static let markHold: TimeInterval = 10
    static let markFade: TimeInterval = 1.5
    static let markPulse: TimeInterval = 0.7

    struct ShownMark {
        var mark: PointerMark
        /// AppKit 전역 좌표
        var point: CGPoint
        var shown: Date
    }

    var text = ""
    var screenFrame = CGRect.zero
    var marks: [ShownMark] = []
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
        drawMarks()
    }

    // MARK: 포인터 표시

    private func local(_ m: ShownMark) -> CGPoint {
        CGPoint(x: m.point.x - screenFrame.minX, y: m.point.y - screenFrame.minY)
    }

    /// 표시가 차지하는 영역 (다시 그릴 곳)
    func markRegion() -> CGRect {
        var r = CGRect.null
        for m in marks where bounds.contains(local(m)) {
            let p = local(m)
            r = r.union(CGRect(x: p.x - 360, y: p.y - 60, width: 720, height: 120))
        }
        return r
    }

    static func markAlpha(_ t: TimeInterval) -> CGFloat {
        t <= markHold ? 1 : CGFloat(max(0, 1 - (t - markHold) / markFade))
    }

    static func markColor(_ k: PointerMark.Kind) -> NSColor {
        switch k {
        case .clicked: NSColor.systemOrange
        case .stoppedBefore: NSColor.systemGreen
        case .blocked: NSColor.systemRed
        }
    }

    private func drawMarks() {
        let now = Date()
        let shown = marks.map { (mark: $0.mark, p: local($0), t: now.timeIntervalSince($0.shown)) }.filter { bounds.contains($0.p) }
        // 누른 곳에서 누르기 전에 멈춘 곳까지 옮긴 길
        if let c = shown.first(where: { $0.mark.kind == .clicked }), let s = shown.first(where: { $0.mark.kind == .stoppedBefore }) {
            let a = Self.markAlpha(max(c.t, s.t))
            let dx = s.p.x - c.p.x, dy = s.p.y - c.p.y
            let len = hypot(dx, dy)
            if len > 48 {
                // 고리 바깥에서 시작하고 끝난다. 밝은 바탕에서도 보이게 어두운 선 위에 흰 점선을 얹는다
                let ux = dx / len, uy = dy / len
                let path = NSBezierPath()
                path.move(to: CGPoint(x: c.p.x + ux * 24, y: c.p.y + uy * 24))
                path.line(to: CGPoint(x: s.p.x - ux * 24, y: s.p.y - uy * 24))
                path.lineCapStyle = .round
                path.lineWidth = 4
                NSColor.black.withAlphaComponent(0.25 * a).setStroke()
                path.stroke()
                path.lineWidth = 2
                path.setLineDash([6, 5], count: 2, phase: 0)
                NSColor.white.withAlphaComponent(0.9 * a).setStroke()
                path.stroke()
            }
        }
        // 이름표는 잇는 선 반대쪽에 둔다
        for m in shown {
            let other = shown.first { o in
                (m.mark.kind == .clicked && o.mark.kind == .stoppedBefore) || (m.mark.kind == .stoppedBefore && o.mark.kind == .clicked)
            }
            drawMark(m.mark, at: m.p, elapsed: m.t, labelLeft: other.map { $0.p.x > m.p.x } ?? false)
        }
    }

    private func drawMark(_ mark: PointerMark, at p: CGPoint, elapsed t: TimeInterval, labelLeft: Bool) {
        let a = Self.markAlpha(t)
        guard a > 0 else { return }
        let color = Self.markColor(mark.kind)
        func circle(_ r: CGFloat) -> NSBezierPath { NSBezierPath(ovalIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)) }
        // 처음에는 퍼지는 고리로 눈길을 끈다
        if t < Self.markPulse {
            let k = CGFloat(t / Self.markPulse)
            let ring = circle(18 + 34 * k)
            ring.lineWidth = 3
            color.withAlphaComponent(0.8 * (1 - k)).setStroke()
            ring.stroke()
        }
        let r: CGFloat = 16
        // 어떤 바탕 위에서도 보이게 흰 테두리를 먼저 그린다
        let outline = circle(r)
        outline.lineWidth = 6
        NSColor.white.withAlphaComponent(0.85 * a).setStroke()
        outline.stroke()
        let ring = circle(r)
        ring.lineWidth = 3
        switch mark.kind {
        case .clicked:
            color.withAlphaComponent(0.3 * a).setFill()
            ring.fill()
            color.withAlphaComponent(a).setStroke()
            ring.stroke()
            color.withAlphaComponent(a).setFill()
            circle(5).fill()
        case .stoppedBefore:
            ring.setLineDash([5, 4], count: 2, phase: 0)
            color.withAlphaComponent(a).setStroke()
            ring.stroke()
            color.withAlphaComponent(a).setFill()
            circle(3).fill()
        case .blocked:
            color.withAlphaComponent(a).setStroke()
            ring.stroke()
            let x = NSBezierPath()
            x.move(to: CGPoint(x: p.x - 7, y: p.y - 7)); x.line(to: CGPoint(x: p.x + 7, y: p.y + 7))
            x.move(to: CGPoint(x: p.x - 7, y: p.y + 7)); x.line(to: CGPoint(x: p.x + 7, y: p.y - 7))
            x.lineWidth = 3
            x.lineCapStyle = .round
            x.stroke()
        }
        // 이름표: 정한 쪽에 두되 화면 밖으로 나가면 반대쪽으로
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                                                    .foregroundColor: NSColor.white.withAlphaComponent(a)]
        let s = NSAttributedString(string: mark.label, attributes: attrs)
        let size = s.size()
        let w = size.width + 22
        let right = p.x + r + 10, left = p.x - r - 10 - w
        var x = labelLeft ? left : right
        if x + w > bounds.maxX - 10 { x = left }
        if x < bounds.minX + 10 { x = right }
        var box = CGRect(x: x, y: p.y - size.height / 2 - 5, width: w, height: size.height + 10)
        box.origin.y = min(max(box.minY, bounds.minY + 10), bounds.maxY - box.height - 10)
        (color.blended(withFraction: 0.2, of: .black) ?? color).withAlphaComponent(0.94 * a).setFill()
        NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2).fill()
        s.draw(at: CGPoint(x: box.minX + 11, y: box.minY + 5))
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
