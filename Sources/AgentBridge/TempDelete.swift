import Foundation

/// 항상 묻기에서 임시 폴더 안만 지우는 명령(rm, rmdir, unlink)을 가려낸다.
///
/// 명령을 셸처럼 끝까지 읽을 수 있고, 명령 안에 그 이름이 나오는 자리가 모두 그 명령의 실행이며, 실행마다 지울 대상이
/// 모두 임시 폴더(/tmp, /var/tmp, 사용자 임시 폴더) 안일 때만 참이다. 임시 폴더 자체와 그 바로 아래 전체(/tmp/*)는 넣지 않는다.
/// 지울 대상이 든 폴더는 지금 있어야 하고, 심볼릭 링크를 따라간 실제 위치로 본다. 임시 폴더 안에 붙인 볼륨(디스크 이미지 등)에
/// 걸치면 거짓이다. 같은 명령에서 링크를 만들거나 다른 곳의 파일을 옮겨 오는 명령(ln, mv, rsync, ditto)이 있으면 거짓이다.
/// 변수나 명령 치환이 든 대상, 다른 명령을 거친 실행(sudo rm, xargs rm), 따옴표 안의 이름, 반복문, 알 수 없는 작업 폴더처럼
/// 조금이라도 모르면 거짓이다
enum TempDelete {
    static let commands: Set<String> = ["rm", "rmdir", "unlink"]
    /// 같은 명령에 있으면 따지지 않는 명령: 링크를 만들거나(지금 따라가 볼 수 없다) 프로젝트의 파일을 임시 폴더로 옮겨 온다
    static let movers = ["ln", "mv", "rsync", "ditto"]

    /// 임시 폴더들과, 그 안에 붙은 볼륨을 볼 마운트 지점들
    struct Places {
        var roots: [[String]]
        var mounts: [[String]]
        static var current: Places { Places(roots: defaultRoots, mounts: mountPoints()) }
    }

    /// 임시 폴더들. /tmp와 /private/tmp처럼 같은 곳의 두 이름을 모두 둔다
    static let defaultRoots: [[String]] = {
        let home = segments(FileManager.default.homeDirectoryForCurrentUser.path)
        var paths = ["/tmp", "/private/tmp", "/var/tmp", "/private/var/tmp", NSTemporaryDirectory()]
        if let r = realPath(NSTemporaryDirectory()) { paths.append(r) }
        var out: [[String]] = []
        for p in paths {
            let s = segments(p)
            for v in [s, s.first == "private" ? Array(s.dropFirst()) : ["private"] + s]
            where !v.isEmpty && !home.starts(with: v) && !out.contains(v) {
                out.append(v)
            }
        }
        return out
    }()

    /// command 안의 name(rm 등)이 모두 임시 폴더 안만 지우는가. cwd는 명령이 도는 작업 폴더
    static func onlyTemp(_ command: String, name: String, cwd: String?, places: Places? = nil) -> Bool {
        guard commands.contains(name), command.unicodeScalars.count <= 20_000, plainText(command) else { return false }
        let mentioned = AllowList.mentionCount(command, name)
        // 같은 명령에서 만든 링크는 미리 따라가 볼 수 없고 (ln -s ~ x && rm -rf x/), 옮겨 온 것은 임시 파일이 아니다 (mv build /tmp/x && rm -rf /tmp/x)
        guard mentioned > 0, !movers.contains(where: { AllowList.mentions(command, $0) }) else { return false }
        var parser = ShellParser(command)
        guard let items = parser.parse() else { return false }
        let start = cwd.flatMap { $0.hasPrefix("/") && !segments($0).contains("..") ? normalize($0) : nil }
        return deletions(items, cwd: start, name: name, places: places ?? .current) == mentioned
    }

