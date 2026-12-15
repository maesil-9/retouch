import AppKit
import Foundation
import RetouchIPC

/// 승인 패널에 보일 내용. 도구마다 읽기 쉬운 꼴(명령, 바뀌는 줄, 쓸 내용, 주소)로 보이고,
/// 그렇게 보이지 않은 인자는 빠짐없이 '그 밖의 인자'에 둔다. 에이전트가 준 글은 모두 Visible.reveal을 거친다.
enum ApprovalContent {
    enum Kind: Equatable {
        case bash, edit, multiEdit, write, read, notebook, web, search, mcp, other
    }

    static func kind(_ toolName: String) -> Kind {
        switch toolName {
        case "Bash", "shell", "exec_command", "run_shell_command": .bash
        case "Edit": .edit
        case "MultiEdit": .multiEdit
        case "Write", "write_file": .write
        case "Read", "read_file": .read
        case "NotebookEdit": .notebook
        case "WebFetch", "web_fetch": .web
        case "WebSearch", "google_web_search": .search
        default: toolName.hasPrefix("mcp__") ? .mcp : .other
        }
    }

    /// 머리의 아이콘과 제목
    static func headline(_ r: HookRequest) -> (symbol: String, title: String) {
        switch kind(r.toolName) {
        case .bash: ("terminal.fill", String(localized: "명령을 실행하려고 합니다"))
        case .edit, .multiEdit: ("pencil", String(localized: "파일을 고치려고 합니다"))
        case .write: ("doc.badge.plus", String(localized: "파일을 쓰려고 합니다"))
        case .read: ("doc.text.magnifyingglass", String(localized: "파일을 읽으려고 합니다"))
        case .notebook: ("doc.richtext", String(localized: "노트북을 고치려고 합니다"))
        case .web: ("globe", String(localized: "웹 페이지를 가져오려고 합니다"))
        case .search: ("magnifyingglass", String(localized: "웹을 검색하려고 합니다"))
        case .mcp: ("puzzlepiece.extension.fill", String(localized: "MCP 도구를 쓰려고 합니다"))
        case .other: ("wrench.and.screwdriver.fill", String(localized: "도구를 쓰려고 합니다"))
        }
    }

    /// 머리의 부제: 에이전트 · 작업 폴더
    static func subtitle(_ item: ApprovalQueue.Item) -> String {
        var parts = [Visible.reveal(item.agent, limit: 60)]
        if let cwd = item.request.cwd { parts.append(Visible.reveal(abbreviate(cwd), limit: 160)) }
        return parts.joined(separator: "  ·  ")
    }

    static func tone(_ item: ApprovalQueue.Item) -> PanelTone {
        if item.askedDuringAuto && item.alwaysAsk != nil { return .alert }
        return item.request.isPermissionRequest ? .permission : .allowList
    }

    // MARK: 표시 (출처와 주의)

    /// 출처와 주의할 점. 강한 것(경고)이 앞에 온다
    static func chips(_ item: ApprovalQueue.Item) -> [Chip] {
        let r = item.request
        var out: [Chip] = []
        if item.askedDuringAuto, let ask = item.alwaysAsk {
            out.append(Chip(text: String(localized: "항상 묻기 · \(ask)"), color: .systemRed, symbol: "bell.badge.fill", strong: true))
        }
        out += warnings(r)
        out.append(r.isPermissionRequest
            ? Chip(text: String(localized: "에이전트의 권한 확인"), color: .systemOrange, symbol: "hand.raised.fill")
            : Chip(text: String(localized: "허용 목록 · \(item.matched)"), color: .systemBlue, symbol: "list.bullet"))
        out.append(Chip(text: Visible.reveal(r.toolName, limit: 60), color: .systemGray, symbol: nil))
        return out
    }

