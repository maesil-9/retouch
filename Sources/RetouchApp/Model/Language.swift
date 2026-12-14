import AppKit
import Foundation
import RetouchIPC

/// 화면 언어. 기본은 시스템 설정을 따르고, 고르면 Retouch 번들의 AppleLanguages에 적는다.
/// 메뉴 막대 앱, 코어, 명령줄 도구가 같은 번들(같은 설정 영역)이라 한 번에 바뀐다. 이미 떠 있는 프로세스는 다시 시작해야 읽는다.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case korean = "ko"
    case english = "en"

    var id: String { rawValue }

    private static var domain: String { Bundle.main.bundleIdentifier ?? RetouchIPC.menuAppBundleID }

    /// 이 번들에 적어 둔 언어. 없으면 시스템 설정을 따른다
    static var chosen: AppLanguage {
        let langs = UserDefaults.standard.persistentDomain(forName: domain)?["AppleLanguages"] as? [String]
        guard let first = langs?.first else { return .system }
        if first.hasPrefix("en") { return .english }
        if first.hasPrefix("ko") { return .korean }
        return .system
    }

    func save() {
        if self == .system {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([rawValue], forKey: "AppleLanguages")
        }
        UserDefaults.standard.synchronize()
    }
}

/// 다시 시작한 뒤 설정 창을 다시 열지
enum RelaunchFlag {
    static let key = "reopenSettingsAfterRelaunch"
}
