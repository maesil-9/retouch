import Foundation

/// 감사 기록과 로그에 남기기 전에 토큰처럼 보이는 문자열을 가린다.
/// 앞 네 글자만 남기고 나머지는 `…[가림]`으로 바꾼다. 12자보다 짧은 값(짧은 암호 등)은 통째로 가린다.
public enum Redactor {
    public static let marker = "…[가림]"

    public static func redact(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var s = text
        // 특정 형식부터. 이미 가린 부분은 일반 규칙이 다시 건드리지 않는다 ('…'에서 끊긴다)
        for re in wholeMatchRules { s = replace(s, re) { m, ns in mask(ns.substring(with: m.range)) } }
        if let bearer { s = replace(s, bearer) { m, ns in ns.substring(with: m.range(at: 1)) + mask(ns.substring(with: m.range(at: 2))) } }
        for re in keyValueRules {
            s = replace(s, re) { m, ns in
                let value = ns.substring(with: m.range(at: 2))
                if value.contains("…[가림") || value.isEmpty { return nil }
                return ns.substring(with: m.range(at: 1)) + mask(value) + ns.substring(with: m.range(at: 3))
            }
        }
        if let longRun {
            s = replace(s, longRun) { m, ns in maskRun(ns.substring(with: m.range)) }
        }
        return s
    }

    static func mask(_ token: String) -> String {
        let keep = token.count >= 12 ? 4 : 0
        return String(token.prefix(keep)) + marker
    }

    // MARK: - 규칙

    private static func re(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: options)
    }

    private static let wholeMatchRules: [NSRegularExpression] = [
        // OpenAI, Anthropic(sk-ant-…) 등
        re(#"(?<![A-Za-z0-9])sk-[A-Za-z0-9_\-]{16,}"#),
        // GitHub
        re(#"(?<![A-Za-z0-9])(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})"#),
        // Slack
        re(#"(?<![A-Za-z0-9])xox[abposr]-[A-Za-z0-9\-]{10,}"#),
        // AWS 접근 키 ID
        re(#"(?<![A-Za-z0-9])(?:AKIA|ASIA)[0-9A-Z]{16}(?![0-9A-Za-z])"#),
    ].compactMap { $0 }

    private static let bearer = re(#"(\bBearer\s+)([A-Za-z0-9\-._~+/]{8,}=*)"#, [.caseInsensitive])

    private static let secretKeys = #"(?:password|passwd|passphrase|secret|client[_-]?secret|token|access[_-]?token|refresh[_-]?token|auth[_-]?token|api[_-]?key|apikey|private[_-]?key)"#

    /// 열쇠=값, "열쇠": "값" 꼴. 그룹 1은 남길 앞부분, 2는 가릴 값, 3은 남길 뒷부분
    private static let keyValueRules: [NSRegularExpression] = [
        // 큰따옴표로 감싼 값 (JSON 포함, 이스케이프된 따옴표를 건너뛴다)
        re(#"((?<![A-Za-z0-9])\#(secretKeys)["']?\s*[=:]\s*")((?:[^"\\]|\\.)*)(")"#, [.caseInsensitive]),
        re(#"((?<![A-Za-z0-9])\#(secretKeys)["']?\s*[=:]\s*')([^']*)(')"#, [.caseInsensitive]),
        // 따옴표 없는 값
        re(#"((?<![A-Za-z0-9])\#(secretKeys)["']?\s*[=:]\s*)([^\s"'&,;}\]]+)()"#, [.caseInsensitive]),
    ].compactMap { $0 }

    /// 길게 이어진 16진수나 base64 글자 (경로는 maskRun이 걸러낸다)
    private static let longRun = re(#"(?<![A-Za-z0-9+/_\-])[A-Za-z0-9+/_\-]{32,}={0,2}(?![A-Za-z0-9+/_\-=])"#)

    private static let uuid = re(#"^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$"#)

    /// 긴 글자 묶음이 비밀처럼 보이면 가린다. 빗금이 여럿이면(경로, URL) 마디를 따로 보고,
    /// 비밀처럼 보이는 긴 마디가 있으면 거기서부터 끝까지 가린다
    static func maskRun(_ run: String) -> String? {
        let slashes = run.filter { $0 == "/" }.count
        if slashes >= 2 {
            let parts = run.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if let k = parts.firstIndex(where: { $0.count >= 32 && looksSecret($0) }) {
                let head = parts[..<k].joined(separator: "/")
                let tail = parts[k...].joined(separator: "/")
                return (k > 0 ? head + "/" : "") + mask(tail)
            }
            // 대문자가 드문 긴 묶음은 경로로 본다
            if upperRatio(run) < 0.2 { return nil }
        }
        return looksSecret(run) ? mask(run) : nil
    }

    private static func upperRatio(_ s: String) -> Double {
        let letters = s.filter { $0.isLetter }
        guard !letters.isEmpty else { return 0 }
        return Double(letters.filter { $0.isUppercase }.count) / Double(s.count)
    }

    static func looksSecret(_ raw: String) -> Bool {
        var body = Substring(raw)
        while body.hasSuffix("=") { body = body.dropLast() }
        guard body.count >= 32 else { return false }
        let s = String(body)
        if let uuid, uuid.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil { return false }
        var upper = 0, lower = 0, digit = 0, sep = 0, hex = 0
        for u in s.unicodeScalars {
            switch u {
            case "A"..."Z": upper += 1; if u <= "F" { hex += 1 }
            case "a"..."z": lower += 1; if u <= "f" { hex += 1 }
            case "0"..."9": digit += 1; hex += 1
            case "_", "-", "/": sep += 1
            default: break
            }
        }
        // 16진수만 (해시, 키)
        if hex == s.unicodeScalars.count { return true }
        guard digit > 0, upper + lower > 0 else { return false }
        let n = Double(max(1, s.unicodeScalars.count - sep))
        if Double(upper + digit) / n >= 0.3 { return true }
        if Double(digit) / n >= 0.2 && sep == 0 { return true }
        return false
    }

    private static func replace(_ s: String, _ re: NSRegularExpression,
                                _ transform: (NSTextCheckingResult, NSString) -> String?) -> String {
        let ns = s as NSString
        let matches = re.matches(in: s, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return s }
        var out = ""
        var last = 0
        for m in matches {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += transform(m, ns) ?? ns.substring(with: m.range)
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }
}