    /// 인자에서 드러나는 주의할 점
    static func warnings(_ r: HookRequest) -> [Chip] {
        let input = object(r.toolInputJSON) ?? [:]
        var out: [Chip] = []
        switch kind(r.toolName) {
        case .bash:
            if input["dangerouslyDisableSandbox"] as? Bool == true {
                out.append(Chip(text: String(localized: "샌드박스 밖에서 실행"), color: .systemRed, symbol: "exclamationmark.triangle.fill", strong: true))
            }
            if input["run_in_background"] as? Bool == true {
                out.append(Chip(text: String(localized: "백그라운드로 실행"), color: .systemGray, symbol: "moon.fill"))
            }
        case .edit, .multiEdit, .write, .read, .notebook:
            let key = kind(r.toolName) == .notebook ? "notebook_path" : "file_path"
            guard let path = input[key] as? String else { break }
            if kind(r.toolName) == .write, fileExists(path, cwd: r.cwd) {
                out.append(Chip(text: String(localized: "이미 있는 파일을 덮어씀"), color: .systemOrange, symbol: "exclamationmark.triangle.fill"))
            }
            if input["replace_all"] as? Bool == true {
                out.append(Chip(text: String(localized: "모두 바꾸기"), color: .systemOrange, symbol: "arrow.triangle.2.circlepath"))
            }
            if let cwd = r.cwd, !inside(path, cwd: cwd) {
                out.append(Chip(text: String(localized: "작업 폴더 밖"), color: .systemYellow, symbol: "arrow.up.forward.square"))
            }
        default:
            break
        }
        return out
    }

    // MARK: 본문

    /// 패널 본문. 요청이 여럿이면 하나씩 줄여서 보인다
    static func body(_ items: [ApprovalQueue.Item]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        if items.count == 1, let item = items.first {
            out.append(detail(item.request, compact: false))
            return trimmed(out)
        }
        for (k, item) in items.enumerated() {
            if k > 0 { out.append(line(String(repeating: "─", count: 60), Style.rule)) }
            let r = item.request
            let head = NSMutableAttributedString(string: "\(k + 1)  ", attributes: Style.itemHead.merging([.foregroundColor: tone(item).color]) { $1 })
            head.append(line(headline(r).title, Style.itemHead))
            out.append(head)
            // 출처와 주의를 한 줄에. 경고는 빨갛게
            let meta = NSMutableAttributedString(string: subtitle(item), attributes: Style.meta)
            for c in chips(item) where c.symbol != nil {
                meta.append(NSAttributedString(string: "  ·  ", attributes: Style.meta))
                meta.append(NSAttributedString(string: c.text, attributes: c.strong
                    ? Style.meta.merging([.foregroundColor: NSColor.systemRed, .font: NSFont.systemFont(ofSize: 11.5, weight: .bold)]) { $1 }
                    : Style.meta))
            }
            meta.append(NSAttributedString(string: "\n", attributes: Style.meta))
            out.append(meta)
            out.append(detail(r, compact: true))
        }
        return trimmed(out)
    }

    /// 끝의 빈 줄을 뗀다 (카드 높이를 내용에 맞추려고)
    static func trimmed(_ s: NSMutableAttributedString) -> NSAttributedString {
        while s.length > 0, s.string.hasSuffix("\n") { s.deleteCharacters(in: NSRange(location: s.length - 1, length: 1)) }
        return s
    }