    /// 셸과 이 파서가 다르게 읽을 수 있는 글자가 없는가: 탭과 줄바꿈(\n) 밖의 제어 문자, 보이지 않는 문자,
    /// 앞 글자에 붙는 결합 문자, 줄·문단 구분자
    static func plainText(_ s: String) -> Bool {
        s.unicodeScalars.allSatisfy { u in
            if u == "\t" || u == "\n" { return true }
            let p = u.properties
            switch p.generalCategory {
            case .control, .format, .nonspacingMark, .spacingMark, .enclosingMark, .lineSeparator, .paragraphSeparator,
                 .surrogate, .privateUse, .unassigned:
                return false
            default:
                return !p.isGraphemeExtend && !p.isEmojiModifier
            }
        }
    }

    // MARK: - 명령 따라가기

    /// 명령 앞에 와도 실행할 명령을 바꾸지 않는 셸 예약어
    static let reserved: Set<String> = ["!", "{", "then", "else", "elif", "if", "time"]
    /// 만나면 따라가기를 그만두는 명령: 반복문, 함수 정의, 트랩 (cd나 rm이 몇 번, 어디서 도는지 모른다)
    static let unknowable: Set<String> = ["for", "while", "until", "select", "do", "case", "function", "coproc", "trap"]

    /// 임시 폴더 안만 지우는 실행의 수. 하나라도 그 밖이나 알 수 없는 곳을 지우면 nil
    static func deletions(_ items: [ShellParser.Item], cwd start: [String]?, name: String, places: Places) -> Int? {
        var cwd = start
        // cd로 옮겨 왔다. && 밖으로 나가면 cd가 실패했을 수도 있으므로 작업 폴더를 모른다
        var moved = false
        var count = 0
        for (k, item) in items.enumerated() {
            if moved, item.before == .or || item.before == .seq || item.before == .background {
                cwd = nil
                moved = false
            }
            switch item.node {
            case .group(let inner):
                // 괄호 안(서브셸)의 cd는 밖에 닿지 않는다
                guard let n = deletions(inner, cwd: cwd, name: name, places: places) else { return nil }
                count += n
            case .simple(let words, let subs):
                for s in subs {
                    guard let n = deletions(s, cwd: cwd, name: name, places: places) else { return nil }
                    count += n
                }
                var rest = words[...]
                var negated = false
                // 변수 대입(x=$(…) 포함)은 값과 상관없이 명령이 아니다. PATH를 바꾸면 rm이 다른 프로그램일 수 있다
                while let w = rest.first, (!w.dynamic && reserved.contains(w.text)) || isAssignment(w) {
                    if w.text == "!" { negated = true }
                    if isAssignment(w), w.text.hasPrefix("PATH=") { return nil }
                    rest = rest.dropFirst()
                }
                guard let cmd = rest.first else { continue }
                // 값을 모르는 명령 이름은 무엇이든 될 수 있다 ({rm,-rf,x}, $'\x72m', $RM)
                guard !cmd.dynamic, !unknowable.contains(cmd.text) else { return nil }
                let args = Array(rest.dropFirst())
                let next = k + 1 < items.count ? items[k + 1].before : .seq
                let isDelete = cmd.text == name || cmd.text == "/bin/\(name)" || cmd.text == "/usr/bin/\(name)"
                if isDelete {
                    // 따옴표나 \로 쓴 이름은 언급 수에 잡히지 않으므로 세지 않고 그만둔다
                    guard cmd.plain, deletesOnlyTemp(args, cwd: cwd, name: name, places: places) else { return nil }
                    count += 1
                    continue
                }
                switch cmd.text {
                case "cd":
                    // ||나 파이프 안의 cd, 뒤로 돌린 cd, !로 뒤집은 cd는 실패해도 뒤가 돌 수 있다
                    let sure = !negated && item.before != .or && item.before != .pipe && next != .pipe && next != .background
                    cwd = sure ? cdTarget(args, from: cwd) : nil
                    moved = true
                case "pushd", "popd", "chdir", "builtin", "command", "source", ".", "eval", "exec":
                    cwd = nil
                    moved = false
                default:
                    break
                }
            }
        }
        return count
    }

