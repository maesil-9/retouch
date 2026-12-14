import RetouchConfig
import SwiftUI

/// 제스처 하나의 동작 고르기. 의미 동작, 단축키 직접 입력, 없음.
/// 문자 인식에서는 앱 실행, URL, 단축어, AppleScript도 고를 수 있다 (사람의 ✓ 확인 뒤에 적용된다).
struct ActionEditor: View {
    @Binding var action: ActionSpec
    /// 앱 실행, URL, 단축어, AppleScript 허용 (문자 인식)
    var allowsSensitive = false
    var label: LocalizedStringKey = "동작"

    enum Kind: Hashable {
        case semantic(Semantic), keys, launch, url, shortcut, appleScript, click, none

        init(_ a: ActionSpec) {
            if let s = a.semantic { self = s == .none ? .none : .semantic(s) }
            else if a.keys != nil { self = .keys }
            else if a.launch != nil { self = .launch }
            else if a.url != nil { self = .url }
            else if a.shortcut != nil { self = .shortcut }
            else if a.appleScript != nil { self = .appleScript }
            else if a.click != nil { self = .click }
            else { self = .none }
        }

        var isSensitive: Bool {
            switch self {
            case .launch, .url, .shortcut, .appleScript: true
            default: false
            }
        }
    }

    /// 값을 입력해야 하는 종류를 골랐지만 아직 올바른 값이 없을 때
    @State private var pending: Kind?
    @State private var draft = ""

    private var shown: Kind { pending ?? Kind(action) }

    static let semanticGroups: [(String, [Semantic])] = {
        let groups: [(String, [Semantic])] = [
            (String(localized: "탭과 페이지"), [.tabNext, .tabPrevious, .tabClose, .tabReopen, .tabNew, .tabSelectUnderCursor, .linkOpenInNewTab, .pageReload]),
            (String(localized: "창"), [.windowMinimize, .windowZoom, .windowMoveResize, .windowMaximize, .windowRestore, .windowLeftHalf, .windowRightHalf]),
            (String(localized: "시스템"), [.desktopShow, .missionControl, .spaceLeft, .spaceRight]),
            (String(localized: "편집과 파일"), [.editCopy, .editPaste, .fileNew, .fileOpen, .fileSave]),
            (String(localized: "앱"), [.appQuit, .launchBrowser, .launchFinder]),
        ]
        let listed = Set(groups.flatMap(\.1))
        let rest = Semantic.allCases.filter { !$0.isAgent && $0 != .none && !listed.contains($0) }
        return rest.isEmpty ? groups : groups + [(String(localized: "기타"), rest)]
    }()

