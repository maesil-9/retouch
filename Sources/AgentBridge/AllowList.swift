import Foundation

/// 트랙패드 ✓로 승인할 수 있는 도구 호출 목록. Claude Code 권한 규칙과 같은 꼴을 쓴다.
///
/// - `Bash(npm test:*)`: command가 "npm test"이거나 "npm test "로 시작 (끝이 `:*`일 때). 아니면 정확히 같을 때.
///   앞부분 일치는 셸 연결 기호(`;` `&` `|` `` ` `` `$(` `<` `>` 줄바꿈)가 든 명령에는 맞추지 않는다.
/// - `Edit(src/**)`, `Write(…)`, `Read(…)`, `MultiEdit(…)`, `NotebookEdit(…)`: file_path(노트북은 notebook_path)에 glob.
///   상대 경로는 cwd 기준, `/`나 `//`로 시작하면 절대 경로, `~/`는 홈. `**`는 폴더를 넘고 `*`와 `?`는 한 마디 안에서만.
///   `Edit(…)`은 MultiEdit에도 맞는다.
/// - `WebFetch(domain:example.com)`: url의 호스트가 정확히 같을 때. `domain:*.example.com`은 하위 도메인만.
/// - `mcp__server__tool`(정확히), `mcp__server__*`와 `mcp__server`(그 서버의 모든 도구).
///
/// 무엇이든 하는 도구를 통째로 넣는 패턴은 `validate`가 거절하고, 거절된 패턴은 절대 맞지 않는다.
public struct AllowList: Sendable {
    public let patterns: [String]
    private let rules: [(source: String, rule: Rule)]

    public init(patterns: [String]) {
        self.patterns = patterns
        var r: [(String, Rule)] = []
        for p in patterns {
            if case .success(let rule) = AllowList.parse(p) { r.append((p, rule)) }
        }
        self.rules = r
    }

    /// 맞는 첫 패턴(받은 그대로의 문자열). 없으면 nil
    public func match(toolName: String, toolInputJSON: String, cwd: String?) -> String? {
        // 컴퓨터 유즈 도구는 어떤 패턴으로도 승인 대상이 되지 않는다
        if toolName.lowercased().contains("computer") { return nil }
        let input = AllowList.decodeInput(toolInputJSON)
        for (source, rule) in rules where rule.matches(toolName: toolName, input: input, cwd: cwd) {
            return source
        }
        return nil
    }

    /// 쓸 수 없는 패턴이면 사람이 읽을 오류, 괜찮으면 nil
    public static func validate(_ pattern: String) -> String? {
        switch parse(pattern) {
        case .success: nil
        case .failure(let e): e.message
        }
    }

    // MARK: - 내부

    struct PatternError: Error { let message: String }

    enum Rule: Sendable {
        case bashExact(String)
        case bashPrefix(String)
        case path(tools: Set<String>, inputKey: String, glob: PathGlob)
        case domain(String, subdomainsOnly: Bool)
        case tool(String)
        case mcpServer(prefix: String)

        func matches(toolName: String, input: [String: Any]?, cwd: String?) -> Bool {
            switch self {
            case .tool(let name):
                return toolName == name
            case .mcpServer(let prefix):
                return toolName.hasPrefix(prefix) && toolName.count > prefix.count
            case .bashExact(let cmd):
                guard toolName == "Bash", let c = input?["command"] as? String else { return false }
                return c.trimmingCharacters(in: .whitespacesAndNewlines) == cmd
            case .bashPrefix(let prefix):
                guard toolName == "Bash", let raw = input?["command"] as? String else { return false }
                let c = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !AllowList.hasShellControl(c) else { return false }
                return c == prefix || c.hasPrefix(prefix + " ") || c.hasPrefix(prefix + "\t")
            case .path(let tools, let key, let glob):
                guard tools.contains(toolName), let p = input?[key] as? String else { return false }
                return glob.matches(path: p, cwd: cwd)
            case .domain(let domain, let subOnly):
                guard toolName == "WebFetch", let s = input?["url"] as? String,
                      let comps = URLComponents(string: s), let scheme = comps.scheme?.lowercased(),
                      scheme == "http" || scheme == "https",
                      var host = comps.host?.lowercased(), !host.isEmpty else { return false }
                if host.hasSuffix(".") { host.removeLast() }
                return subOnly ? host.hasSuffix("." + domain) : host == domain
            }
        }
    }

