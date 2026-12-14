import AppKit
import RetouchConfig
import SwiftUI

/// "cmd+shift+t" 형식의 단축키 입력. 엔터, 포커스 이동, '적용'으로 올바른 값만 반영하고, ⌘⇧T 꼴로 보여 준다.
struct KeyComboField: View {
    var title: LocalizedStringKey = "단축키"
    @Binding var combo: String
    @State private var text = ""
    @FocusState private var focused: Bool

    private var parsed: KeyCombo? { KeyCombo(text) }
    private var normalized: String { text.trimmingCharacters(in: .whitespaces).lowercased() }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                TextField(title, text: $text, prompt: Text("예: cmd+shift+t"))
                    .labelsHidden()
                    .font(.system(.body, design: .monospaced))
                    .focused($focused)
                    .onSubmit(commit)
                Text(parsed?.display ?? "?")
                    .font(.system(.title3, design: .rounded).weight(.medium))
                    .foregroundStyle(parsed == nil ? Color.red : Color.primary)
                    .frame(minWidth: 56, alignment: .trailing)
                if parsed != nil && normalized != combo {
                    Button("적용", action: commit).controlSize(.small)
                }
            }
            if !text.isEmpty && parsed == nil {
                Text("알 수 없는 단축키입니다. cmd, shift, opt, ctrl, fn과 키 이름을 +로 이어 쓰세요. 예: ctrl+tab, alt+cmd+right")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .onAppear { text = combo }
        .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
        .onChange(of: combo) { _, new in if !focused { text = new } }
    }

    private func commit() {
        let t = normalized
        guard KeyCombo(t) != nil, t != combo else { return }
        combo = t
    }
}

/// 앱 아이콘과 이름. 번들 id를 찾지 못하면 번들 id만 보여 준다
struct AppLabel: View {
    let bundleID: String
    var showID = true

