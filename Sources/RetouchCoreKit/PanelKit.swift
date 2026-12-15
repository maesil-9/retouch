import AppKit
import Foundation

/// 패널의 종류. 머리의 아이콘 바탕, 테두리, 머리 띠의 색을 정한다
enum PanelTone {
    /// 에이전트의 권한 확인
    case permission
    /// 허용 목록에 맞은 호출
    case allowList
    /// 자동 승인 중에도 묻는 요청, 멈춤
    case alert
    /// '이거' 보내기
    case send
    /// 알림
    case info
    /// 할 일을 마침, 허용
    case done

    var color: NSColor {
        switch self {
        case .permission: .systemOrange
        case .allowList: .systemBlue
        case .alert: .systemRed
        case .send: .systemPurple
        case .info: .systemGray
        case .done: .systemGreen
        }
    }
}

/// 코어가 띄우는 패널의 공통 모양.
/// - 바탕은 뒤 화면을 흐리게 비추는 반투명. 뒤 창의 글자는 흐려져 패널 글자와 섞여 읽히지 않는다.
/// - 머리: 종류 색의 아이콘, 제목, 부제. 위쪽 띠도 종류 색으로 옅게 물든다.
/// - 구역은 카드로 나누고, 패널 글자는 늘 어두운 모양으로 그린다 (어느 배경 위에서도 같은 대비).
/// 모두 draw로 그려서 창에 올리지 않고도 그림으로 뽑을 수 있다.
enum PanelKit {
    static let corner: CGFloat = 18
    static let padding: CGFloat = 22
    static let headerHeight: CGFloat = 70
    /// 흐림 위에 덮는 어두운 틴트의 불투명도. 낮을수록 뒤가 더 비친다
    static let tintAlpha: CGFloat = 0.58
    static let appearance = NSAppearance(named: .darkAqua)

    static let text = NSColor.white
    static let secondary = NSColor.white.withAlphaComponent(0.66)
    static let tertiary = NSColor.white.withAlphaComponent(0.45)

    /// 패널 바탕. 내용은 돌려준 뷰에 올린다
    static func surface(size: CGSize, tone: PanelTone, corner: CGFloat = corner, band: CGFloat = headerHeight) -> NSView {
        let root = NSView(frame: CGRect(origin: .zero, size: size))
        root.appearance = appearance
        let fx = NSVisualEffectView(frame: root.bounds)
        fx.material = .hudWindow
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.maskImage = roundedMask(corner)
        fx.autoresizingMask = [.width, .height]
        root.addSubview(fx)
        let tint = SurfaceView(frame: root.bounds)
        tint.tone = tone
        tint.corner = corner
        tint.band = band
        tint.autoresizingMask = [.width, .height]
        root.addSubview(tint)
        return root
    }

    static func roundedMask(_ r: CGFloat) -> NSImage {
        let edge = r * 2 + 1
        let img = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        img.resizingMode = .stretch
        return img
    }

    /// 머리: 아이콘, 제목, 부제. trailing은 오른쪽 끝에 둘 단추 너비 (그 자리를 비워 둔다)
    @discardableResult
    static func header(in root: NSView, tone: PanelTone, symbol: String, title: String, subtitle: String?,
                       trailing: CGFloat = 0, top: CGFloat? = nil) -> (title: NSTextField, subtitle: NSTextField) {
        let w = root.bounds.width
        let top = top ?? root.bounds.height
        let badge = BadgeView(frame: CGRect(x: padding, y: top - 18 - 38, width: 38, height: 38))
        badge.tone = tone
        badge.symbol = symbol
        root.addSubview(badge)
        let x = padding + 38 + 14
        let width = w - x - padding - trailing
        let t = label(title, size: 18, weight: .bold)
        t.lineBreakMode = .byTruncatingTail
        t.frame = CGRect(x: x, y: top - 14 - 24, width: width, height: 24)
        root.addSubview(t)
        let s = label(subtitle ?? "", size: 12.5, color: secondary)
        s.lineBreakMode = .byTruncatingMiddle
        s.frame = CGRect(x: x, y: top - 40 - 18, width: width, height: 18)
        s.isHidden = subtitle == nil
        root.addSubview(s)
        return (t, s)
    }

