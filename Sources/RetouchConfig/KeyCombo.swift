/// "cmd+shift+t" 같은 단축키 문자열. 키 코드는 ANSI 배열의 가상 키 코드(kVK_*)다.
public struct KeyCombo: Sendable, Equatable, Hashable {
    public struct Modifiers: OptionSet, Sendable, Hashable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let command = Modifiers(rawValue: 1)
        public static let shift = Modifiers(rawValue: 2)
        public static let option = Modifiers(rawValue: 4)
        public static let control = Modifiers(rawValue: 8)
        public static let function = Modifiers(rawValue: 16)
    }

    public var modifiers: Modifiers
    public var keyCode: UInt16
    public var keyName: String

    public init?(_ text: String) {
        var mods: Modifiers = []
        var key: String?
        for part in text.lowercased().split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch part {
            case "cmd", "command", "⌘": mods.insert(.command)
            case "shift", "⇧": mods.insert(.shift)
            case "opt", "alt", "option", "⌥": mods.insert(.option)
            case "ctrl", "control", "⌃": mods.insert(.control)
            case "fn": mods.insert(.function)
            default: key = part
            }
        }
        guard let k = key, let code = Self.codes[k] else { return nil }
        modifiers = mods
        keyCode = code
        keyName = k
    }

    public var display: String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        return s + (Self.symbols[keyName] ?? keyName.uppercased())
    }

    public static func display(_ text: String) -> String { KeyCombo(text)?.display ?? text }

    static let symbols: [String: String] = [
        "tab": "⇥", "return": "↩", "enter": "⌅", "space": "Space", "escape": "⎋", "esc": "⎋", "delete": "⌫",
        "forwarddelete": "⌦", "left": "←", "right": "→", "up": "↑", "down": "↓", "home": "↖", "end": "↘",
        "pageup": "⇞", "pagedown": "⇟", "period": ".", "comma": ",", "slash": "/", "semicolon": ";",
        "quote": "'", "leftbracket": "[", "rightbracket": "]", "backslash": "\\", "minus": "-", "equal": "=", "grave": "`",
    ]

    static let codes: [String: UInt16] = [
        "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05, "z": 0x06, "x": 0x07, "c": 0x08, "v": 0x09,
        "b": 0x0B, "q": 0x0C, "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10, "t": 0x11, "1": 0x12, "2": 0x13, "3": 0x14,
        "4": 0x15, "6": 0x16, "5": 0x17, "equal": 0x18, "=": 0x18, "9": 0x19, "7": 0x1A, "minus": 0x1B, "-": 0x1B,
        "8": 0x1C, "0": 0x1D, "rightbracket": 0x1E, "]": 0x1E, "o": 0x1F, "u": 0x20, "leftbracket": 0x21, "[": 0x21,
        "i": 0x22, "p": 0x23, "return": 0x24, "l": 0x25, "j": 0x26, "quote": 0x27, "'": 0x27, "k": 0x28,
        "semicolon": 0x29, ";": 0x29, "backslash": 0x2A, "\\": 0x2A, "comma": 0x2B, ",": 0x2B, "slash": 0x2C, "/": 0x2C,
        "n": 0x2D, "m": 0x2E, "period": 0x2F, ".": 0x2F, "tab": 0x30, "space": 0x31, "grave": 0x32, "`": 0x32,
        "delete": 0x33, "enter": 0x4C, "escape": 0x35, "esc": 0x35,
        "f1": 0x7A, "f2": 0x78, "f3": 0x63, "f4": 0x76, "f5": 0x60, "f6": 0x61, "f7": 0x62, "f8": 0x64, "f9": 0x65,
        "f10": 0x6D, "f11": 0x67, "f12": 0x6F, "forwarddelete": 0x75, "home": 0x73, "end": 0x77, "pageup": 0x74,
        "pagedown": 0x79, "left": 0x7B, "right": 0x7C, "down": 0x7D, "up": 0x7E,
    ]
}

/// Retouch가 보내는 이벤트에 다는 표시 (kCGEventSourceUserData). EventGate는 이 표시가 있는 이벤트를 그대로 통과시킨다.
public enum RetouchMarker {
    public static let userData: Int64 = 0x5245_544F_5543_4801
}