    /// 한 요청의 내용
    static func detail(_ r: HookRequest, compact: Bool) -> NSAttributedString {
        let out = NSMutableAttributedString()
        guard let input = object(r.toolInputJSON) else {
            out.append(section(String(localized: "인자 (훅이 준 그대로)")))
            out.append(line(Visible.reveal(Visible.prettyJSON(r.toolInputJSON), limit: compact ? 700 : 2400), Style.mono))
            return out
        }
        var used: Set<String> = []
        let limit = compact ? 600 : 2400
        switch kind(r.toolName) {
        case .bash:
            if let c = input["command"] as? String {
                used.insert("command")
                out.append(section(String(localized: "명령")))
                out.append(line(Visible.reveal(c, limit: limit), Style.command))
            }
            if let d = input["description"] as? String, !d.isEmpty {
                used.insert("description")
                out.append(section(String(localized: "에이전트가 붙인 설명")))
                out.append(line(Visible.reveal(d, limit: 300), Style.note))
            }
        case .edit:
            if let p = input["file_path"] as? String {
                used.insert("file_path")
                out.append(section(String(localized: "파일")))
                out.append(line(Visible.reveal(abbreviate(p), limit: 300), Style.path))
            }
            if let old = input["old_string"] as? String, let new = input["new_string"] as? String {
                used.formUnion(["old_string", "new_string"])
                out.append(section(String(localized: "바뀌는 줄")))
                out.append(diff(old, new, maxLines: compact ? 8 : 60))
            }
        case .multiEdit:
            if let p = input["file_path"] as? String {
                used.insert("file_path")
                out.append(section(String(localized: "파일")))
                out.append(line(Visible.reveal(abbreviate(p), limit: 300), Style.path))
            }
            if let edits = input["edits"] as? [[String: Any]],
               edits.allSatisfy({ $0["old_string"] is String && $0["new_string"] is String && Set($0.keys).isSubset(of: ["old_string", "new_string", "replace_all"]) }) {
                used.insert("edits")
                for (k, e) in edits.prefix(compact ? 3 : 20).enumerated() {
                    let all = e["replace_all"] as? Bool == true ? " · " + String(localized: "모두 바꾸기") : ""
                    out.append(section(String(localized: "고칠 곳 \(k + 1)/\(edits.count)") + all))
                    out.append(diff(e["old_string"] as! String, e["new_string"] as! String, maxLines: compact ? 4 : 30))
                }
                if edits.count > (compact ? 3 : 20) {
                    out.append(line(String(localized: "…고칠 곳 \(edits.count - (compact ? 3 : 20))개 더"), Style.meta))
                }
            }
        case .write:
            if let p = input["file_path"] as? String {
                used.insert("file_path")
                out.append(section(String(localized: "파일")))
                out.append(line(Visible.reveal(abbreviate(p), limit: 300), Style.path))
            }
            if let c = input["content"] as? String {
                used.insert("content")
                let lines = c.split(separator: "\n", omittingEmptySubsequences: false)
                out.append(section(String(localized: "쓸 내용 · \(lines.count)줄")))
                out.append(excerpt(lines, max: compact ? 6 : 40))
            }
        case .read:
            if let p = input["file_path"] as? String {
                used.insert("file_path")
                out.append(section(String(localized: "파일")))
                out.append(line(Visible.reveal(abbreviate(p), limit: 300), Style.path))
            }
        case .notebook:
            if let p = input["notebook_path"] as? String {
                used.insert("notebook_path")
                out.append(section(String(localized: "노트북")))
                out.append(line(Visible.reveal(abbreviate(p), limit: 300), Style.path))
            }
            if let s = input["new_source"] as? String {
                used.insert("new_source")
                out.append(section(String(localized: "새 내용")))
                out.append(excerpt(s.split(separator: "\n", omittingEmptySubsequences: false), max: compact ? 6 : 40))
            }
        case .web:
            if let u = input["url"] as? String {
                used.insert("url")
                out.append(section(String(localized: "주소")))
                out.append(url(u))
            }
            if let p = input["prompt"] as? String {
                used.insert("prompt")
                out.append(section(String(localized: "에이전트가 페이지에서 찾을 것")))
                out.append(line(Visible.reveal(p, limit: 400), Style.note))
            }
        case .search:
            if let q = input["query"] as? String {
                used.insert("query")
                out.append(section(String(localized: "검색어")))
                out.append(line(Visible.reveal(q, limit: 400), Style.command))
            }
        case .mcp:
            let parts = r.toolName.split(separator: "__", omittingEmptySubsequences: false)
            if parts.count >= 3 {
                out.append(section(String(localized: "MCP 서버와 도구")))
                out.append(line(Visible.reveal("\(parts[1]) · \(parts[2...].joined(separator: "__"))", limit: 200), Style.path))
            }
        case .other:
            break
        }
        // 참이면 위의 표시로 보이고, 거짓이면 기본값이라 따로 보이지 않는 깃발
        let flags: [String] = switch kind(r.toolName) {
        case .bash: ["dangerouslyDisableSandbox", "run_in_background"]
        case .edit: ["replace_all"]
        default: []
        }
        for flag in flags where input[flag] is Bool { used.insert(flag) }
        let rest = input.keys.filter { !used.contains($0) }.sorted()
        if !rest.isEmpty {
            out.append(section(used.isEmpty ? String(localized: "인자") : String(localized: "그 밖의 인자")))
            for key in rest {
                let v = value(input[key] as Any, limit: compact ? 300 : 1200)
                let row = NSMutableAttributedString(string: Visible.reveal(key, limit: 80) + "  ", attributes: Style.key)
                row.append(NSAttributedString(string: v, attributes: Style.mono))
                row.append(NSAttributedString(string: "\n"))
                out.append(row)
            }
        }
        if out.length == 0 { out.append(line(String(localized: "인자 없음"), Style.meta)) }
        return out
    }

    // MARK: 꾸밈

