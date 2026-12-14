import AppKit
import ApplicationServices
import Foundation
import RetouchIPC
import ScreenCaptureKit

/// '이거': 커서 아래 UI 요소, 창, URL, 그 영역의 스크린샷을 묶는다.
/// 비밀번호 칸은 가리고, 페이지에서 온 글은 신뢰할 수 없는 내용으로 표시한다.
enum PointCapture {
    static func context(at cgPoint: CGPoint) -> PointedContext {
        let system = AXUIElementCreateSystemWide()
        var el: AXUIElement?
        _ = AXUIElementCopyElementAtPosition(system, Float(cgPoint.x), Float(cgPoint.y), &el)
        var pid: pid_t = 0
        if let el { AXUIElementGetPid(el, &pid) }
        let app = NSRunningApplication(processIdentifier: pid)
        var element: PointedContext.Element?
        var windowTitle: String?
        var url: String?
        if let el {
            let role: String? = attr(el, kAXRoleAttribute)
            let subrole: String? = attr(el, kAXSubroleAttribute)
            let label: String? = attr(el, kAXTitleAttribute) ?? attr(el, kAXDescriptionAttribute) ?? attr(el, "AXLabel")
            var value: String? = (attr(el, kAXValueAttribute) as Any?).flatMap { v in
                if let s = v as? String { return s }
                if let n = v as? NSNumber { return n.stringValue }
                return nil
            }
            if role == "AXSecureTextField" || subrole == "AXSecureTextField" { value = value == nil ? nil : String(localized: "(비밀번호 칸, 가림)") }
            if let v = value, v.count > 2000 { value = String(v.prefix(2000)) + "…" }
            element = .init(role: role, label: label.map { String($0.prefix(300)) }, value: value)
            // 위로 올라가며 창 제목과 웹 페이지 주소를 찾는다
            var cur: AXUIElement? = el
            for _ in 0..<60 {
                guard let c = cur else { break }
                let r: String? = attr(c, kAXRoleAttribute)
                if url == nil, r == "AXWebArea", let u: URL = attr(c, "AXURL") { url = u.absoluteString }
                if r == kAXWindowRole as String {
                    windowTitle = attr(c, kAXTitleAttribute)
                    if url == nil, let doc: String = attr(c, kAXDocumentAttribute) { url = doc }
                    break
                }
                cur = attr(c, kAXParentAttribute)
            }
        }
        return PointedContext(app: app?.localizedName, bundleID: app?.bundleIdentifier, windowTitle: windowTitle,
                              element: element, url: url, screenshotPNG: nil)
    }

    /// 화면 기록 권한이 이미 있을 때만 찍는다. 권한을 묻지 않는다.
    static func screenshot(around cgPoint: CGPoint, completion: @escaping (Data?) -> Void) {
        guard CGPreflightScreenCaptureAccess() else { completion(nil); return }
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first(where: { $0.frame.contains(cgPoint) }) ?? content.displays.first else {
                    completion(nil); return
                }
                let mine = content.applications.filter { $0.processID == getpid() }
                let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
                let cfg = SCStreamConfiguration()
                let rect = CGRect(x: cgPoint.x - display.frame.minX - 300, y: cgPoint.y - display.frame.minY - 200, width: 600, height: 400)
                cfg.sourceRect = rect.intersection(CGRect(origin: .zero, size: display.frame.size))
                cfg.width = Int(cfg.sourceRect.width * 2)
                cfg.height = Int(cfg.sourceRect.height * 2)
                cfg.showsCursor = true
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
                let rep = NSBitmapImageRep(cgImage: image)
                completion(rep.representation(using: .png, properties: [:]))
            } catch {
                completion(nil)
            }
        }
    }

    static func attr<T>(_ el: AXUIElement, _ name: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success, let v else { return nil }
        return v as? T
    }
}
