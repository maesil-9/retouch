// Retouch 그림을 코드로 그린다. 앱 아이콘(icns)과 DMG 창 배경(tiff), 미리보기.
//   swift scripts/art/make-art.swift <Resources 폴더> <작업 폴더>
// 아이콘: 남색 스퀴클 위 유리 트랙패드에, 손가락으로 그린 ✓ 궤적과 손끝. ✓는 Retouch에서 사람이 확인하는 제스처다.
import AppKit
import CoreGraphics

let args = CommandLine.arguments
guard args.count >= 3 else { print("쓰는 법: make-art.swift <Resources> <작업 폴더>"); exit(2) }
let resources = URL(fileURLWithPath: args[1], isDirectory: true)
let work = URL(fileURLWithPath: args[2], isDirectory: true)
let fm = FileManager.default
try? fm.createDirectory(at: work, withIntermediateDirectories: true)
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

func gradient(_ colors: [CGColor], _ locations: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: srgb, colors: colors as CFArray, locations: locations)!
}

/// macOS 아이콘 모양에 가까운 초타원 (n = 5)
func squircle(_ r: CGRect, n: CGFloat = 5) -> CGPath {
    let p = CGMutablePath()
    let steps = 720
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = r.midX + r.width / 2 * copysign(pow(abs(c), 2 / n), c)
        let y = r.midY + r.height / 2 * copysign(pow(abs(s), 2 / n), s)
        i == 0 ? p.move(to: CGPoint(x: x, y: y)) : p.addLine(to: CGPoint(x: x, y: y))
    }
    p.closeSubpath()
    return p
}

/// 1024 단위 좌표(아래가 0)로 아이콘을 그린다
func drawIcon(_ ctx: CGContext, pixels: Int) {
    let s = CGFloat(pixels) / 1024
    ctx.saveGState()
    ctx.scaleBy(x: s, y: s)
    // 작은 크기에서는 선을 굵게 해 형태가 남게 한다
    let boost: CGFloat = pixels <= 32 ? 1.45 : pixels <= 64 ? 1.2 : 1

    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = squircle(body)

    // 그림자
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 24, color: color(0x000000, 0.32))
    ctx.addPath(shape)
    ctx.setFillColor(color(0x1B1F5C))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    // 바탕: 위는 밝은 남보라, 아래는 깊은 남색
    ctx.drawLinearGradient(gradient([color(0x5B6BFF), color(0x3038C2), color(0x151848)], [0, 0.5, 1]),
                           start: CGPoint(x: 330, y: 924), end: CGPoint(x: 694, y: 100),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    // 왼쪽 위 빛
    ctx.drawRadialGradient(gradient([color(0xFFFFFF, 0.28), color(0xFFFFFF, 0)], [0, 1]),
                           startCenter: CGPoint(x: 300, y: 860), startRadius: 0,
                           endCenter: CGPoint(x: 300, y: 860), endRadius: 520, options: [])

    // 유리 트랙패드
    let pad = CGRect(x: 200, y: 262, width: 624, height: 460)
    let padPath = CGPath(roundedRect: pad, cornerWidth: 70, cornerHeight: 70, transform: nil)
    ctx.saveGState()
    ctx.addPath(padPath)
    ctx.clip()
    ctx.drawLinearGradient(gradient([color(0xFFFFFF, 0.20), color(0xFFFFFF, 0.06)], [0, 1]),
                           start: CGPoint(x: 0, y: pad.maxY), end: CGPoint(x: 0, y: pad.minY), options: [])
    ctx.restoreGState()
    ctx.addPath(padPath)
    ctx.setStrokeColor(color(0xFFFFFF, 0.34))
    ctx.setLineWidth(6 * boost)
    ctx.strokePath()

    // ✓ 궤적: 짧은 팔을 오른쪽 아래로, 긴 팔을 오른쪽 위로
    let a = CGPoint(x: 330, y: 506), b = CGPoint(x: 452, y: 386), c = CGPoint(x: 706, y: 620)
    let trail = CGMutablePath()
    trail.move(to: a)
    trail.addLine(to: b)
    trail.addLine(to: c)
    // 빛 번짐
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 46, color: color(0x6FF3FF, 0.95))
    ctx.addPath(trail)
    ctx.setLineWidth(72 * boost)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setStrokeColor(color(0x8AF6FF))
    ctx.strokePath()
    ctx.restoreGState()
    // 궤적 색: 시안에서 흰색으로
    ctx.saveGState()
    ctx.addPath(trail)
    ctx.setLineWidth(72 * boost)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    ctx.drawLinearGradient(gradient([color(0x39D7F5), color(0xB9FBFF), color(0xFFFFFF)], [0, 0.6, 1]),
                           start: a, end: c, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()

    // 손끝과 물결
    if pixels > 32 {
        ctx.addEllipse(in: CGRect(x: c.x - 108, y: c.y - 108, width: 216, height: 216))
        ctx.setStrokeColor(color(0xFFFFFF, 0.30))
        ctx.setLineWidth(8)
        ctx.strokePath()
    }
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 18, color: color(0x0A0C30, 0.45))
    ctx.addEllipse(in: CGRect(x: c.x - 62, y: c.y - 62, width: 124, height: 124))
    ctx.setFillColor(color(0xFFFFFF))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.restoreGState() // clip
    ctx.restoreGState() // scale
}