    enum Style {
        static let heading: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .bold), .foregroundColor: PanelKit.tertiary, .kern: 0.5,
            .paragraphStyle: spaced(before: 10, after: 3),
        ]
        static let itemHead: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .bold), .foregroundColor: PanelKit.text, .paragraphStyle: spaced(before: 6, after: 1),
        ]
        static let meta: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: PanelKit.secondary]
        static let rule: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 8), .foregroundColor: NSColor.white.withAlphaComponent(0.12), .paragraphStyle: spaced(before: 8, after: 2),
        ]
        static let command: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 14, weight: .semibold), .foregroundColor: PanelKit.text,
        ]
        static let path: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .medium), .foregroundColor: PanelKit.text,
        ]
        static let mono: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.white.withAlphaComponent(0.88),
        ]
        static let key: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold), .foregroundColor: PanelKit.secondary,
        ]
        static let note: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.white.withAlphaComponent(0.8)]
        static let removed: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor(calibratedRed: 1, green: 0.62, blue: 0.6, alpha: 1),
            .backgroundColor: NSColor.systemRed.withAlphaComponent(0.20),
        ]
        static let added: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor(calibratedRed: 0.6, green: 0.95, blue: 0.62, alpha: 1),
            .backgroundColor: NSColor.systemGreen.withAlphaComponent(0.20),
        ]

        static func spaced(before: CGFloat, after: CGFloat) -> NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.paragraphSpacingBefore = before
            p.paragraphSpacing = after
            return p
        }
    }

    static func section(_ s: String) -> NSAttributedString { line(s, Style.heading) }

    static func line(_ s: String, _ a: [NSAttributedString.Key: Any]) -> NSAttributedString {
        NSAttributedString(string: s + "\n", attributes: a)
    }

    /// 빠지는 줄은 −, 들어가는 줄은 +. 앞뒤가 같은 줄도 그대로 보인다 (무엇이 바뀌는지 숨기지 않게)
    static func diff(_ old: String, _ new: String, maxLines: Int) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for (text, mark, style) in [(old, "−", Style.removed), (new, "+", Style.added)] {
            let lines = Visible.reveal(text, limit: 4000).split(separator: "\n", omittingEmptySubsequences: false)
            for l in lines.prefix(maxLines) { out.append(line("\(mark) \(l)", style)) }
            if lines.count > maxLines {
                out.append(line(String(localized: "  …\(lines.count - maxLines)줄 더"), Style.meta))
            }
        }
        return out
    }

    static func excerpt(_ lines: [Substring], max: Int) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for l in lines.prefix(max) { out.append(line(Visible.reveal(String(l), limit: 400), Style.mono)) }
        if lines.count > max { out.append(line(String(localized: "…\(lines.count - max)줄 더"), Style.meta)) }
        return out
    }

    /// 호스트를 굵게. 사람이 어디로 가는지 먼저 보게
    static func url(_ u: String) -> NSAttributedString {
        let shown = Visible.reveal(u, limit: 600)
        let out = NSMutableAttributedString(string: shown + "\n", attributes: Style.path)
        if let host = URL(string: u)?.host, let r = shown.range(of: host) {
            out.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: 14, weight: .bold), .foregroundColor: NSColor.systemYellow],
                              range: NSRange(r, in: shown))
        }
        return out
    }

    static func value(_ v: Any, limit: Int) -> String {
        switch v {
        case let s as String: return Visible.reveal(s, limit: limit)
        case let b as Bool: return b ? "true" : "false"
        case let n as NSNumber: return n.stringValue
        case is NSNull: return "null"
        default:
            guard JSONSerialization.isValidJSONObject(v),
                  let d = try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys, .withoutEscapingSlashes]),
                  let s = String(data: d, encoding: .utf8) else { return String(describing: v) }
            return Visible.reveal(s, limit: limit)
        }
    }

    // MARK: 경로

    static func object(_ json: String) -> [String: Any]? {
        guard let d = json.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    /// 홈 폴더만 ~로 줄인다. 그 밖에는 준 그대로 (.. 같은 것을 감추지 않게)
    static func abbreviate(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    static func resolve(_ path: String, cwd: String?) -> URL {
        if path.hasPrefix("~/") || path == "~" {
            return URL(fileURLWithPath: FileManager.default.homeDirectoryForCurrentUser.path + path.dropFirst()).standardizedFileURL
        }
        if path.hasPrefix("/") || cwd == nil { return URL(fileURLWithPath: path).standardizedFileURL }
        return URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: cwd!, isDirectory: true)).standardizedFileURL
    }

    static func inside(_ path: String, cwd: String) -> Bool {
        let p = resolve(path, cwd: cwd).path
        let base = URL(fileURLWithPath: cwd, isDirectory: true).standardizedFileURL.path
        return p == base || p.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    static func fileExists(_ path: String, cwd: String?) -> Bool {
        FileManager.default.fileExists(atPath: resolve(path, cwd: cwd).path)
    }
}