    /// NAME=… 꼴의 변수 대입. = 앞이 따옴표나 확장 없이 적혀 있어야 셸도 대입으로 본다 (rm$X=1은 대입이 아니다)
    static func isAssignment(_ w: ShellParser.Word) -> Bool {
        let s = w.text.unicodeScalars
        guard let eq = s.firstIndex(of: "="), eq != s.startIndex else { return false }
        if let at = w.unplainAt, at <= s.distance(from: s.startIndex, to: eq) { return false }
        let name = String(s[..<eq])
        return name.first.map { $0 == "_" || ($0.isASCII && $0.isLetter) } == true
            && name.allSatisfy { $0 == "_" || ($0.isASCII && ($0.isLetter || $0.isNumber)) }
    }

    /// cd가 옮겨 갈 곳. 모르면 nil. ./나 ../로 시작하지 않는 상대 경로는 CDPATH를 탈 수 있어 모르는 것으로 본다.
    /// ..가 들면 링크를 따라가는 cd(-P, set -P, zsh chase_links)와 글자대로 정리한 곳이 같을 때만 안다
    static func cdTarget(_ args: [ShellParser.Word], from cwd: [String]?) -> [String]? {
        var a = args[...]
        while let w = a.first, !w.dynamic, w.text == "-P" || w.text == "-L" { a = a.dropFirst() }
        if let w = a.first, !w.dynamic, w.text == "--" { a = a.dropFirst() }
        guard a.count == 1, let w = a.first, !w.dynamic, !w.glob, !w.text.isEmpty else { return nil }
        let t = w.text
        let joined: String
        if t.hasPrefix("/") {
            joined = t
        } else {
            guard let cwd, t == "." || t == ".." || t.hasPrefix("./") || t.hasPrefix("../") else { return nil }
            joined = "/" + cwd.joined(separator: "/") + "/" + t
        }
        let lexical = normalize(joined)
        if segments(t).contains("..") {
            guard let physical = realPath(joined), physical == realPath("/" + lexical.joined(separator: "/")) else { return nil }
        }
        return lexical
    }

    /// 지울 대상이 하나 이상이고 모두 임시 폴더 안인가. 옵션은 첫 대상 앞에서만 옵션으로 본다 (macOS rm처럼)
    static func deletesOnlyTemp(_ args: [ShellParser.Word], cwd: [String]?, name: String, places: Places) -> Bool {
        var targets = 0
        var options = true
        for w in args {
            if w.dynamic { return false }
            if options, w.text == "--" { options = false; continue }
            if options, w.text.count > 1, w.text.hasPrefix("-") {
                // rmdir -p는 위 폴더로 올라가며 지운다
                if name == "rmdir", w.text == "--parents" || (!w.text.hasPrefix("--") && w.text.contains("p")) { return false }
                continue
            }
            options = false
            guard inTemp(w, cwd: cwd, places: places) else { return false }
            targets += 1
        }
        return targets > 0
    }

    static func inTemp(_ w: ShellParser.Word, cwd: [String]?, places: Places) -> Bool {
        let t = w.text
        // ~는 홈, =cmd는 zsh에서 명령의 경로로 펼쳐진다
        guard !t.isEmpty, !t.hasPrefix("~"), !t.hasPrefix("="), !t.contains("\0") else { return false }
        var parts: [String]
        if t.hasPrefix("/") {
            parts = segments(t)
        } else {
            guard let cwd else { return false }
            parts = cwd + segments(t)
        }
        parts.removeAll { $0 == "." }
        guard !parts.isEmpty, !parts.contains("..") else { return false }
        // 끝이 /나 /.이면 링크를 따라간 그 안을 지우고, 아니면 링크 자체를 지운다
        let followLast = t.hasSuffix("/") || t.hasSuffix("/.") || t == "."
        // 와일드카드는 마지막 마디에만. 끝이 /인 와일드카드(*/)는 폴더를 가리키는 링크를 따라간다
        let globAt = w.glob ? parts.firstIndex { $0.contains { "*?[^".contains($0) } } : nil
        if let g = globAt, g != parts.count - 1 || followLast { return false }
        // 지울 대상이 든 폴더(끝이 /이면 대상 자체)가 지금 있어야 실제 위치를 안다
        let dir = followLast ? parts : Array(parts.dropLast())
        guard let realDir = realPath("/" + dir.joined(separator: "/")).map(segments) else { return false }
        let real = followLast ? realDir : realDir + [parts[parts.count - 1]]
        let extra = globAt == nil ? 0 : 1
        guard places.roots.contains(where: { r in real.starts(with: r) && real.count > r.count + extra }) else { return false }
        // 임시 폴더 안에 붙은 볼륨을 지우거나 그 안을 지우면 임시 파일이 아니다 (rm -r는 볼륨 경계를 넘는다)
        let anchor = globAt == nil ? real : realDir
        return !places.mounts.contains { m in
            places.roots.contains { r in m.starts(with: r) && m.count > r.count } && (m.starts(with: anchor) || anchor.starts(with: m))
        }
    }