func bitmap(_ px: Int) -> CGContext {
    CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

func writePNG(_ image: CGImage, _ url: URL, pointSize: NSSize? = nil) {
    let rep = NSBitmapImageRep(cgImage: image)
    if let pointSize { rep.size = pointSize }
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}

func iconImage(_ px: Int) -> CGImage {
    let ctx = bitmap(px)
    drawIcon(ctx, pixels: px)
    return ctx.makeImage()!
}

// MARK: 아이콘

let iconset = work.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try? fm.removeItem(at: iconset)
try! fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for (pt, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = scale == 1 ? "icon_\(pt)x\(pt).png" : "icon_\(pt)x\(pt)@2x.png"
    writePNG(iconImage(pt * scale), iconset.appendingPathComponent(name))
}
writePNG(iconImage(1024), work.appendingPathComponent("AppIcon-1024.png"))
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("AppIcon.icns").path]
try! iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { print("iconutil 실패"); exit(1) }

// MARK: DMG 배경 (660×400pt)

let winW: CGFloat = 660, winH: CGFloat = 400
/// Finder 아이콘 자리 (위에서 잰 좌표, 아이콘 가운데). dmg_layout.py와 같아야 한다
let appSpot = CGPoint(x: 170, y: 212), folderSpot = CGPoint(x: 490, y: 212)

func text(_ s: String, size: CGFloat, weight: NSFont.Weight, color c: NSColor, centerX: CGFloat, top: CGFloat, kern: CGFloat = 0) {
    let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: c, .kern: kern]
    let str = NSAttributedString(string: s, attributes: attrs)
    let sz = str.size()
    str.draw(at: NSPoint(x: centerX - sz.width / 2, y: winH - top - sz.height))
}

