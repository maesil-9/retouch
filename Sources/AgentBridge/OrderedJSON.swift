import Foundation

/// 키 순서와 숫자 원문을 지키는 JSON 값.
/// 사용자의 설정 파일(~/.claude/settings.json, ~/.claude.json)을 고칠 때 손대지 않은 부분을 그대로 두고,
/// 감사 기록의 정규 JSON을 Foundation 버전과 상관없이 같게 만들려고 직접 구현한다.
indirect enum JSONValue: Equatable, Sendable {
    case object([JSONMember])
    case array([JSONValue])
    case string(String)
    /// 원문 그대로의 숫자 (1.0이 1로 바뀌지 않게)
    case number(String)
    case bool(Bool)
    case null
}

struct JSONMember: Equatable, Sendable {
    var key: String
    var value: JSONValue
    init(_ key: String, _ value: JSONValue) { self.key = key; self.value = value }
}

struct JSONParseError: Error, CustomStringConvertible {
    var offset: Int
    var message: String
    var description: String { String(localized: "\(offset)번째 바이트: \(message)") }
}

extension JSONValue {
    static func int(_ v: Int) -> JSONValue { .number(String(v)) }

    var members: [JSONMember]? {
        if case .object(let m) = self { return m }
        return nil
    }

    var elements: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    subscript(key: String) -> JSONValue? {
        guard case .object(let m) = self else { return nil }
        return m.first(where: { $0.key == key })?.value
    }

    /// 같은 열쇠가 있으면 그 자리에서 바꾸고, 없으면 끝에 더한다
    mutating func set(_ key: String, _ value: JSONValue) {
        guard case .object(var m) = self else { return }
        if let i = m.firstIndex(where: { $0.key == key }) {
            m[i].value = value
        } else {
            m.append(JSONMember(key, value))
        }
        self = .object(m)
    }

    mutating func remove(_ key: String) {
        guard case .object(var m) = self else { return }
        m.removeAll { $0.key == key }
        self = .object(m)
    }

    /// Foundation 객체(JSONSerialization 결과)로 바꾼다
    var foundationObject: Any {
        switch self {
        case .object(let m):
            var d: [String: Any] = [:]
            for e in m where d[e.key] == nil { d[e.key] = e.value.foundationObject }
            return d
        case .array(let a): return a.map(\.foundationObject)
        case .string(let s): return s
        case .number(let n):
            if let i = Int(n) { return NSNumber(value: i) }
            return NSNumber(value: Double(n) ?? 0)
        case .bool(let b): return NSNumber(value: b)
        case .null: return NSNull()
        }
    }
}

// MARK: - 읽기

enum JSONParser {
    static func parse(_ data: Data) throws -> JSONValue {
        var p = Cursor(bytes: [UInt8](data))
        if p.bytes.count >= 3, p.bytes[0] == 0xEF, p.bytes[1] == 0xBB, p.bytes[2] == 0xBF { p.i = 3 }
        p.skipWhitespace()
        let v = try p.value(depth: 0)
        p.skipWhitespace()
        guard p.i == p.bytes.count else { throw p.fail(String(localized: "값 뒤에 남은 글자가 있습니다")) }
        return v
    }

    static func parse(_ text: String) throws -> JSONValue { try parse(Data(text.utf8)) }

    private struct Cursor {
        let bytes: [UInt8]
        var i = 0

        init(bytes: [UInt8]) { self.bytes = bytes }

        func fail(_ m: String) -> JSONParseError { JSONParseError(offset: i, message: m) }

        mutating func skipWhitespace() {
            while i < bytes.count {
                switch bytes[i] {
                case 0x20, 0x09, 0x0A, 0x0D: i += 1
                default: return
                }
            }
        }

