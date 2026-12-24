import AppKit
import Foundation
import GestureEngine
import os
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

    /// 다시 쓰는 패널이 모든 공간에 들지 못하고 지금 보이지 않는 공간 하나에 묶였는가.
    /// 이렇게 되면 앞으로 불러도 다른 공간과 전체 화면 앱 위에서는 보이지 않고, collectionBehavior를 다시 줘도 풀리지 않는다.
    /// 새로 만든 창은 모든 공간에 든다. 오래 돈 코어에서 궤적 창이 전체 화면 공간 하나에 묶인 적이 있으나 계기는 찾지 못했다
    var stuckOnOtherSpace: Bool { !isOnActiveSpace }
}

enum Levels {
    static let hud = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)) + 1)
    static let border = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)))
    static let approval = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 1)
    /// 그리기 궤적. 승인 창 위에서 ✓를 그려도 보이도록 승인 창과 멈춤 테두리보다 위에 둔다. 마우스를 받지 않아 아래 단추를 가리지 않는다
    static let trail = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 2)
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
    private let log = Logger(subsystem: "local.retouch", category: "overlays")

    // MARK: HUD

    private var hud: OverlayPanel?
    private var hudLabel: NSTextField?
    private var hudHide: DispatchWorkItem?

    private var hudIcon: NSImageView?
    private var hudSurface: SurfaceView?

    /// 커서 옆 짧은 알림. symbol을 주면 종류 색 아이콘을 앞에 둔다
    func showHUD(_ text: String, symbol: String? = nil, tone: PanelTone = .info, near cgPoint: CGPoint? = nil, duration: Double = 0.9) {
        guard !muted else { return }
        let p = appKitPoint(cgPoint ?? (CGEvent(source: nil)?.location ?? .zero))
        if let old = hud, old.stuckOnOtherSpace {
            log.notice("알림 창이 다른 공간에 묶여 새로 만듦")
            hudHide?.cancel()
            old.orderOut(nil)
            hud = nil; hudLabel = nil; hudIcon = nil; hudSurface = nil
        }
        if hud == nil {
            let panel = OverlayPanel(frame: CGRect(x: 0, y: 0, width: 200, height: 40), level: Levels.hud)
            panel.appearance = PanelKit.appearance
            let root = PanelKit.surface(size: panel.contentView!.bounds.size, tone: .info, corner: 12, band: 0)
            root.autoresizingMask = [.width, .height]
            let label = NSTextField(labelWithString: "")
            label.font = .systemFont(ofSize: 15, weight: .semibold)
            label.textColor = PanelKit.text
            label.alignment = .left
            // 긴 알림은 여러 줄로 접는다
            label.usesSingleLineMode = false
            label.cell?.wraps = true
            label.cell?.isScrollable = false
            label.maximumNumberOfLines = 3
            root.addSubview(label)
            let icon = NSImageView(frame: .zero)
            root.addSubview(icon)
            panel.contentView?.addSubview(root)
            hud = panel; hudLabel = label; hudIcon = icon
            hudSurface = root.subviews.compactMap { $0 as? SurfaceView }.first
        }
        guard let hud, let hudLabel, let hudIcon else { return }
        hudLabel.stringValue = text
        hudSurface?.tone = tone
        hudSurface?.needsDisplay = true
        let iconWidth: CGFloat = symbol == nil ? 0 : 28
        if let symbol {
            let cfg = NSImage.SymbolConfiguration(pointSize: 17, weight: .bold).applying(NSImage.SymbolConfiguration(paletteColors: [tone.color]))
            hudIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        }
        hudIcon.isHidden = symbol == nil
        let fit = hudLabel.attributedStringValue.boundingRect(with: NSSize(width: 420 - 36 - iconWidth, height: 200), options: [.usesLineFragmentOrigin])
        let w = min(440, max(120, ceil(fit.width) + 36 + iconWidth))
        let h = max(40, ceil(fit.height) + 21)
        hudLabel.frame = CGRect(x: 16 + iconWidth, y: (h - ceil(fit.height)) / 2 - 1, width: w - 32 - iconWidth, height: ceil(fit.height) + 2)
        hudIcon.frame = CGRect(x: 14, y: (h - 22) / 2, width: 22, height: 22)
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
        if let old = trail, old.stuckOnOtherSpace {
            log.notice("궤적 창이 다른 공간에 묶여 새로 만듦")
            old.orderOut(nil)
            trail = nil; trailView = nil
        }
        if trail == nil {
            let panel = OverlayPanel(frame: s.frame, level: Levels.trail)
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
            v.title = String(localized: "에이전트 멈춤 · \(reason)")
            v.detail = touchID ? String(localized: "계속하려면 트랙패드에 ✓를 그리거나 Touch ID를 쓰세요")
                               : String(localized: "계속하려면 트랙패드에 ✓를 그리세요")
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

    /// 패널 안에서 상자를 누를 때 고쳐 쓰는 부분
    struct ApprovalParts {
        let hint: NSTextField
        let countdown: NSTextField
        let grantBox: NSButton?
        let autoBox: NSButton?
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

    /// 패널을 다시 짤 때 그대로 쓰는 것
    private struct ApprovalSetup {
        var grantable = false
        var grantMinutes = 0
        var autoable = false
        var autoMinutes = 0
        var autoExcept = false
        var deferrable = false
    }

    private var approvalSetup = ApprovalSetup()
    private var approvalItems: [ApprovalQueue.Item] = []
    private var countdownTimer: Timer?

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
        approvalSetup = ApprovalSetup(grantable: grantable, grantMinutes: grantMinutes, autoable: autoable, autoMinutes: autoMinutes,
                                      autoExcept: autoExcept, deferrable: onDefer != nil)
        // 상자나 단추가 있으면 마우스를 받는다. 합성 클릭은 EventGate가 버리고, 상자와 단추는 출처가 사람인 클릭만 받는다
        let panel = OverlayPanel(frame: CGRect(x: s.frame.midX, y: s.frame.midY, width: 10, height: 10), level: Levels.approval,
                                 mouse: grantable || autoable || onDefer != nil)
        panel.appearance = PanelKit.appearance
        panel.hasShadow = true
        approvalPanel = panel
        layoutApproval(items, on: s)
        panel.orderFrontRegardless()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.updateCountdown() }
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
        guard approvalPanel != nil, !items.isEmpty else { return }
        approvalState.count = items.count
        approvalState.permission = items.contains { $0.request.isPermissionRequest }
        layoutApproval(items, on: nil)
    }

    /// 패널 내용을 짜서 화면 가운데에 둔다. 상자의 선택은 approvalState에서 이어 온다
    private func layoutApproval(_ items: [ApprovalQueue.Item], on screen: NSScreen?) {
        guard let panel = approvalPanel else { return }
        approvalItems = items
        let vf = (screen ?? panel.screen ?? Self.pointerScreen())?.visibleFrame ?? panel.frame
        let setup = approvalSetup
        let (view, parts) = Self.approvalView(items, width: min(780, vf.width - 80), maxHeight: vf.height - 60,
                                              grantable: setup.grantable, grantMinutes: setup.grantMinutes,
                                              autoable: setup.autoable, autoMinutes: setup.autoMinutes, autoExcept: setup.autoExcept,
                                              deferrable: setup.deferrable, state: approvalState, target: self,
                                              grantSelector: #selector(grantClicked(_:)), autoSelector: #selector(autoClicked(_:)),
                                              deferSelector: #selector(deferClicked(_:)))
        approvalParts = parts
        let size = view.frame.size
        panel.setFrame(CGRect(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2, width: size.width, height: size.height), display: false)
        panel.contentView?.subviews.forEach { $0.removeFromSuperview() }
        panel.contentView?.addSubview(view)
        updateCountdown()
    }

    /// 가장 먼저 끝나는 요청까지 남은 시간
    private func updateCountdown() {
        guard let parts = approvalParts, let first = approvalItems.min(by: { $0.deadline < $1.deadline }) else { return }
        parts.countdown.stringValue = Self.countdownText(first, now: Date())
    }

    static func countdownText(_ item: ApprovalQueue.Item, now: Date) -> String {
        let s = max(0, Int(item.deadline.timeIntervalSince(now).rounded(.up)))
        return item.request.isPermissionRequest ? String(localized: "\(s)초 뒤 패널만 내립니다") : String(localized: "\(s)초 뒤 거부합니다")
    }

    static func approvalTitle(_ items: [ApprovalQueue.Item]) -> String {
        if items.count > 1 {
            let permission = items.contains { $0.request.isPermissionRequest }
            return permission ? String(localized: "에이전트가 권한 \(items.count)개를 묻습니다")
                              : String(localized: "에이전트가 도구 \(items.count)개를 쓰려고 합니다")
        }
        return items.first.map { ApprovalContent.headline($0.request).title } ?? ""
    }

    /// 패널 본문의 글 (꾸밈 없이)
    static func approvalBody(_ items: [ApprovalQueue.Item]) -> String {
        ApprovalContent.body(items).string
    }

    static func grantTitle(_ items: [ApprovalQueue.Item], minutes: Int) -> String {
        let what = items.count == 1 ? ApprovalQueue.grantKey(items[0].request).what : String(localized: "보이는 요청 \(items.count)개")
        return String(localized: "\(minutes)분 동안 같은 요청은 다시 묻지 않기 · \(what)")
    }

    /// 분을 '30분', '2시간', '1시간 30분', '7일'처럼
    static func durationText(minutes: Int) -> String {
        if minutes < 60 { return String(localized: "\(minutes)분") }
        if minutes % 1440 == 0 { return String(localized: "\(minutes / 1440)일") }
        if minutes % 60 == 0 { return String(localized: "\(minutes / 60)시간") }
        return String(localized: "\(minutes / 60)시간 \(minutes % 60)분")
    }

    /// 승인 패널의 내용. 창에 올리지 않고도 만들 수 있게 따로 둔다. 높이는 내용에 맞추되 maxHeight를 넘지 않는다.
    /// 위에서부터: 머리(종류 아이콘, 무엇을 하려는지, 에이전트와 폴더) / 출처와 주의 표시 / 내용 카드 / ✓와 함께 적용할 상자 / 안내
    static func approvalView(_ items: [ApprovalQueue.Item], width: CGFloat, maxHeight: CGFloat, grantable: Bool, grantMinutes: Int,
                             autoable: Bool = false, autoMinutes: Int = 0, autoExcept: Bool = false,
                             deferrable: Bool = false, state: ApprovalHintState? = nil, target: AnyObject?,
                             grantSelector: Selector? = nil, autoSelector: Selector? = nil,
                             deferSelector: Selector? = nil) -> (NSView, ApprovalParts) {
        let p = PanelKit.padding
        let single = items.count == 1
        let boxes = (grantable ? 1 : 0) + (autoable ? 1 : 0)
        let footer: CGFloat = 66
        let options: CGFloat = boxes > 0 ? CGFloat(CardView.titleHeight) + CGFloat(boxes) * 28 + 6 : 0
        let chipsBlock: CGFloat = single ? 30 : 0
        let headerBlock: CGFloat = 70
        let bodyBottom = footer + (boxes > 0 ? options + 10 : 0)
        let fixed = bodyBottom + 10 + chipsBlock + headerBlock

        // 내용 높이에 맞춘다
        let body = ApprovalContent.body(items)
        let textWidth = width - 2 * p - 28
        let storage = NSTextStorage(attributedString: body)
        let lm = NSLayoutManager()
        let tc = NSTextContainer(size: NSSize(width: textWidth, height: .greatestFiniteMagnitude))
        tc.lineFragmentPadding = 0
        lm.addTextContainer(tc)
        storage.addLayoutManager(lm)
        lm.ensureLayout(for: tc)
        let textHeight = ceil(lm.usedRect(for: tc).height)
        let bodyHeight = max(96, min(textHeight + 22, maxHeight - fixed))
        let size = CGSize(width: width, height: fixed + bodyHeight)

        let tone: PanelTone = single ? ApprovalContent.tone(items[0])
            : items.contains { $0.askedDuringAuto && $0.alwaysAsk != nil } ? .alert
            : items.contains { $0.request.isPermissionRequest } ? .permission : .allowList
        let root = PanelKit.surface(size: size, tone: tone)
        let symbol = single ? ApprovalContent.headline(items[0].request).symbol : "square.stack.3d.up.fill"
        let agents = Array(Set(items.map { Visible.reveal($0.agent, limit: 60) })).sorted()
        let subtitle = single ? ApprovalContent.subtitle(items[0])
            : String(localized: "\(agents.joined(separator: ", ")) · ✓ 한 번으로 모두 허용, X 한 번으로 모두 거부")
        PanelKit.header(in: root, tone: tone, symbol: symbol, title: approvalTitle(items), subtitle: subtitle,
                        trailing: deferrable ? 210 : 0)
        if deferrable {
            let b = HumanOnlyButton(title: String(localized: "에이전트 창에서 답하기"), target: target, action: deferSelector)
            b.bezelStyle = .rounded
            b.controlSize = .large
            b.frame = CGRect(x: width - p - 200, y: size.height - 20 - 32, width: 200, height: 32)
            root.addSubview(b)
        }
        if single {
            PanelKit.chipRow(ApprovalContent.chips(items[0]), in: root, x: p, y: size.height - headerBlock - 22, maxWidth: width - 2 * p)
        }

        let card = CardView(frame: CGRect(x: p, y: bodyBottom, width: width - 2 * p, height: bodyHeight))
        root.addSubview(card)
        let scroll = NSScrollView(frame: card.bounds.insetBy(dx: 14, dy: 10))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = textHeight > scroll.frame.height
        scroll.scrollerStyle = .overlay
        let tv = NSTextView(frame: CGRect(origin: .zero, size: scroll.contentSize))
        tv.isEditable = false
        tv.isSelectable = false
        tv.drawsBackground = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        tv.isVerticallyResizable = true
        tv.autoresizingMask = [.width]
        tv.textStorage?.setAttributedString(body)
        scroll.documentView = tv
        card.addSubview(scroll)

        var grantBox: NSButton?
        var autoBox: NSButton?
        if boxes > 0 {
            let opts = CardView(frame: CGRect(x: p, y: footer, width: width - 2 * p, height: options))
            opts.title = String(localized: "✓와 함께 적용")
            root.addSubview(opts)
            var y = options - CardView.titleHeight - 24
            if grantable {
                let box = HumanOnlyCheckbox(checkboxWithTitle: grantTitle(items, minutes: grantMinutes), target: target, action: grantSelector)
                box.font = .systemFont(ofSize: 13)
                box.lineBreakMode = .byTruncatingMiddle
                box.state = state?.grantOn == true ? .on : .off
                box.frame = CGRect(x: 12, y: y, width: opts.bounds.width - 24, height: 24)
                opts.addSubview(box)
                grantBox = box
                y -= 28
            }
            if autoable {
                let text = autoExcept
                    ? String(localized: "앞으로 \(durationText(minutes: autoMinutes)) 동안 승인 요청을 묻지 않고 허용 (항상 묻기 목록은 빼고, 멈추면 끝남)")
                    : String(localized: "앞으로 \(durationText(minutes: autoMinutes)) 동안 모든 승인 요청을 묻지 않고 허용 (멈추면 끝남)")
                let box = HumanOnlyCheckbox(checkboxWithTitle: text, target: target, action: autoSelector)
                box.font = .systemFont(ofSize: 13, weight: .semibold)
                box.contentTintColor = .systemRed
                box.state = state?.autoOn == true ? .on : .off
                box.frame = CGRect(x: 12, y: y, width: opts.bounds.width - 24, height: 24)
                opts.addSubview(box)
                autoBox = box
            }
        }

        let hintState = state ?? ApprovalHintState(permission: items.contains { $0.request.isPermissionRequest }, count: items.count,
                                                   grantMinutes: grantMinutes, autoMinutes: autoMinutes, autoExcept: autoExcept)
        let hint = NSTextField(labelWithAttributedString: PanelKit.gestureText(hintText(hintState), size: 14))
        hint.lineBreakMode = .byTruncatingTail
        hint.frame = CGRect(x: p, y: 36, width: width - 2 * p, height: 22)
        root.addSubview(hint)
        let hint2 = PanelKit.label(boxes > 0 || deferrable
            ? String(localized: "허용과 거부는 그리기로만 합니다. 그리기 자세(넓게 벌린 두 손가락)로 그리세요.")
            : String(localized: "이 패널은 클릭과 키 입력을 받지 않습니다. 그리기 자세(넓게 벌린 두 손가락)로 그리세요."),
            size: 11, color: PanelKit.secondary)
        hint2.frame = CGRect(x: p, y: 16, width: width - 2 * p - 220, height: 16)
        root.addSubview(hint2)
        let countdown = PanelKit.label("", size: 11.5, weight: .medium, color: PanelKit.secondary)
        countdown.alignment = .right
        countdown.frame = CGRect(x: width - p - 210, y: 16, width: 210, height: 16)
        if let first = items.min(by: { $0.deadline < $1.deadline }) { countdown.stringValue = countdownText(first, now: Date()) }
        root.addSubview(countdown)
        return (root, ApprovalParts(hint: hint, countdown: countdown, grantBox: grantBox, autoBox: autoBox))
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
        approvalParts?.hint.attributedStringValue = PanelKit.gestureText(Self.hintText(approvalState), size: 14)
    }

    @objc private func autoClicked(_ sender: NSButton) {
        guard humanClick(sender) else { return }
        approvalState.autoOn = sender.state == .on
        autoToggle?(approvalState.autoOn)
        approvalParts?.hint.attributedStringValue = PanelKit.gestureText(Self.hintText(approvalState), size: 14)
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
        countdownTimer?.invalidate()
        countdownTimer = nil
        approvalItems = []
        grantToggle = nil
        autoToggle = nil
        deferAction = nil
        approvalParts = nil
        watchView?.hideStep = false
        watchView?.needsDisplay = true
    }

    /// 승인 패널 위에 다른 창이 겹쳐 있는지
    func approvalOccluded() -> Bool { Self.occluded(approvalPanel) }

    /// 패널 위에 다른 앱의 창이 겹쳐 있는지. 패널이 없으면 가린 것으로 본다
    static func occluded(_ panel: NSPanel?) -> Bool {
        guard let panel, panel.windowNumber > 0 else { return true }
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

    // MARK: 자동 승인 켜기 확인 패널 (버튼 없음)

    private(set) var autoOfferPanel: OverlayPanel?
    private var autoOfferCountdown: NSTextField?
    private var autoOfferTimer: Timer?

    /// 메뉴에서 자동 승인 켜기를 골랐을 때 화면 가운데에 띄운다. 클릭을 받지 않고, 트랙패드 ✓로 켜고 X로 내린다
    func showAutoOffer(minutes: Int, deadline: Date, autoExcept: Bool) {
        hideAutoOffer()
        guard !muted, let s = Self.pointerScreen() else { return }
        let vf = s.visibleFrame
        let (view, countdown) = Self.autoOfferView(minutes: minutes, autoExcept: autoExcept, deadline: deadline, width: min(680, vf.width - 80))
        let size = view.frame.size
        let panel = OverlayPanel(frame: CGRect(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2, width: size.width, height: size.height),
                                 level: Levels.approval)
        panel.appearance = PanelKit.appearance
        panel.hasShadow = true
        panel.contentView?.addSubview(view)
        autoOfferPanel = panel
        autoOfferCountdown = countdown
        panel.orderFrontRegardless()
        autoOfferTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.autoOfferCountdown?.stringValue = Self.autoOfferCountdownText(deadline: deadline, now: Date())
        }
    }

    func hideAutoOffer() {
        autoOfferPanel?.orderOut(nil)
        autoOfferPanel = nil
        autoOfferCountdown = nil
        autoOfferTimer?.invalidate()
        autoOfferTimer = nil
    }

    /// 확인 패널 위에 다른 창이 겹쳐 있는지
    func autoOfferOccluded() -> Bool { Self.occluded(autoOfferPanel) }

    static func autoOfferCountdownText(deadline: Date, now: Date) -> String {
        let s = max(0, Int(deadline.timeIntervalSince(now).rounded(.up)))
        return String(localized: "\(s)초 뒤 켜지 않고 내립니다")
    }

    /// 확인 패널 본문: 무엇이 켜지는지, 무엇은 그대로 묻는지, 어떻게 끝나는지
    static func autoOfferLines(minutes: Int, autoExcept: Bool) -> [String] {
        [
            String(localized: "앞으로 \(durationText(minutes: minutes)) 동안 모든 에이전트의 승인 요청을 묻지 않고 허용합니다."),
            autoExcept ? String(localized: "항상 묻기 목록에 맞는 요청은 그대로 승인 패널에 띄워 묻습니다.")
                       : String(localized: "항상 묻기가 꺼져 있어 어떤 요청도 묻지 않습니다."),
            String(localized: "멈추거나, 메뉴에서 '자동 승인 끝내기'를 누르거나, Retouch를 다시 켜면 끝납니다."),
            String(localized: "허용한 요청은 모두 감사 기록에 남습니다."),
        ]
    }

    /// 자동 승인 켜기 확인 패널의 내용. 창에 올리지 않고도 만들 수 있게 따로 둔다. 남은 시간 표시도 함께 돌려준다
    static func autoOfferView(minutes: Int, autoExcept: Bool, deadline: Date, width: CGFloat, now: Date = Date()) -> (NSView, NSTextField) {
        let p = PanelKit.padding
        let para = NSMutableParagraphStyle()
        para.paragraphSpacing = 7
        para.lineSpacing = 2
        let body = NSMutableAttributedString()
        for (i, line) in autoOfferLines(minutes: minutes, autoExcept: autoExcept).enumerated() {
            body.append(NSAttributedString(string: (i == 0 ? "" : "\n") + line, attributes: [
                .font: NSFont.systemFont(ofSize: i == 0 ? 14.5 : 13, weight: i == 0 ? .semibold : .regular),
                .foregroundColor: i == 0 ? PanelKit.text : PanelKit.secondary, .paragraphStyle: para,
            ]))
        }
        let textWidth = width - 2 * p - 28
        let textHeight = ceil(body.boundingRect(with: NSSize(width: textWidth, height: 1000), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
        let footer: CGFloat = 66
        let cardHeight = textHeight + 26
        let size = CGSize(width: width, height: footer + cardHeight + 10 + PanelKit.headerHeight)
        let root = PanelKit.surface(size: size, tone: .alert)
        PanelKit.header(in: root, tone: .alert, symbol: "checkmark.shield.fill", title: String(localized: "자동 승인을 켤까요?"),
                        subtitle: String(localized: "메뉴 막대에서 고름 · \(durationText(minutes: minutes))"))
        let card = CardView(frame: CGRect(x: p, y: footer, width: width - 2 * p, height: cardHeight))
        card.accent = PanelTone.alert.color
        root.addSubview(card)
        let text = NSTextField(wrappingLabelWithString: "")
        text.attributedStringValue = body
        text.frame = CGRect(x: 14, y: 12, width: textWidth, height: textHeight + 2)
        card.addSubview(text)
        // 남은 시간은 안내 줄 오른쪽에, 클릭을 받지 않는다는 줄은 맨 아래에 너비를 다 써서 둔다 (영어가 길다)
        let hint = NSTextField(labelWithAttributedString: PanelKit.gestureText(String(localized: "트랙패드에 ✓를 그리면 켜고, X를 그리면 켜지 않습니다."), size: 14))
        hint.lineBreakMode = .byTruncatingTail
        hint.frame = CGRect(x: p, y: 36, width: width - 2 * p - 150, height: 22)
        root.addSubview(hint)
        let countdown = PanelKit.label(autoOfferCountdownText(deadline: deadline, now: now), size: 11.5, weight: .medium, color: PanelKit.secondary)
        countdown.alignment = .right
        countdown.frame = CGRect(x: width - p - 150, y: 39, width: 150, height: 16)
        root.addSubview(countdown)
        let hint2 = PanelKit.label(String(localized: "이 패널은 클릭과 키 입력을 받지 않습니다. 그리기 자세(넓게 벌린 두 손가락)로 그리세요."),
                                   size: 11, color: PanelKit.secondary)
        hint2.lineBreakMode = .byTruncatingTail
        hint2.frame = CGRect(x: p, y: 16, width: width - 2 * p, height: 16)
        root.addSubview(hint2)
        return (root, countdown)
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
    /// '이거'를 보낼 곳
    struct PointTarget {
        var name: String
        /// 그 에이전트의 작업 폴더 (~로 줄인 것)
        var folder: String?
        /// 마지막으로 훅이나 채널로 움직인 때
        var lastActive: Date?
        var send: () -> Void
    }

    private var pointTargets: [PointTarget] = []
    private var pointCancelAction: (() -> Void)?
    private var pointTimeout: DispatchWorkItem?
    /// 보내기 패널을 저절로 닫는 시간
    static let pointPanelSeconds: Double = 45

    /// 보낼 것(가리킨 앱, 요소, 주소, 스크린샷)과 보낼 곳(최근에 움직인 세션부터)을 보이고 사람이 고르게 한다
    func showPoint(_ ctx: PointedContext, imageData: Data?, targets: [PointTarget], cancel: @escaping () -> Void) {
        hidePoint()
        guard !muted else { return }
        let p = appKitPoint(CGEvent(source: nil)?.location ?? .zero)
        pointTargets = targets
        pointCancelAction = cancel
        let view = Self.pointView(ctx, image: imageData.flatMap { NSImage(data: $0) }, targets: targets, target: self,
                                  choose: #selector(pointChosen(_:)), cancel: #selector(pointCancel(_:)))
        let size = view.frame.size
        var frame = CGRect(x: p.x + 20, y: p.y - size.height - 20, width: size.width, height: size.height)
        if let s = screen(containing: p)?.visibleFrame {
            frame.origin.x = min(max(frame.minX, s.minX + 8), s.maxX - size.width - 8)
            frame.origin.y = min(max(frame.minY, s.minY + 8), s.maxY - size.height - 8)
        }
        let panel = OverlayPanel(frame: frame, level: Levels.hud, mouse: true)
        panel.appearance = PanelKit.appearance
        panel.hasShadow = true
        panel.contentView?.addSubview(view)
        panel.orderFrontRegardless()
        pointPanel = panel
        // 잊고 둔 패널이 화면에 남지 않게
        let work = DispatchWorkItem { [weak self] in
            self?.pointCancelAction?()
            self?.hidePoint()
        }
        pointTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pointPanelSeconds, execute: work)
    }

    /// 보내기 패널의 내용. 창에 올리지 않고도 만들 수 있게 따로 둔다
    static func pointView(_ ctx: PointedContext, image: NSImage?, targets: [PointTarget], target: AnyObject?,
                          choose: Selector?, cancel: Selector?, now: Date = Date()) -> NSView {
        let width: CGFloat = 520
        let p = PanelKit.padding
        let inner = width - 2 * p

        // 보낼 것: 스크린샷 왼쪽, 글 오른쪽
        let info = pointInfo(ctx)
        let imageWidth: CGFloat = image == nil ? 0 : 168
        let textWidth = inner - 28 - (image == nil ? 0 : imageWidth + 14)
        let textHeight = ceil(info.boundingRect(with: NSSize(width: textWidth, height: 1000), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
        let whatHeight = CardView.titleHeight + max(image == nil ? 0 : 108, textHeight) + 14
        let rowHeight: CGFloat = 34
        let whereHeight = CardView.titleHeight + CGFloat(max(targets.count, 1)) * rowHeight + 8
        let chips = pointChips(ctx, hasImage: image != nil)
        let footer: CGFloat = 54
        let height = 70 + (chips.isEmpty ? 0 : 30) + whatHeight + 10 + whereHeight + footer

        let root = PanelKit.surface(size: CGSize(width: width, height: height), tone: .send)
        PanelKit.header(in: root, tone: .send, symbol: "hand.point.up.left.fill", title: String(localized: "이거를 보낼까요?"),
                        subtitle: String(localized: "고른 에이전트만 30초 안에 한 번 가져갈 수 있습니다"))
        var top = height - 70
        if !chips.isEmpty {
            PanelKit.chipRow(chips, in: root, x: p, y: top - 22, maxWidth: inner)
            top -= 30
        }

        let what = CardView(frame: CGRect(x: p, y: top - whatHeight, width: inner, height: whatHeight))
        what.title = String(localized: "보낼 것")
        root.addSubview(what)
        var tx: CGFloat = 14
        if let image {
            let iv = NSImageView(frame: CGRect(x: 14, y: 10, width: imageWidth, height: 108))
            iv.image = image
            iv.imageScaling = .scaleProportionallyUpOrDown
            iv.wantsLayer = true
            iv.layer?.cornerRadius = 8
            iv.layer?.masksToBounds = true
            what.addSubview(iv)
            tx += imageWidth + 14
        }
        let text = NSTextField(labelWithAttributedString: info)
        text.maximumNumberOfLines = 0
        text.lineBreakMode = .byWordWrapping
        text.preferredMaxLayoutWidth = textWidth
        text.frame = CGRect(x: tx, y: whatHeight - CardView.titleHeight - textHeight - 2, width: textWidth, height: textHeight)
        what.addSubview(text)
        top -= whatHeight + 10

        let dest = CardView(frame: CGRect(x: p, y: top - whereHeight, width: inner, height: whereHeight))
        dest.title = String(localized: "보낼 곳")
        root.addSubview(dest)
        if targets.isEmpty {
            let none = PanelKit.label(String(localized: "연결된 에이전트가 없습니다. 설정 > 에이전트에서 Claude Code를 연결하세요."), size: 12.5, color: PanelKit.secondary)
            none.frame = CGRect(x: 14, y: 10, width: inner - 28, height: 20)
            dest.addSubview(none)
        }
        for (i, t) in targets.enumerated() {
            let b = NSButton(title: "", target: target, action: choose)
            b.tag = i
            b.bezelStyle = .rounded
            b.controlSize = .large
            b.alignment = .left
            b.attributedTitle = targetTitle(t, now: now)
            if i == 0 { b.bezelColor = .systemPurple }
            b.frame = CGRect(x: 10, y: whereHeight - CardView.titleHeight - CGFloat(i + 1) * rowHeight + 2, width: inner - 20, height: 30)
            dest.addSubview(b)
        }

        let note = PanelKit.label(String(localized: "\(Int(pointPanelSeconds))초 뒤 저절로 닫힙니다"), size: 11, color: PanelKit.secondary)
        note.frame = CGRect(x: p, y: 20, width: inner - 120, height: 16)
        root.addSubview(note)
        let c = NSButton(title: String(localized: "취소"), target: target, action: cancel)
        c.bezelStyle = .rounded
        c.controlSize = .large
        c.frame = CGRect(x: width - p - 100, y: 14, width: 100, height: 30)
        root.addSubview(c)
        return root
    }

    /// 보낼 것의 글: 앱과 창, 요소, 값, 주소. 페이지에서 온 글이므로 보이지 않는 글자를 드러낸다
    static func pointInfo(_ ctx: PointedContext) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let strong: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13.5, weight: .semibold), .foregroundColor: PanelKit.text]
        let plain: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: NSColor.white.withAlphaComponent(0.85)]
        let key: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11.5, weight: .semibold), .foregroundColor: PanelKit.tertiary]
        func row(_ k: String, _ v: NSAttributedString) {
            if out.length > 0 { out.append(NSAttributedString(string: "\n")) }
            out.append(NSAttributedString(string: k + "  ", attributes: key))
            out.append(v)
        }
        let app = Visible.reveal(ctx.app ?? String(localized: "알 수 없는 앱"), limit: 60)
        out.append(NSAttributedString(string: app, attributes: strong))
        if let w = ctx.windowTitle, !w.isEmpty {
            out.append(NSAttributedString(string: "  —  " + Visible.reveal(w, limit: 120), attributes: plain))
        }
        if let e = ctx.element {
            let what = [e.role, e.label].compactMap { $0 }.filter { !$0.isEmpty }.map { Visible.reveal($0, limit: 80) }.joined(separator: " · ")
            if !what.isEmpty { row(String(localized: "요소"), NSAttributedString(string: what, attributes: plain)) }
            if let v = e.value, !v.isEmpty {
                row(String(localized: "값"), NSAttributedString(string: "“" + Visible.reveal(v, limit: 160) + "”", attributes: ApprovalContent.Style.mono))
            }
        }
        if let u = ctx.url {
            let shown = ApprovalContent.url(u).mutableCopy() as! NSMutableAttributedString
            if shown.string.hasSuffix("\n") { shown.deleteCharacters(in: NSRange(location: shown.length - 1, length: 1)) }
            row(String(localized: "주소"), shown)
        }
        return out
    }

    static func pointChips(_ ctx: PointedContext, hasImage: Bool) -> [Chip] {
        var out: [Chip] = []
        if ctx.url != nil {
            out.append(Chip(text: String(localized: "페이지 글은 '신뢰할 수 없는 내용'으로 표시해 보냄"), color: .systemYellow, symbol: "shield.lefthalf.filled"))
        }
        if !hasImage {
            out.append(Chip(text: String(localized: "스크린샷 없음 · 화면 기록 권한이 없거나 꺼 둠"), color: .systemGray, symbol: "eye.slash"))
        }
        return out
    }

    /// 단추 글: 이름, 작업 폴더, 마지막으로 움직인 때
    static func targetTitle(_ t: PointTarget, now: Date) -> NSAttributedString {
        let out = NSMutableAttributedString(string: t.name, attributes: [.font: NSFont.systemFont(ofSize: 13.5, weight: .semibold), .foregroundColor: NSColor.white])
        let dim: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: NSColor.white.withAlphaComponent(0.72)]
        if let f = t.folder { out.append(NSAttributedString(string: "   " + Visible.reveal(f, limit: 60), attributes: dim)) }
        if let a = t.lastActive { out.append(NSAttributedString(string: "   ·   " + activityText(a, now: now), attributes: dim)) }
        return out
    }

    static func activityText(_ d: Date, now: Date) -> String {
        let s = max(0, now.timeIntervalSince(d))
        if s < 60 { return String(localized: "방금 움직임") }
        if s < 3600 { return String(localized: "\(Int(s / 60))분 전 움직임") }
        return String(localized: "\(Int(s / 3600))시간 전 움직임")
    }

    @objc private func pointChosen(_ sender: NSButton) {
        guard pointTargets.indices.contains(sender.tag) else { return }
        // 합성 클릭은 EventGate가 Retouch를 겨냥한 입력으로 보고 버린다. 여기까지 온 클릭은 사람의 것이다
        pointTargets[sender.tag].send()
        hidePoint()
    }

    @objc private func pointCancel(_ sender: NSButton) {
        pointCancelAction?()
        hidePoint()
    }

    func hidePoint() {
        pointTimeout?.cancel()
        pointTimeout = nil
        pointPanel?.orderOut(nil)
        pointPanel = nil
        pointTargets = []
        pointCancelAction = nil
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

    var title = ""
    var detail = ""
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
        // 위쪽 가운데 띠: 멈춤 아이콘, 무엇 때문에 멈췄는지, 어떻게 계속하는지
        let t = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 17, weight: .bold), .foregroundColor: NSColor.white])
        let d = NSAttributedString(string: detail, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium),
                                                                 .foregroundColor: NSColor.white.withAlphaComponent(0.9)])
        let textWidth = max(t.size().width, d.size().width)
        let box = CGRect(x: bounds.midX - (textWidth + 76) / 2, y: bounds.maxY - 34 - 62, width: textWidth + 76, height: 62)
        let pill = NSBezierPath(roundedRect: box, xRadius: 16, yRadius: 16)
        NSColor.systemRed.withAlphaComponent(0.94).setFill()
        pill.fill()
        NSColor.white.withAlphaComponent(0.25).setStroke()
        pill.lineWidth = 1
        pill.stroke()
        let cfg = NSImage.SymbolConfiguration(pointSize: 26, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.systemRed, .white]))
        if let icon = NSImage(systemSymbolName: "pause.circle.fill", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
            icon.draw(in: CGRect(x: box.minX + 16, y: box.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height))
        }
        t.draw(at: CGPoint(x: box.minX + 58, y: box.midY + 2))
        d.draw(at: CGPoint(x: box.minX + 58, y: box.midY - d.size().height - 3))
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
        let cardPath = NSBezierPath(roundedRect: card, xRadius: 14, yRadius: 14)
        NSColor.black.withAlphaComponent(0.72).setFill()
        cardPath.fill()
        NSColor.white.withAlphaComponent(0.12).setStroke()
        cardPath.lineWidth = 1
        cardPath.stroke()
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