    private var offered: Set<Kind> {
        var s = Set(Self.semanticGroups.flatMap(\.1).map(Kind.semantic))
        s.formUnion([.keys, .none])
        if allowsSensitive { s.formUnion([.launch, .url, .shortcut, .appleScript, .click]) }
        return s
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(label, selection: Binding(get: { shown }, set: select)) {
                ForEach(Self.semanticGroups, id: \.0) { group in
                    Section(group.0) {
                        ForEach(group.1, id: \.self) { s in Text(s.name).tag(Kind.semantic(s)) }
                    }
                }
                Divider()
                Text("단축키 직접 입력").tag(Kind.keys)
                if allowsSensitive {
                    Text("앱 실행").tag(Kind.launch)
                    Text("URL 열기").tag(Kind.url)
                    Text("단축어 실행").tag(Kind.shortcut)
                    Text("AppleScript").tag(Kind.appleScript)
                    Text("클릭").tag(Kind.click)
                }
                if !offered.contains(Kind(action)) {
                    Text("지금 값: \(action.summary)").tag(Kind(action))
                }
                Divider()
                Text("없음").tag(Kind.none)
            }

            detail

            if shown.isSensitive || action.isSensitive {
                Callout(.warning, text: "앱 실행, URL, 단축어, AppleScript 동작은 저장해도 바로 켜지지 않습니다. 트랙패드에 ✓를 그려 확인해야 적용됩니다.")
            }
        }
        .onChange(of: action) { _, _ in pending = nil }
    }

    private func select(_ k: Kind) {
        switch k {
        case .semantic(let s): pending = nil; action = .semantic(s)
        case .none: pending = nil; action = .none
        case .click: pending = nil; action = ActionSpec(click: action.click ?? "middle")
        default:
            guard Kind(action) != k else { pending = nil; return }
            pending = k
            draft = k == .launch ? "defaultBrowser" : ""
        }
    }

    @ViewBuilder private var detail: some View {
        switch shown {
        case .keys:
            KeyComboField(combo: Binding(get: { action.keys ?? "" }, set: { action = ActionSpec(keys: $0) }))
        case .launch:
            textDetail(prompt: String(localized: "번들 id, 앱 경로, defaultBrowser 또는 finder"), current: action.launch) { ActionSpec(launch: $0) }
            HStack {
                Button("앱 고르기…") {
                    if let p = AppPicker.pickAppPath() { action = ActionSpec(launch: p) }
                }
                Button("기본 브라우저") { action = ActionSpec(launch: "defaultBrowser") }
                Button("Finder") { action = ActionSpec(launch: "finder") }
            }
            .controlSize(.small)
        case .url:
            textDetail(prompt: "https://…", current: action.url, validate: { URL(string: $0)?.scheme != nil ? nil : String(localized: "주소 앞에 https:// 같은 스킴을 붙이세요") }) {
                ActionSpec(url: $0)
            }
        case .shortcut:
            textDetail(prompt: String(localized: "단축어 앱의 단축어 이름"), current: action.shortcut) { ActionSpec(shortcut: $0) }
        case .appleScript:
            scriptDetail
        case .click:
            Picker("클릭", selection: Binding(get: { action.click ?? "middle" }, set: { action = ActionSpec(click: $0) })) {
                Text("가운데 클릭").tag("middle")
                Text("⌘-클릭").tag("cmd")
                Text("오른쪽 클릭").tag("right")
            }
            .pickerStyle(.segmented)
        case .semantic, .none:
            EmptyView()
        }
    }

    private func textDetail(prompt: String, current: String?, validate: @escaping (String) -> String? = { _ in nil },
                            make: @escaping (String) -> ActionSpec) -> some View {
        TextApplyField(prompt: prompt, initial: pending != nil ? draft : (current ?? ""), committed: pending != nil ? nil : current,
                       validate: validate) { v in
            action = make(v)
        }
        .id(shownKey)
    }

    private var scriptDetail: some View {
        ScriptApplyField(initial: pending != nil ? "" : (action.appleScript ?? "")) { v in
            action = ActionSpec(appleScript: v)
        }
        .id(shownKey)
    }

    private var shownKey: String { "\(shown)-\(action.summary)" }
}

/// 한 줄 입력과 '적용' 버튼. 엔터로도 적용한다
struct TextApplyField: View {
    var prompt: String
    var initial: String
    /// 지금 설정에 들어 있는 값 (같으면 '적용'을 끈다)
    var committed: String?
    var validate: (String) -> String? = { _ in nil }
    var apply: (String) -> Void
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                TextField("값", text: $text, prompt: Text(prompt))
                    .labelsHidden()
                    .onSubmit(commit)
                Button("적용", action: commit)
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty || text == committed)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .onAppear { text = initial }
    }

    private func commit() {
        let v = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !v.isEmpty else { return }
        if let e = validate(v) { error = e; return }
        error = nil
        apply(v)
    }
}

/// AppleScript 원문 입력
struct ScriptApplyField: View {
    var initial: String
    var apply: (String) -> Void
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 80, maxHeight: 160)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.quaternary))
            HStack {
                Footnote("스크립트는 Retouch의 권한으로 실행됩니다. 대상 앱마다 자동화 권한을 따로 묻습니다.")
                Spacer()
                Button("적용") { apply(text) }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text == initial)
            }
        }
        .onAppear { text = initial }
    }
}