    var body: some View {
        HStack(spacing: 8) {
            if let icon = AppInfo.icon(bundleID) {
                Image(nsImage: icon).resizable().frame(width: 20, height: 20)
            } else {
                Image(systemName: "app.dashed").frame(width: 20, height: 20).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(AppInfo.name(bundleID))
                if showID && AppInfo.isResolvable(bundleID) {
                    Text(bundleID).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// 문자열 목록 편집 (번들 id, 도구 패턴). 직접 입력, 앱 고르기, 지우기
struct StringListEditor: View {
    @Binding var items: [String]
    var placeholder: LocalizedStringKey
    var emptyText: LocalizedStringKey = "비어 있습니다"
    /// 앱 아이콘과 이름으로 보여 줄지
    var showsApps = false
    /// "앱 고르기…" 버튼 (번들 id를 더한다)
    var allowsAppPicker = false
    var monospaced = false
    /// 잘못된 값이면 이유를 돌려준다
    var validate: (String) -> String? = { _ in nil }

    @State private var newText = ""
    @State private var error: String?

    var body: some View {
        if items.isEmpty {
            Text(emptyText).foregroundStyle(.secondary)
        }
        ForEach(items, id: \.self) { item in
            HStack {
                if showsApps {
                    AppLabel(bundleID: item)
                } else {
                    Text(item)
                        .font(monospaced ? .system(.body, design: .monospaced) : .body)
                        .textSelection(.enabled)
                }
                Spacer()
                Button {
                    items.removeAll { $0 == item }
                } label: {
                    Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("지우기")
            }
        }
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                TextField(placeholder, text: $newText)
                    .font(monospaced ? .system(.body, design: .monospaced) : .body)
                    .onSubmit(addTyped)
                Button("추가", action: addTyped)
                    .disabled(newText.trimmingCharacters(in: .whitespaces).isEmpty)
                if allowsAppPicker {
                    Button("앱 고르기…") {
                        for b in AppPicker.pickBundleIDs() { add(b) }
                    }
                    Menu("실행 중인 앱") {
                        ForEach(AppInfo.runningApps, id: \.bundleID) { app in
                            Button(app.name) { add(app.bundleID) }
                        }
                    }
                    .fixedSize()
                }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
    }

    private func addTyped() {
        if add(newText) { newText = "" }
    }

    @discardableResult
    private func add(_ raw: String) -> Bool {
        let v = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !v.isEmpty else { return false }
        if let e = validate(v) {
            error = e
            return false
        }
        error = nil
        if !items.contains(v) { items.append(v) }
        return true
    }
}

/// 눈에 띄는 안내 상자. 문자열 리터럴은 현지화 키로, 문자열 변수는 그대로 보인다
struct Callout: View {
    enum Kind { case info, warning, danger, success }
    var kind: Kind = .info
    var title: Text?
    var text: Text?
    var content: AnyView?

    init(_ kind: Kind = .info, title: LocalizedStringKey? = nil, text: LocalizedStringKey? = nil) {
        self.kind = kind; self.title = title.map { Text($0) }; self.text = text.map { Text($0) }; self.content = nil
    }

    /// 본문이 코어 오류처럼 이미 만들어진 문자열일 때
    @_disfavoredOverload
    init(_ kind: Kind = .info, title: LocalizedStringKey? = nil, text: String?) {
        self.kind = kind; self.title = title.map { Text($0) }; self.text = text.map { Text(verbatim: $0) }; self.content = nil
    }

    init<V: View>(_ kind: Kind = .info, title: LocalizedStringKey? = nil, @ViewBuilder content: () -> V) {
        self.kind = kind; self.title = title.map { Text($0) }; self.text = nil; self.content = AnyView(content())
    }

    private var color: Color {
        switch kind {
        case .info: .blue
        case .warning: .orange
        case .danger: .red
        case .success: .green
        }
    }

    private var symbol: String {
        switch kind {
        case .info: "info.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .danger: "hand.raised.fill"
        case .success: "checkmark.circle.fill"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color).font(.title3)
            VStack(alignment: .leading, spacing: 4) {
                if let title { title.font(.headline) }
                if let text { text.fixedSize(horizontal: false, vertical: true) }
                if let content { content }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(color.opacity(0.35)))
    }
}

/// 켜짐, 꺼짐 같은 상태 표시
struct StatusDot: View {
    var ok: Bool
    var text: Text
    var warn = false

    init(ok: Bool, text: LocalizedStringKey, warn: Bool = false) { self.ok = ok; self.text = Text(text); self.warn = warn }

    @_disfavoredOverload
    init(ok: Bool, text: String, warn: Bool = false) { self.ok = ok; self.text = Text(verbatim: text); self.warn = warn }

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(ok ? Color.green : (warn ? Color.orange : Color.red)).frame(width: 8, height: 8)
            text.foregroundStyle(.secondary)
        }
    }
}

/// 설명 문단 (작고 흐리게)
struct Footnote: View {
    var text: Text
    init(_ key: LocalizedStringKey) { self.text = Text(key) }
    @_disfavoredOverload
    init(_ text: String) { self.text = Text(verbatim: text) }
    var body: some View {
        text
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// 제스처 종류에 어울리는 작은 그림
enum GestureSymbol {
    static func name(for raw: String) -> String {
        switch raw {
        case _ where raw.hasPrefix("char."): return "character"
        case _ where raw.hasPrefix("stroke."): return "scribble"
        case "agent.palm": return "hand.raised.fill"
        case "agent.check": return "checkmark"
        case "agent.cross": return "xmark"
        case "agent.question": return "questionmark"
        case "agent.rect": return "rectangle.dashed"
        case "agent.threeHold": return "hand.point.up.left.fill"
        case "agent.fourHold": return "eye"
        default: break
        }
        let r = raw.lowercased()
        if r.contains("fourtap") || r.contains("fourfinger") { return "hand.raised.fingers.spread" }
        if r.contains("press") || r.contains("click") { return "cursorarrow.click.2" }
        if r.contains("move") { return "arrow.up.and.down.and.arrow.left.and.right" }
        if r.contains("slide") {
            if r.contains("up") { return "arrow.up" }
            if r.contains("down") { return "arrow.down" }
            if r.contains("left") { return "arrow.left" }
            if r.contains("right") { return "arrow.right" }
            return "hand.draw"
        }
        if r.contains("doubletap") { return "hand.tap.fill" }
        if r.contains("tap") { return "hand.tap" }
        return "hand.point.up.left"
    }
}

struct GestureIcon: View {
    var raw: String
    var tint: Color = .accentColor

    var body: some View {
        Image(systemName: GestureSymbol.name(for: raw))
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: 6))
    }
}

/// 복사 단추가 달린 고정폭 코드 조각 (설정 파일에 붙여 넣을 JSON 등)
struct CopyableCode: View {
    let text: String

    var body: some View {
        if text.isEmpty {
            Text("조각을 만들지 못했습니다").foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ScrollView(.horizontal) {
                    Text(text)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(8)
                }
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                Button("복사") { SystemLinks.copy(text) }
            }
        }
    }
}

/// 작은 ⓘ 단추. 누르면 긴 설명을 팝오버로 보여 준다
struct InfoButton: View {
    let text: Text
    @State private var shown = false

    init(_ key: LocalizedStringKey) { text = Text(key) }

    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "info.circle")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .accessibilityLabel(Text("자세히"))
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            text
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 340, alignment: .leading)
                .padding(16)
        }
    }
}

/// 구역 제목. 긴 설명은 옆의 ⓘ에 둔다
struct InfoHeader: View {
    let title: LocalizedStringKey
    var info: LocalizedStringKey?

    init(_ title: LocalizedStringKey, info: LocalizedStringKey? = nil) { self.title = title; self.info = info }

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            if let info { InfoButton(info) }
        }
    }
}

/// 상태를 나타내는 작은 알약
struct Pill: View {
    let text: Text
    var color: Color

    init(_ key: LocalizedStringKey, color: Color) { text = Text(key); self.color = color }

    var body: some View {
        text
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(color)
            .background(color.opacity(0.14), in: Capsule())
    }
}

/// 제목과 그 아래 한 줄 설명 (토글 이름 등)
struct TitleCaption: View {
    let title: LocalizedStringKey
    let caption: LocalizedStringKey

    init(_ title: LocalizedStringKey, _ caption: LocalizedStringKey) { self.title = title; self.caption = caption }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(caption).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