    /// 붙어 있는 볼륨들의 마운트 지점 (실제 경로)
    static func mountPoints() -> [[String]] {
        let n = getfsstat(nil, 0, MNT_NOWAIT)
        guard n > 0 else { return [] }
        let empty: statfs = .init()
        var list: [statfs] = Array(repeating: empty, count: Int(n) + 8)
        let got = list.withUnsafeMutableBufferPointer {
            getfsstat($0.baseAddress, Int32($0.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        }
        guard got > 0 else { return [] }
        return list.prefix(Int(got)).map { fs in
            let path = withUnsafeBytes(of: fs.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return segments(realPath(path) ?? path)
        }
    }

    // MARK: - 경로

    static func segments(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    /// .와 ..를 글자 그대로 정리한다 (cd의 기본 동작과 같다)
    static func normalize(_ path: String) -> [String] {
        var out: [String] = []
        for part in segments(path) {
            if part == "." { continue }
            if part == ".." { if !out.isEmpty { out.removeLast() }; continue }
            out.append(part)
        }
        return out
    }

    /// 심볼릭 링크를 모두 따라간 실제 경로. 없거나 읽을 수 없으면 nil
    static func realPath(_ path: String) -> String? {
        guard let r = realpath(path, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }
}

/// 셸 명령을 단순 명령과 연결 기호로 나눈다. 가려 읽는 데 필요한 만큼만 읽고, 모르는 꼴(히어독, 프로세스 치환,
/// 함수 정의, case 문 등)이면 nil이다. 변수와 명령 치환이 든 낱말은 값을 모르는 낱말(dynamic)로 두고,
/// 명령 치환과 괄호 안의 명령도 따로 읽어 둔다. 셸처럼 유니코드 스칼라 단위로 읽고, 줄바꿈은 \n만 본다
struct ShellParser {
    /// 이 명령 앞의 연결 기호
    enum Sep: Equatable { case start, and, or, seq, pipe, background }

    struct Word: Equatable {
        var text = ""
        /// 변수, 명령 치환, 중괄호 확장처럼 값을 미리 알 수 없는 낱말
        var dynamic = false
        /// 따옴표 밖의 * ? [ ^ (^는 zsh 확장 와일드카드)
        var glob = false
        /// 따옴표, \, 확장 없이 적은 그대로의 낱말
        var plain = true
        /// 처음으로 따옴표, \, 확장이 나온 자리 (text의 스칼라 수)
        var unplainAt: Int?

        mutating func markUnplain() {
            if plain { plain = false; unplainAt = text.unicodeScalars.count }
        }
    }

    indirect enum Node {
        case simple([Word], subs: [[Item]])
        case group([Item])
    }

    struct Item {
        var node: Node
        var before: Sep
    }

    private let c: [Unicode.Scalar]
    private var i = 0
    private var depth = 0

    init(_ command: String) { c = Array(command.unicodeScalars) }

    mutating func parse() -> [Item]? { list(close: nil) }

    private func peek(_ k: Int) -> Unicode.Scalar? { i + k < c.count ? c[i + k] : nil }

    private static func isOperator(_ u: Unicode.Scalar) -> Bool { ";&|()<>\n".unicodeScalars.contains(u) }
    private static func isWordChar(_ u: Unicode.Scalar) -> Bool { u == "_" || (u.isASCII && u.properties.isAlphabetic) || isDigit(u) }
    private static func isDigit(_ u: Unicode.Scalar) -> Bool { u.value >= 0x30 && u.value <= 0x39 }

    private mutating func skipBlanks() {
        while i < c.count {
            if c[i] == " " || c[i] == "\t" { i += 1 }
            else if c[i] == "\\", peek(1) == "\n" { i += 2 }
            else { break }
        }
    }

    private mutating func skipComment() {
        while i < c.count, c[i] != "\n" { i += 1 }
    }

    private mutating func list(close: Unicode.Scalar?) -> [Item]? {
        depth += 1
        defer { depth -= 1 }
        guard depth <= 32 else { return nil }
        var items: [Item] = []
        var sep: Sep? = .start
        while true {
            skipBlanks()
            guard i < c.count else { return close == nil ? items : nil }
            let u = c[i]
            if let close, u == close { i += 1; return items }
            switch u {
            case "\n":
                i += 1
                if sep == nil { sep = .seq }
            case "#":
                skipComment()
            case ";":
                if peek(1) == ";" || peek(1) == "&" { return nil }
                i += 1
                sep = .seq
            case "&" where peek(1) != ">":
                if peek(1) == "&" { i += 2; sep = .and } else { i += 1; sep = .background }
            case "|":
                if peek(1) == "|" { i += 2; sep = .or } else { i += peek(1) == "&" ? 2 : 1; sep = .pipe }
            case "(":
                guard let s = sep else { return nil }
                i += 1
                guard let inner = list(close: ")") else { return nil }
                items.append(Item(node: .group(inner), before: s))
                sep = nil
            case ")":
                return nil
            default:
                guard let s = sep, let node = simple(close: close) else { return nil }
                items.append(Item(node: node, before: s))
                sep = nil
            }
        }
    }

    private mutating func simple(close: Unicode.Scalar?) -> Node? {
        var words: [Word] = []
        var subs: [[Item]] = []
        while true {
            skipBlanks()
            guard i < c.count else { break }
            let u = c[i]
            if let close, u == close { break }
            if u == "#" { skipComment(); break }
            if u == "<" || u == ">" || (u == "&" && peek(1) == ">") || startsRedirect() {
                guard redirect(close: close, subs: &subs) else { return nil }
                continue
            }
            if u == "(" { return nil }
            if Self.isOperator(u) { break }
            guard let w = word(close: close, subs: &subs) else { return nil }
            words.append(w)
        }
        return .simple(words, subs: subs)
    }

    /// 2>, 10< 처럼 숫자 뒤에 바로 오는 넘겨주기
    private func startsRedirect() -> Bool {
        var j = i
        while j < c.count, Self.isDigit(c[j]) { j += 1 }
        return j > i && j < c.count && (c[j] == "<" || c[j] == ">")
    }

    /// 넘겨주기와 그 대상을 건너뛴다. 대상 안의 명령 치환은 읽어 둔다
    private mutating func redirect(close: Unicode.Scalar?, subs: inout [[Item]]) -> Bool {
        while i < c.count, Self.isDigit(c[i]) { i += 1 }
        if i < c.count, c[i] == "&" { i += 1 }
        guard i < c.count else { return false }
        let op = c[i]
        i += 1
        if let n = peek(0) {
            if n == "(" { return false }                 // <( ) >( ) 프로세스 치환
            if op == "<", n == "<" { return false }      // 히어독, 히어스트링
            if n == ">" || n == "|" || n == "&" || (op == "<" && n == ">") { i += 1 }
        }
        skipBlanks()
        guard i < c.count, !Self.isOperator(c[i]), c[i] != close else { return false }
        return word(close: close, subs: &subs) != nil
    }

    private mutating func word(close: Unicode.Scalar?, subs: inout [[Item]]) -> Word? {
        var w = Word()
        var brace = false
        while i < c.count {
            let u = c[i]
            if let close, u == close { break }
            if u == " " || u == "\t" || Self.isOperator(u) { break }
            switch u {
            case "\\":
                guard let n = peek(1) else { return nil }
                w.markUnplain()
                if n != "\n" { w.text.unicodeScalars.append(n) }
                i += 2
            case "'":
                guard let end = c[(i + 1)...].firstIndex(of: "'") else { return nil }
                w.markUnplain()
                w.text.unicodeScalars.append(contentsOf: c[(i + 1)..<end])
                i = end + 1
            case "\"":
                i += 1
                w.markUnplain()
                guard doubleQuoted(&w, subs: &subs) else { return nil }
            case "$":
                guard dollar(&w, quoted: false, subs: &subs) else { return nil }
            case "`":
                i += 1
                guard let inner = list(close: "`") else { return nil }
                subs.append(inner)
                w.markUnplain()
                w.dynamic = true
            case "*", "?", "[", "^":
                w.glob = true
                w.text.unicodeScalars.append(u)
                i += 1
            case "{":
                brace = true
                w.text.unicodeScalars.append(u)
                i += 1
            default:
                w.text.unicodeScalars.append(u)
                i += 1
            }
        }
        // {a,b}는 여러 낱말로 펼쳐지므로 값을 모르는 것으로 본다 (예약어 { 하나는 빼고)
        if brace, w.text != "{" { w.dynamic = true }
        return w
    }

    /// 여는 " 다음부터 닫는 "까지
    private mutating func doubleQuoted(_ w: inout Word, subs: inout [[Item]]) -> Bool {
        while i < c.count {
            let u = c[i]
            switch u {
            case "\"":
                i += 1
                return true
            case "\\":
                guard let n = peek(1) else { return false }
                if n == "\n" { i += 2 }
                else if "$`\"\\".unicodeScalars.contains(n) { w.text.unicodeScalars.append(n); i += 2 }
                else { w.text.unicodeScalars.append("\\"); i += 1 }
            case "$":
                guard dollar(&w, quoted: true, subs: &subs) else { return false }
            case "`":
                i += 1
                guard let inner = list(close: "`") else { return false }
                subs.append(inner)
                w.dynamic = true
            default:
                w.text.unicodeScalars.append(u)
                i += 1
            }
        }
        return false
    }

    /// $로 시작하는 확장. 값은 모르는 것으로 두고, 명령 치환은 읽어 둔다
    private mutating func dollar(_ w: inout Word, quoted: Bool, subs: inout [[Item]]) -> Bool {
        guard let n = peek(1) else { w.text.unicodeScalars.append("$"); i += 1; return true }
        let at = w.text.unicodeScalars.count
        switch n {
        case "(":
            if peek(2) == "(" {
                // $(( 산술 ))
                i += 3
                var open = 2
                while i < c.count, open > 0 {
                    if c[i] == "(" { open += 1 } else if c[i] == ")" { open -= 1 }
                    i += 1
                }
                guard open == 0 else { return false }
            } else {
                i += 2
                guard let inner = list(close: ")") else { return false }
                subs.append(inner)
            }
        case "{":
            // ${…} 안에 따옴표, 확장, 중괄호가 다시 들면 끝을 셸과 같게 찾을 수 없다.
            // ${ cmd; }와 ${| cmd; }(bash 5.3)는 이 셸에서 명령을 돌린다
            guard let n2 = peek(2), n2 != " ", n2 != "\t", n2 != "\n", n2 != "|",
                  let end = c[(i + 2)...].firstIndex(of: "}"),
                  !c[(i + 2)..<end].contains(where: { "'\"$`\\{".unicodeScalars.contains($0) }) else { return false }
            i = end + 1
        case "'" where !quoted:
            i += 2
            while i < c.count, c[i] != "'" { i += c[i] == "\\" ? 2 : 1 }
            guard i < c.count else { return false }
            i += 1
        case "\"" where !quoted:
            i += 2
            guard doubleQuoted(&w, subs: &subs) else { return false }
        case _ where Self.isWordChar(n) || "@*#?$!-".unicodeScalars.contains(n):
            i += 2
            if n == "_" || (n.isASCII && n.properties.isAlphabetic) {
                while i < c.count, Self.isWordChar(c[i]) { i += 1 }
            }
        default:
            w.text.unicodeScalars.append("$")
            i += 1
            return true
        }
        if w.plain { w.plain = false; w.unplainAt = at }
        w.dynamic = true
        return true
    }
}