    static func decodeInput(_ json: String) -> [String: Any]? {
        guard let d = json.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    static func hasShellControl(_ s: String) -> Bool {
        if s.contains("$(") { return true }
        return s.contains { ";&|`<>\n\r".contains($0) }
    }

    /// 한 단어로 적으면 Bash 전체와 다를 바 없는 명령 (셸, 인터프리터, 다른 명령을 실행하는 명령)
    static let wrapperCommands: Set<String> = [
        "sh", "bash", "zsh", "dash", "fish", "ksh", "csh", "tcsh", "env", "sudo", "su", "doas", "eval", "exec", "xargs",
        "nohup", "time", "command", "builtin", "nice", "timeout", "osascript", "python", "python3", "perl", "ruby",
        "node", "deno", "bun", "php", "lua", "npx", "bunx", "pnpx", "uvx", "pipx", "open", "find", "watch",
    ]

    static let pathTools: [String: (tools: Set<String>, key: String)] = [
        "Edit": (["Edit", "MultiEdit"], "file_path"),
        "MultiEdit": (["MultiEdit"], "file_path"),
        "Write": (["Write"], "file_path"),
        "Read": (["Read"], "file_path"),
        "NotebookEdit": (["NotebookEdit"], "notebook_path"),
    ]

    static func parse(_ raw: String) -> Result<Rule, PatternError> {
        func fail(_ m: String) -> Result<Rule, PatternError> { .failure(PatternError(message: m)) }
        let p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.isEmpty { return fail(String(localized: "빈 패턴입니다")) }
        if p.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format }) {
            return fail(String(localized: "패턴에 제어 문자나 보이지 않는 문자가 있습니다"))
        }
        if p.allSatisfy({ $0 == "*" }) { return fail(String(localized: "모든 도구를 허용하는 패턴(*)은 쓸 수 없습니다")) }

        let name: String
        var spec: String?
        if let open = p.firstIndex(of: "(") {
            guard p.hasSuffix(")"), p.index(before: p.endIndex) > open else { return fail(String(localized: "괄호가 닫히지 않았습니다: \(p)")) }
            name = String(p[..<open])
            spec = String(p[p.index(after: open)..<p.index(before: p.endIndex)])
        } else {
            guard !p.contains(")") else { return fail(String(localized: "괄호 짝이 맞지 않습니다: \(p)")) }
            name = p
        }
        let nameChars = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-.*")
        guard !name.isEmpty, name.allSatisfy({ nameChars.contains($0) }) else {
            return fail(String(localized: "도구 이름이 올바르지 않습니다: \(name.isEmpty ? p : name)"))
        }
        if name.lowercased().contains("computer") {
            return fail(String(localized: "컴퓨터 유즈 도구(\(name))는 제스처 승인 목록에 넣을 수 없습니다"))
        }

        // MCP 도구
        if name == "mcp" || name.hasPrefix("mcp_") {
            guard spec == nil else { return fail(String(localized: "MCP 도구 패턴에는 괄호를 쓰지 않습니다: \(p)")) }
            guard name.hasPrefix("mcp__") else {
                if name.contains("*") { return fail(String(localized: "모든 MCP 서버를 허용하는 패턴(mcp__*)은 쓸 수 없습니다")) }
                return fail(String(localized: "MCP 도구 이름은 mcp__서버__도구 꼴이어야 합니다: \(name)"))
            }
            let rest = String(name.dropFirst(5))
            let server: String
            let tool: String?
            if let r = rest.range(of: "__") {
                server = String(rest[..<r.lowerBound])
                tool = String(rest[r.upperBound...])
            } else {
                server = rest
                tool = nil
            }
            if server.isEmpty || server.contains("*") { return fail(String(localized: "모든 MCP 서버를 허용하는 패턴(mcp__*)은 쓸 수 없습니다")) }
            switch tool {
            case nil, "*": return .success(.mcpServer(prefix: "mcp__\(server)__"))
            case "": return fail(String(localized: "MCP 도구 이름이 비어 있습니다: \(name)"))
            case let t?:
                guard !t.contains("*") else { return fail(String(localized: "MCP 도구 이름에는 끝의 __*만 쓸 수 있습니다: \(name)")) }
                return .success(.tool(name))
            }
        }

