import AppKit
import Foundation

/// 에이전트가 도는 앱에서 그 에이전트의 창을 찾는다. 창 제목에 작업 폴더 이름이 든 창이 하나뿐일 때만 고른다
enum HostWindow {
    static func pick(_ titles: [String], folder: String, home: String = NSHomeDirectory()) -> Int? {
        let path = (folder as NSString).standardizingPath
        // 홈 폴더나 맨 위 폴더 이름은 창 제목에 흔히 들어가서 가려낼 수 없다
        guard path != (home as NSString).standardizingPath, path != "/" else { return nil }
        let name = (path as NSString).lastPathComponent
        guard name.count >= 2 else { return nil }
        let hits = titles.indices.filter { titles[$0].contains(name) }
        return hits.count == 1 ? hits[0] : nil
    }

    /// 손쉬운 사용으로 그 창을 앱 안에서 맨 앞에 둔다. 앱을 앞으로 가져오는 일은 부르는 쪽이 한다
    @discardableResult
    static func raise(app pid: pid_t, folder: String) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement], !windows.isEmpty else { return false }
        let titles = windows.map { w -> String in
            var t: CFTypeRef?
            return AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &t) == .success ? (t as? String ?? "") : ""
        }
        guard let i = pick(titles, folder: folder) else { return false }
        AXUIElementSetAttributeValue(windows[i], kAXMainAttribute as CFString, kCFBooleanTrue)
        return AXUIElementPerformAction(windows[i], kAXRaiseAction as CFString) == .success
    }
}