func drawBackground(scale: CGFloat, withIcons: Bool) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(winW * scale), pixelsHigh: Int(winH * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: winW, height: winH)
    let gc = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = gc
    let ctx = gc.cgContext

    // 바탕: 아주 옅은 남보라 빛
    ctx.drawLinearGradient(gradient([color(0xFBFBFF), color(0xEEF0FA)], [0, 1]),
                           start: CGPoint(x: 0, y: winH), end: CGPoint(x: 0, y: 0), options: [])
    ctx.drawRadialGradient(gradient([color(0x5B6BFF, 0.13), color(0x5B6BFF, 0)], [0, 1]),
                           startCenter: CGPoint(x: 40, y: winH - 20), startRadius: 0,
                           endCenter: CGPoint(x: 40, y: winH - 20), endRadius: 300, options: [])
    ctx.drawRadialGradient(gradient([color(0x39D7F5, 0.12), color(0x39D7F5, 0)], [0, 1]),
                           startCenter: CGPoint(x: winW - 30, y: 30), startRadius: 0,
                           endCenter: CGPoint(x: winW - 30, y: 30), endRadius: 280, options: [])

    // 제목
    text("Retouch", size: 30, weight: .bold, color: NSColor(cgColor: color(0x1C1F4A))!, centerX: winW / 2, top: 30, kern: 0.3)
    text("Drag Retouch to the Applications folder", size: 15, weight: .medium,
         color: NSColor(cgColor: color(0x4A4F6A))!, centerX: winW / 2, top: 72)
    text("왼쪽 앱을 오른쪽 응용 프로그램 폴더로 끌어다 놓으세요", size: 12, weight: .regular,
         color: NSColor(cgColor: color(0x8A8FA8))!, centerX: winW / 2, top: 95)

    // 아이콘 자리의 옅은 빛
    for spot in [appSpot, folderSpot] {
        let c = CGPoint(x: spot.x, y: winH - spot.y)
        ctx.drawRadialGradient(gradient([color(0xFFFFFF, 0.95), color(0xFFFFFF, 0)], [0, 1]),
                               startCenter: c, startRadius: 0, endCenter: c, endRadius: 110, options: [])
    }

    // 화살표: 점점 진해지는 점과 갈매기 머리
    let y = winH - appSpot.y
    let x0 = appSpot.x + 92, x1 = folderSpot.x - 100
    let dots = 7
    for i in 0..<dots {
        let t = CGFloat(i) / CGFloat(dots - 1)
        let x = x0 + (x1 - x0 - 18) * t
        let r: CGFloat = 3 + 1.6 * t
        ctx.setFillColor(color(0x4B5BFF, 0.25 + 0.6 * t))
        ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
    }
    ctx.setStrokeColor(color(0x4B5BFF, 0.9))
    ctx.setLineWidth(5)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.move(to: CGPoint(x: x1 - 12, y: y + 14))
    ctx.addLine(to: CGPoint(x: x1 + 2, y: y))
    ctx.addLine(to: CGPoint(x: x1 - 12, y: y - 14))
    ctx.strokePath()

    // 아래 안내
    text("Asks only for Accessibility permission on first launch  ·  macOS 14 or later", size: 12, weight: .regular,
         color: NSColor(cgColor: color(0x7A7F98))!, centerX: winW / 2, top: 326)
    text("처음 열면 손쉬운 사용 권한 하나만 묻습니다  ·  macOS 14 이상", size: 11, weight: .regular,
         color: NSColor(cgColor: color(0x9A9FB6))!, centerX: winW / 2, top: 345)

    if withIcons {
        // 미리보기: Finder가 그릴 아이콘과 이름을 흉내 낸다
        let app = NSImage(cgImage: iconImage(256), size: NSSize(width: 128, height: 128))
        let folder = NSWorkspace.shared.icon(forFile: "/Applications")
        for (img, spot, label) in [(app, appSpot, "Retouch"), (folder, folderSpot, "Applications")] {
            img.draw(in: NSRect(x: spot.x - 64, y: winH - spot.y - 64, width: 128, height: 128))
            text(label, size: 13, weight: .regular, color: .black, centerX: spot.x, top: spot.y + 68)
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let dmgDir = resources.appendingPathComponent("dmg", isDirectory: true)
try? fm.createDirectory(at: dmgDir, withIntermediateDirectories: true)
let bg1 = work.appendingPathComponent("background.png"), bg2 = work.appendingPathComponent("background@2x.png")
try! drawBackground(scale: 1, withIcons: false).representation(using: .png, properties: [:])!.write(to: bg1)
try! drawBackground(scale: 2, withIcons: false).representation(using: .png, properties: [:])!.write(to: bg2)
try! drawBackground(scale: 2, withIcons: true).representation(using: .png, properties: [:])!
    .write(to: work.appendingPathComponent("dmg-preview.png"))
let tiff = Process()
tiff.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")
tiff.arguments = ["-cathidpicheck", bg1.path, bg2.path, "-out", dmgDir.appendingPathComponent("background.tiff").path]
tiff.standardError = FileHandle.nullDevice
try! tiff.run()
tiff.waitUntilExit()
guard tiff.terminationStatus == 0 else { print("tiffutil 실패"); exit(1) }
print("아이콘: \(resources.appendingPathComponent("AppIcon.icns").path)")
print("DMG 배경: \(dmgDir.appendingPathComponent("background.tiff").path)")
print("미리보기: \(work.path)/AppIcon-1024.png, dmg-preview.png")