        if name.contains("*") { return fail(String(localized: "도구 이름에 *를 쓸 수 없습니다: \(name)")) }

        if name == "Bash" {
            let whole = String(localized: "Bash 전체를 허용할 수는 없습니다. Bash(npm test:*)처럼 명령을 적으세요")
            guard let rawSpec = spec else { return fail(whole) }
            let s = rawSpec.trimmingCharacters(in: .whitespaces)
            if s.hasSuffix(":*") {
                let prefix = String(s.dropLast(2)).trimmingCharacters(in: .whitespaces)
                guard !prefix.isEmpty, prefix != "*" else { return fail(whole) }
                guard !prefix.contains("*") else { return fail(String(localized: "Bash 패턴에서 *는 끝의 :*로만 쓸 수 있습니다: \(p)")) }
                guard !hasShellControl(prefix) else { return fail(String(localized: "앞부분 일치 패턴에는 셸 연결 기호(; & | ` $( < >)를 쓸 수 없습니다: \(p)")) }
                // "python3:*", "bash -c:*", "env FOO=1:*"처럼 셸이나 인터프리터 뒤에 옵션만 있으면 Bash 전체와 같다
                let words = prefix.split(whereSeparator: { $0 == " " || $0 == "\t" })
                if let w = words.first, let last = words.last,
                   wrapperCommands.contains(String(w.split(separator: "/").last ?? w)),
                   words.count == 1 || last.hasPrefix("-") || last.contains("=") {
                    return fail(String(localized: "\(prefix)로 시작하는 모든 명령은 Bash 전체와 같아서 허용할 수 없습니다. 더 구체적인 명령을 적으세요"))
                }
                return .success(.bashPrefix(prefix))
            }
            guard !s.isEmpty, !s.allSatisfy({ $0 == "*" || $0 == ":" }) else { return fail(whole) }
            guard !s.contains("*") else { return fail(String(localized: "Bash 패턴에서 *는 끝의 :*로만 쓸 수 있습니다: \(p)")) }
            return .success(.bashExact(s))
        }

        if let pt = pathTools[name] {
            guard let s = spec?.trimmingCharacters(in: .whitespaces), !s.isEmpty else {
                return fail(String(localized: "\(name) 전체를 허용할 수는 없습니다. \(name)(src/**)처럼 경로를 적으세요"))
            }
            switch PathGlob.parse(s) {
            case .success(let g): return .success(.path(tools: pt.tools, inputKey: pt.key, glob: g))
            case .failure(let e): return fail("\(name)(\(s)): \(e.message)")
            }
        }

        if name == "WebFetch" {
            let usage = String(localized: "WebFetch(domain:example.com) 꼴로 도메인을 적으세요")
            guard let s = spec?.trimmingCharacters(in: .whitespaces), s.hasPrefix("domain:") else { return fail(usage) }
            var d = String(s.dropFirst("domain:".count)).trimmingCharacters(in: .whitespaces).lowercased()
            var subOnly = false
            if d.hasPrefix("*.") { subOnly = true; d.removeFirst(2) }
            if d.hasSuffix(".") { d.removeLast() }
            let hostChars = Set("abcdefghijklmnopqrstuvwxyz0123456789.-")
            guard !d.isEmpty, d.allSatisfy({ hostChars.contains($0) }), !d.hasPrefix("."), !d.contains("..") else {
                return fail(String(localized: "도메인이 올바르지 않습니다: \(p)"))
            }
            guard d.contains(".") || d == "localhost" else { return fail(String(localized: "최상위 도메인 전체는 허용할 수 없습니다: \(p)")) }
            return .success(.domain(d, subdomainsOnly: subOnly))
        }

        if spec != nil { return fail(String(localized: "\(name) 도구에는 인자 패턴을 쓸 수 없습니다. 도구 이름만 적으세요")) }
        return .success(.tool(name))
    }
}

/// 파일 경로 glob. 앞부분(cwd, 홈, 루트)은 글자 그대로, 패턴 부분은 마디 단위로 맞춘다
struct PathGlob: Sendable, Equatable {
    enum Anchor: Sendable, Equatable { case root, home, cwd }
    enum Segment: Sendable, Equatable {
        case literal(String)
        case wildcard(String)
        case globstar
    }