    static func label(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = text) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.drawsBackground = false
        return l
    }

    /// 작은 알약 꼴의 표시들을 한 줄로 늘어놓는다. 넘치면 뒤의 것은 뺀다
    static func chipRow(_ chips: [Chip], in root: NSView, x: CGFloat, y: CGFloat, maxWidth: CGFloat) {
        var cx = x
        for c in chips {
            let v = ChipView(chip: c)
            let size = v.fittingSize
            guard cx + size.width <= x + maxWidth else { break }
            v.frame = CGRect(x: cx, y: y, width: size.width, height: size.height)
            root.addSubview(v)
            cx += size.width + 6
        }
    }

    /// ✓와 X를 색으로 드러낸 안내문
    static func gestureText(_ s: String, size: CGFloat, weight: NSFont.Weight = .semibold, color: NSColor = text) -> NSAttributedString {
        let out = NSMutableAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
        let ns = s as NSString
        for (glyph, c) in [("✓", NSColor.systemGreen), ("X", NSColor.systemRed)] {
            var r = ns.range(of: glyph)
            while r.location != NSNotFound {
                out.addAttributes([.foregroundColor: c, .font: NSFont.systemFont(ofSize: size + 2, weight: .heavy)], range: r)
                let next = r.location + r.length
                r = ns.range(of: glyph, range: NSRange(location: next, length: ns.length - next))
            }
        }
        return out
    }

    /// 창에 올리지 않고 그림으로 (시험과 스냅숏). background를 주면 그 위에 얹어 반투명을 흉내 낸다
    static func png(_ view: NSView, background: NSColor? = nil) -> Data? {
        let frame = view.bounds
        let host = NSView(frame: frame)
        host.appearance = appearance
        if let background {
            host.wantsLayer = true
            host.layer?.backgroundColor = background.cgColor
        }
        host.addSubview(view)
        guard let rep = host.bitmapImageRepForCachingDisplay(in: frame) else { return nil }
        if let background {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            background.setFill()
            frame.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        host.cacheDisplay(in: frame, to: rep)
        view.removeFromSuperview()
        return rep.representation(using: .png, properties: [:])
    }
}

/// 알약 꼴 표시 하나
struct Chip {
    var text: String
    var color: NSColor
    var symbol: String?
    /// 강하게 (경고)
    var strong = false
}

/// 패널 바탕: 반투명 틴트, 종류 색의 머리 띠와 테두리
final class SurfaceView: NSView {
    var tone: PanelTone = .info
    var corner: CGFloat = PanelKit.corner
    var band: CGFloat = PanelKit.headerHeight

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.75, dy: 0.75)
        let path = NSBezierPath(roundedRect: r, xRadius: corner, yRadius: corner)
        NSColor.black.withAlphaComponent(PanelKit.tintAlpha).setFill()
        path.fill()
        if band > 0 {
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            let g = NSGradient(starting: tone.color.withAlphaComponent(0.30), ending: tone.color.withAlphaComponent(0))
            g?.draw(in: CGRect(x: r.minX, y: r.maxY - band, width: r.width, height: band), angle: -90)
            NSGraphicsContext.restoreGraphicsState()
        }
        path.lineWidth = 1.5
        tone.color.withAlphaComponent(0.85).setStroke()
        path.stroke()
    }
}

/// 머리의 둥근 아이콘
final class BadgeView: NSView {
    var tone: PanelTone = .info
    var symbol = "questionmark"

    override func draw(_ dirtyRect: NSRect) {
        tone.color.setFill()
        NSBezierPath(ovalIn: bounds).fill()
        let cfg = NSImage.SymbolConfiguration(pointSize: bounds.height * 0.46, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        guard let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return }
        let s = img.size
        img.draw(in: CGRect(x: bounds.midX - s.width / 2, y: bounds.midY - s.height / 2, width: s.width, height: s.height))
    }
}

/// 알약 꼴 표시
final class ChipView: NSView {
    let chip: Chip
    private let attributed: NSAttributedString

    init(chip: Chip) {
        self.chip = chip
        let font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        attributed = NSAttributedString(string: chip.text, attributes: [.font: font, .foregroundColor: chip.strong ? NSColor.white : chip.color.highlight(withLevel: 0.35) ?? chip.color])
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var iconWidth: CGFloat { chip.symbol == nil ? 0 : 16 }

    override var fittingSize: NSSize {
        NSSize(width: ceil(attributed.size().width) + 20 + iconWidth, height: 22)
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        chip.color.withAlphaComponent(chip.strong ? 0.85 : 0.20).setFill()
        path.fill()
        chip.color.withAlphaComponent(chip.strong ? 1 : 0.55).setStroke()
        path.lineWidth = 1
        path.stroke()
        var x: CGFloat = 10
        if let symbol = chip.symbol {
            let cfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .bold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [chip.strong ? .white : chip.color.highlight(withLevel: 0.35) ?? chip.color]))
            if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
                img.draw(in: CGRect(x: x, y: bounds.midY - img.size.height / 2, width: img.size.width, height: img.size.height))
            }
            x += iconWidth
        }
        attributed.draw(at: CGPoint(x: x, y: bounds.midY - attributed.size().height / 2))
    }
}

/// 구역 카드. 위에 작은 제목을 단다
final class CardView: NSView {
    var title = ""
    var accent: NSColor?
    static let titleHeight: CGFloat = 26

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        NSColor.white.withAlphaComponent(0.07).setFill()
        path.fill()
        (accent?.withAlphaComponent(0.55) ?? NSColor.white.withAlphaComponent(0.10)).setStroke()
        path.lineWidth = 1
        path.stroke()
        guard !title.isEmpty else { return }
        let s = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                                                               .foregroundColor: PanelKit.secondary, .kern: 0.4])
        s.draw(at: CGPoint(x: 14, y: bounds.maxY - 8 - s.size().height))
    }
}
