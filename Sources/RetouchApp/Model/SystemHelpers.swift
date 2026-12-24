import AppKit
import ApplicationServices
import Foundation
import UniformTypeIdentifiers

/// 손쉬운 사용 권한. 앱과 코어는 권한 항목 하나를 함께 쓰므로 앱에서 확인하면 코어의 상태도 안다.
enum AXHelper {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// 시스템의 권한 요청 창을 띄운다
    static func prompt() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }
}

/// 시스템 설정의 특정 화면 열기
enum SystemLinks {
    static func open(_ s: String) {
        if let u = URL(string: s) { NSWorkspace.shared.open(u) }
    }

    static func accessibility() { open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") }
    static func trackpad() { open("x-apple.systempreferences:com.apple.Trackpad-Settings.extension") }
    static func mouse() { open("x-apple.systempreferences:com.apple.Mouse-Settings.extension") }

    static func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// 번들 id로 앱 이름과 아이콘 찾기 (찾지 못하면 번들 id 그대로)
@MainActor
enum AppInfo {
    private static var names: [String: String] = [:]
    private static var icons: [String: NSImage] = [:]
    private static var urls: [String: URL?] = [:]

    static func url(_ bundleID: String) -> URL? {
        if let u = urls[bundleID] { return u }
        let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        urls[bundleID] = u
        return u
    }

    static func name(_ bundleID: String) -> String {
        if let n = names[bundleID] { return n }
        var n = bundleID
        if let u = url(bundleID) {
            n = FileManager.default.displayName(atPath: u.path)
            if n.hasSuffix(".app") { n = String(n.dropLast(4)) }
        }
        names[bundleID] = n
        return n
    }

    static func icon(_ bundleID: String) -> NSImage? {
        if let i = icons[bundleID] { return i }
        guard let u = url(bundleID) else { return nil }
        let i = NSWorkspace.shared.icon(forFile: u.path)
        icons[bundleID] = i
        return i
    }

    static func isResolvable(_ bundleID: String) -> Bool { url(bundleID) != nil }

    /// 지금 떠 있는 일반 앱 (메뉴에서 고르기 쉽게)
    static var runningApps: [(bundleID: String, name: String)] {
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> (String, String)? in
                guard let b = app.bundleIdentifier, b != Bundle.main.bundleIdentifier, seen.insert(b).inserted else { return nil }
                return (b, app.localizedName ?? b)
            }
            .sorted { $0.1.localizedCompare($1.1) == .orderedAscending }
    }
}

/// .app을 골라 번들 id를 읽는다
@MainActor
enum AppPicker {
    static func pickBundleIDs(multiple: Bool = true) -> [String] {
        let p = NSOpenPanel()
        p.title = String(localized: "앱 고르기")
        p.prompt = String(localized: "추가")
        p.allowedContentTypes = [.application]
        p.allowsMultipleSelection = multiple
        p.canChooseDirectories = false
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        NSApp.activate()
        guard p.runModal() == .OK else { return [] }
        return p.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
    }

    static func pickAppPath() -> String? {
        let p = NSOpenPanel()
        p.title = String(localized: "실행할 앱 고르기")
        p.allowedContentTypes = [.application]
        p.allowsMultipleSelection = false
        p.canChooseDirectories = false
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        NSApp.activate()
        guard p.runModal() == .OK, let u = p.urls.first else { return nil }
        return Bundle(url: u)?.bundleIdentifier ?? u.path
    }
}

/// 원본 jitouch가 함께 돌면 제스처가 두 번 실행된다
enum JitouchDetector {
    static var candidatePaths: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "\(home)/Library/PreferencePanes/Jitouch.prefPane",
            "/Library/PreferencePanes/Jitouch.prefPane",
            "\(home)/Library/LaunchAgents/com.jitouch.Jitouch.plist",
        ]
    }

    static var installedPaths: [String] {
        candidatePaths.filter { FileManager.default.fileExists(atPath: $0) }
    }

    static var isRunning: Bool {
        // 원본 jitouch만 본다. 이 저장소의 실험 앱(local.jitouch.*)은 빼고
        NSWorkspace.shared.runningApplications.contains {
            let id = ($0.bundleIdentifier ?? "").lowercased()
            guard !id.hasPrefix("local.") else { return false }
            return id.contains("jitouch") || ($0.localizedName ?? "").lowercased() == "jitouch"
        }
    }

    static var launchAgentPath: String? {
        installedPaths.first { $0.hasSuffix(".plist") }
    }
}

/// 날짜와 시간 표기. 앱 화면과 같은 언어로 쓴다
enum Fmt {
    static let locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "ko")

    static func relative(_ d: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = locale
        f.unitsStyle = .short
        return f.localizedString(for: d, relativeTo: Date())
    }

    static func time(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.setLocalizedDateFormatFromTemplate(Calendar.current.isDateInToday(d) ? "jmm" : "MMMdjmm")
        return f.string(from: d)
    }

    static func seconds(_ s: Double) -> String { String(localized: "\(Int(s.rounded()))초") }

    /// 분을 '30분', '2시간', '1시간 30분', '7일'처럼
    static func duration(minutes: Int) -> String {
        if minutes < 60 { return String(localized: "\(minutes)분") }
        if minutes % 1440 == 0 { return String(localized: "\(minutes / 1440)일") }
        if minutes % 60 == 0 { return String(localized: "\(minutes / 60)시간") }
        return String(localized: "\(minutes / 60)시간 \(minutes % 60)분")
    }
}