    let anchor: Anchor
    let segments: [Segment]

    static func parse(_ s: String) -> Result<PathGlob, AllowList.PatternError> {
        func fail(_ m: String) -> Result<PathGlob, AllowList.PatternError> { .failure(.init(message: m)) }
        var anchor = Anchor.cwd
        var rest = Substring(s)
        if rest.hasPrefix("/") {
            anchor = .root
            while rest.hasPrefix("/") { rest = rest.dropFirst() }
        } else if rest == "~" || rest.hasPrefix("~/") {
            anchor = .home
            rest = rest.dropFirst()
        } else if rest.hasPrefix("~") {
            return fail(String(localized: "다른 사용자의 홈(~이름)은 쓸 수 없습니다"))
        }
        var segs: [Segment] = []
        for part in rest.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { return fail(String(localized: "..는 쓸 수 없습니다")) }
            if part == "**" {
                if segs.last != .globstar { segs.append(.globstar) }
            } else if part.contains("**") {
                return fail(String(localized: "**는 한 마디 전체로만 쓸 수 있습니다"))
            } else if part.contains("*") || part.contains("?") {
                segs.append(.wildcard(String(part)))
            } else {
                segs.append(.literal(String(part)))
            }
        }
        if segs.isEmpty { return fail(String(localized: "경로가 비어 있습니다")) }
        if anchor != .cwd {
            guard case .literal = segs[0] else {
                return fail(anchor == .home ? String(localized: "홈 폴더 전체는 허용할 수 없습니다. 첫 폴더를 적으세요")
                    : String(localized: "디스크 전체는 허용할 수 없습니다. 첫 폴더를 적으세요"))
            }
        }
        return .success(PathGlob(anchor: anchor, segments: segs))
    }

    func matches(path: String, cwd: String?, home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> Bool {
        guard !path.isEmpty, !path.contains("\0") else { return false }
        let base: [String]
        switch anchor {
        case .root: base = []
        case .home: base = PathGlob.normalize(home)
        case .cwd:
            guard let cwd, cwd.hasPrefix("/") else { return false }
            base = PathGlob.normalize(cwd)
        }
        var full = path
        if full == "~" || full.hasPrefix("~/") {
            full = home + full.dropFirst()
        } else if !full.hasPrefix("/") {
            guard let cwd, cwd.hasPrefix("/") else { return false }
            full = cwd + "/" + full
        }
        let target = PathGlob.normalize(full)
        let pattern = base.map(Segment.literal) + segments
        return PathGlob.match(pattern[...], target[...])
    }

    /// .와 ..를 글자 그대로 정리한다 (src/../../etc 같은 탈출을 막는다)
    static func normalize(_ path: String) -> [String] {
        var out: [String] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { if !out.isEmpty { out.removeLast() }; continue }
            out.append(String(part))
        }
        return out
    }

    static func match(_ p: ArraySlice<Segment>, _ t: ArraySlice<String>) -> Bool {
        guard let first = p.first else { return t.isEmpty }
        if first == .globstar {
            var rest = t
            while true {
                if match(p.dropFirst(), rest) { return true }
                guard !rest.isEmpty else { return false }
                rest = rest.dropFirst()
            }
        }
        guard let seg = t.first else { return false }
        switch first {
        case .literal(let l): guard l == seg else { return false }
        case .wildcard(let w): guard wildcard(Array(w), Array(seg)) else { return false }
        case .globstar: return false
        }
        return match(p.dropFirst(), t.dropFirst())
    }

    /// 한 마디 안의 * 와 ? 맞추기
    static func wildcard(_ p: [Character], _ s: [Character]) -> Bool {
        var pi = 0, si = 0
        var star = -1, mark = 0
        while si < s.count {
            if pi < p.count, p[pi] == "?" || p[pi] == s[si] {
                pi += 1; si += 1
            } else if pi < p.count, p[pi] == "*" {
                star = pi; mark = si; pi += 1
            } else if star >= 0 {
                pi = star + 1; mark += 1; si = mark
            } else {
                return false
            }
        }
        while pi < p.count, p[pi] == "*" { pi += 1 }
        return pi == p.count
    }
}