        mutating func value(depth: Int) throws -> JSONValue {
            guard depth < 256 else { throw fail(String(localized: "너무 깊게 중첩되었습니다")) }
            guard i < bytes.count else { throw fail(String(localized: "값이 없습니다")) }
            switch bytes[i] {
            case UInt8(ascii: "{"): return try object(depth: depth)
            case UInt8(ascii: "["): return try array(depth: depth)
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): try literal("true"); return .bool(true)
            case UInt8(ascii: "f"): try literal("false"); return .bool(false)
            case UInt8(ascii: "n"): try literal("null"); return .null
            case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): return .number(try number())
            default: throw fail(String(localized: "알 수 없는 글자"))
            }
        }

        mutating func literal(_ word: String) throws {
            let w = Array(word.utf8)
            guard i + w.count <= bytes.count, Array(bytes[i..<(i + w.count)]) == w else { throw fail(String(localized: "\(word)가 아닙니다")) }
            i += w.count
        }

        mutating func object(depth: Int) throws -> JSONValue {
            i += 1
            var members: [JSONMember] = []
            skipWhitespace()
            if i < bytes.count, bytes[i] == UInt8(ascii: "}") { i += 1; return .object(members) }
            while true {
                skipWhitespace()
                guard i < bytes.count, bytes[i] == UInt8(ascii: "\"") else { throw fail(String(localized: "열쇠는 문자열이어야 합니다")) }
                let key = try string()
                skipWhitespace()
                guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { throw fail(String(localized: ": 가 없습니다")) }
                i += 1
                skipWhitespace()
                let v = try value(depth: depth + 1)
                members.append(JSONMember(key, v))
                skipWhitespace()
                guard i < bytes.count else { throw fail(String(localized: "객체가 닫히지 않았습니다")) }
                if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                if bytes[i] == UInt8(ascii: "}") { i += 1; return .object(members) }
                throw fail(String(localized: ", 나 } 가 와야 합니다"))
            }
        }

        mutating func array(depth: Int) throws -> JSONValue {
            i += 1
            var items: [JSONValue] = []
            skipWhitespace()
            if i < bytes.count, bytes[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
            while true {
                skipWhitespace()
                items.append(try value(depth: depth + 1))
                skipWhitespace()
                guard i < bytes.count else { throw fail(String(localized: "배열이 닫히지 않았습니다")) }
                if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                if bytes[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
                throw fail(String(localized: ", 나 ] 가 와야 합니다"))
            }
        }

        mutating func hex4() throws -> UInt32 {
            guard i + 4 <= bytes.count else { throw fail(String(localized: "\\u 뒤에 16진수 넷이 필요합니다")) }
            var v: UInt32 = 0
            for _ in 0..<4 {
                let c = bytes[i]
                let d: UInt32
                switch c {
                case UInt8(ascii: "0")...UInt8(ascii: "9"): d = UInt32(c - UInt8(ascii: "0"))
                case UInt8(ascii: "a")...UInt8(ascii: "f"): d = UInt32(c - UInt8(ascii: "a") + 10)
                case UInt8(ascii: "A")...UInt8(ascii: "F"): d = UInt32(c - UInt8(ascii: "A") + 10)
                default: throw fail(String(localized: "16진수가 아닙니다"))
                }
                v = v * 16 + d
                i += 1
            }
            return v
        }

        mutating func string() throws -> String {
            i += 1
            var buf: [UInt8] = []
            while i < bytes.count {
                let c = bytes[i]
                if c == UInt8(ascii: "\"") {
                    i += 1
                    return String(decoding: buf, as: UTF8.self)
                }
                if c < 0x20 { throw fail(String(localized: "문자열 안에 제어 문자가 있습니다")) }
                if c != UInt8(ascii: "\\") { buf.append(c); i += 1; continue }
                i += 1
                guard i < bytes.count else { break }
                let e = bytes[i]
                i += 1
                switch e {
                case UInt8(ascii: "\""): buf.append(0x22)
                case UInt8(ascii: "\\"): buf.append(0x5C)
                case UInt8(ascii: "/"): buf.append(0x2F)
                case UInt8(ascii: "b"): buf.append(0x08)
                case UInt8(ascii: "f"): buf.append(0x0C)
                case UInt8(ascii: "n"): buf.append(0x0A)
                case UInt8(ascii: "r"): buf.append(0x0D)
                case UInt8(ascii: "t"): buf.append(0x09)
                case UInt8(ascii: "u"):
                    var code = try hex4()
                    if (0xD800...0xDBFF).contains(code) {
                        // 짝을 이루는 아래 대리 문자가 있으면 합친다
                        if i + 6 <= bytes.count, bytes[i] == UInt8(ascii: "\\"), bytes[i + 1] == UInt8(ascii: "u") {
                            let save = i
                            i += 2
                            let low = try hex4()
                            if (0xDC00...0xDFFF).contains(low) {
                                code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                            } else {
                                i = save
                                code = 0xFFFD
                            }
                        } else {
                            code = 0xFFFD
                        }
                    } else if (0xDC00...0xDFFF).contains(code) {
                        code = 0xFFFD
                    }
                    let scalar = Unicode.Scalar(code) ?? "\u{FFFD}"
                    buf.append(contentsOf: Array(String(Character(scalar)).utf8))
                default: throw fail(String(localized: "알 수 없는 이스케이프"))
                }
            }
            throw fail(String(localized: "문자열이 닫히지 않았습니다"))
        }

        mutating func number() throws -> String {
            let start = i
            func isDigit(_ c: UInt8) -> Bool { c >= UInt8(ascii: "0") && c <= UInt8(ascii: "9") }
            if bytes[i] == UInt8(ascii: "-") { i += 1 }
            guard i < bytes.count, isDigit(bytes[i]) else { throw fail(String(localized: "숫자가 아닙니다")) }
            if bytes[i] == UInt8(ascii: "0") {
                i += 1
            } else {
                while i < bytes.count, isDigit(bytes[i]) { i += 1 }
            }
            if i < bytes.count, bytes[i] == UInt8(ascii: ".") {
                i += 1
                guard i < bytes.count, isDigit(bytes[i]) else { throw fail(String(localized: "소수점 뒤에 숫자가 필요합니다")) }
                while i < bytes.count, isDigit(bytes[i]) { i += 1 }
            }
            if i < bytes.count, bytes[i] == UInt8(ascii: "e") || bytes[i] == UInt8(ascii: "E") {
                i += 1
                if i < bytes.count, bytes[i] == UInt8(ascii: "+") || bytes[i] == UInt8(ascii: "-") { i += 1 }
                guard i < bytes.count, isDigit(bytes[i]) else { throw fail(String(localized: "지수에 숫자가 필요합니다")) }
                while i < bytes.count, isDigit(bytes[i]) { i += 1 }
            }
            return String(decoding: bytes[start..<i], as: UTF8.self)
        }
    }
}

