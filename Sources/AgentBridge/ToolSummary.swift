import Foundation

/// 도구 호출을 사람이 읽을 한 줄로 줄인다 (멈춤 화면의 '에이전트가 한 일', 승인 패널의 묶음 승인).
/// 토큰처럼 보이는 값은 가리고, 줄바꿈과 보이지 않는 서식 문자는 지운다.
public enum ToolSummary {
    public static func summarize(toolName: String, inputJSON: String, limit: Int = 90) -> String {
        guard let subject = subject(toolName: toolName, inputJSON: inputJSON), !subject.isEmpty else { return clean(toolName, limit: limit) }
        return clean("\(toolName): \(subject)", limit: limit)
    }

    /// 같은 요청인지 가리는 열쇠와 사람에게 보일 이름. 셸 명령은 명령 전체, 파일 도구는 파일, WebFetch는 호스트,
    /// 그 밖의 도구는 입력 전체가 같아야 같은 요청이다. 작업 폴더가 다르면 다른 요청이다
    public static func grantKey(toolName: String, inputJSON: String, cwd: String?) -> (key: String, what: String) {
        let input = decode(inputJSON)
        var part: String
        var what: String
        switch toolName {
        case "Bash":
            part = ((input?["command"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            what = "\(toolName): \(part)"
        case "Edit", "MultiEdit", "Write", "Read":
            part = (input?["file_path"] as? String) ?? ""
            what = "\(toolName): \(abbreviate(part))"
        case "NotebookEdit":
            part = (input?["notebook_path"] as? String) ?? ""
            what = "\(toolName): \(abbreviate(part))"
        case "WebFetch":
            part = (input?["url"] as? String).flatMap { URLComponents(string: $0)?.host?.lowercased() } ?? ""
            what = "\(toolName): \(part)"
        default:
            part = canonical(inputJSON)
            what = summarize(toolName: toolName, inputJSON: inputJSON)
        }
        return (toolName + "\u{1F}" + (cwd ?? "") + "\u{1F}" + part, clean(what, limit: 120))
    }

    // MARK: - 내부

    static func subject(toolName: String, inputJSON: String) -> String? {
        guard let input = decode(inputJSON) else { return nil }
        func s(_ k: String) -> String? { (input[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        switch toolName {
        case "Bash":
            guard let c = s("command") else { return nil }
            let lines = c.split(separator: "\n", omittingEmptySubsequences: true)
            return lines.count > 1 ? lines[0] + " …" : c
        case "Edit", "MultiEdit", "Write", "Read": return s("file_path").map(abbreviate)
        case "NotebookEdit": return s("notebook_path").map(abbreviate)
        case "WebFetch": return s("url")
        case "WebSearch": return s("query")
        case "Grep", "Glob": return s("pattern")
        case "Task", "Agent": return s("description")
        default:
            for k in ["command", "file_path", "path", "url", "query", "description", "name"] { if let v = s(k) { return v } }
            return input.keys.sorted().lazy.compactMap { input[$0] as? String }.first { !$0.isEmpty }
        }
    }

    static func decode(_ json: String) -> [String: Any]? {
        guard let d = json.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    static func canonical(_ json: String) -> String {
        guard let d = json.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]),
              let c = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .fragmentsAllowed]) else { return json }
        return String(decoding: c, as: UTF8.self)
    }

    static func abbreviate(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    static func clean(_ s: String, limit: Int) -> String {
        let t = MCPServer.sanitizeStep(Redactor.redact(s))
        return t.count > limit ? String(t.prefix(limit - 1)) + "…" : t
    }
}