// MARK: - 쓰기

extension JSONValue {
    /// pretty: JavaScript의 JSON.stringify(v, null, 2)와 같은 모양 (Claude Code가 쓰는 모양).
    /// 아니면 공백 없는 한 줄.
    func serialized(pretty: Bool = false) -> String {
        var out = ""
        write(into: &out, pretty: pretty, level: 0)
        return out
    }

    private func write(into out: inout String, pretty: Bool, level: Int) {
        switch self {
        case .null: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .number(let n): out += n
        case .string(let s): JSONValue.writeString(s, into: &out)
        case .array(let a):
            if a.isEmpty { out += "[]"; return }
            out += "["
            for (k, v) in a.enumerated() {
                if k > 0 { out += "," }
                if pretty { out += "\n"; out += String(repeating: "  ", count: level + 1) }
                v.write(into: &out, pretty: pretty, level: level + 1)
            }
            if pretty { out += "\n"; out += String(repeating: "  ", count: level) }
            out += "]"
        case .object(let m):
            if m.isEmpty { out += "{}"; return }
            out += "{"
            for (k, e) in m.enumerated() {
                if k > 0 { out += "," }
                if pretty { out += "\n"; out += String(repeating: "  ", count: level + 1) }
                JSONValue.writeString(e.key, into: &out)
                out += pretty ? ": " : ":"
                e.value.write(into: &out, pretty: pretty, level: level + 1)
            }
            if pretty { out += "\n"; out += String(repeating: "  ", count: level) }
            out += "}"
        }
    }

    static func writeString(_ s: String, into out: inout String) {
        out += "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if u.value < 0x20 {
                    let h = String(u.value, radix: 16)
                    out += "\\u" + String(repeating: "0", count: 4 - h.count) + h
                } else {
                    out.unicodeScalars.append(u)
                }
            }
        }
        out += "\""
    }

    static func quoted(_ s: String) -> String {
        var out = ""
        writeString(s, into: &out)
        return out
    }
}
