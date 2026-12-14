import GestureEngine
import RetouchConfig
import SwiftUI

/// 앱별 설정: 번들 id마다 제스처 끄기(disabled)와 동작 바꾸기(overrides)
struct AppsPane: View {
    @Environment(AppState.self) private var state
    @State private var selected: String?
    @State private var confirmRemove = false

    var body: some View {
        Form {
            Section {
                if bundles.isEmpty {
                    Text("앱별 설정이 없습니다").foregroundStyle(.secondary)
                }
                ForEach(bundles, id: \.self) { b in
                    HStack {
                        AppLabel(bundleID: b)
                        Spacer()
                        Text(summary(b)).font(.callout).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 2)
                    .padding(.horizontal, 4)
                    .background(selected == b ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                    .onTapGesture { selected = selected == b ? nil : b }
                }
                HStack {
                    Button("앱 추가…") {
                        for b in AppPicker.pickBundleIDs() { addApp(b) }
                    }
                    Menu("실행 중인 앱에서 추가") {
                        ForEach(AppInfo.runningApps, id: \.bundleID) { app in
                            Button(app.name) { addApp(app.bundleID) }
                                .disabled(state.config.apps[app.bundleID] != nil)
                        }
                    }
                    .fixedSize()
                }
            } header: {
                Text("앱")
            } footer: {
                Footnote("앱마다 제스처를 끄거나 동작을 바꿀 수 있습니다. 앱은 번들 id로 구분합니다. 에이전트 제스처는 앱별로 끌 수 없습니다.")
            }

            if let b = selected, state.config.apps[b] != nil {
                AppDetail(bundleID: b)
                    .id(b)
                Section {
                    Button("이 앱의 설정 지우기", role: .destructive) { confirmRemove = true }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("\(selected.map(AppInfo.name) ?? "")의 앱별 설정을 지울까요?", isPresented: $confirmRemove) {
            Button("지우기", role: .destructive) {
                if let b = selected { state.config.apps[b] = nil }
                selected = nil
            }
        }
    }

    private var bundles: [String] {
        state.config.apps.keys.sorted { AppInfo.name($0).localizedCompare(AppInfo.name($1)) == .orderedAscending }
    }

    private func addApp(_ b: String) {
        if state.config.apps[b] == nil { state.config.apps[b] = AppSetting() }
        selected = b
    }

    private func summary(_ b: String) -> String {
        guard let s = state.config.apps[b] else { return "" }
        var parts: [String] = []
        if s.disabled.contains("*") { parts.append(String(localized: "모두 끔")) }
        let off = s.disabled.filter { $0 != "*" }.count
        if off > 0 { parts.append(String(localized: "\(off)개 끔")) }
        if !s.overrides.isEmpty { parts.append(String(localized: "\(s.overrides.count)개 바꿈")) }
        return parts.isEmpty ? String(localized: "설정 없음") : parts.joined(separator: ", ")
    }
}

/// 앱 하나의 설정
struct AppDetail: View {
    @Environment(AppState.self) private var state
    let bundleID: String

    private var setting: AppSetting { state.config.apps[bundleID] ?? AppSetting() }

    var body: some View {
        allSection
        disabledSection
        overridesSection
    }

    private var allSection: some View {
        Section {
            Toggle("이 앱에서 모든 고전 제스처 끄기", isOn: Binding(get: { setting.disabled.contains("*") }, set: { on in
                update { s in
                    s.disabled.removeAll { $0 == "*" }
                    if on { s.disabled.insert("*", at: 0) }
                }
            }))
            Footnote("트랙패드, Magic Mouse, 문자 인식 제스처를 이 앱에서 모두 끕니다. 에이전트 제스처는 그대로입니다.")
        } header: {
            AppLabel(bundleID: bundleID)
        }
    }

    private var disabledSection: some View {
        Section("끈 제스처") {
            let off = setting.disabled.filter { $0 != "*" }
            if off.isEmpty { Text("없음").foregroundStyle(.secondary) }
            ForEach(off, id: \.self) { id in
                HStack {
                    gestureLabel(id)
                    Spacer()
                    Button {
                        update { s in s.disabled.removeAll { $0 == id } }
                    } label: {
                        Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("다시 켜기")
                }
            }
            GesturePickerMenu(title: "끌 제스처 추가", excluded: Set(off)) { id in
                update { s in if !s.disabled.contains(id) { s.disabled.append(id) } }
            }
            .disabled(setting.disabled.contains("*"))
        }
    }

    private var overridesSection: some View {
        Section("동작 바꾸기") {
            let keys = setting.overrides.keys.sorted()
            if keys.isEmpty { Text("없음").foregroundStyle(.secondary) }
            ForEach(keys, id: \.self) { key in
                let id = GestureID(key)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        gestureLabel(id)
                        Spacer()
                        Text("기본: \(state.config.action(for: id)?.summary ?? String(localized: "없음"))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button {
                            update { s in s.overrides[key] = nil }
                        } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help("재정의 지우기")
                    }
                    ActionEditor(action: Binding(get: { setting.overrides[key] ?? ActionSpec.none }, set: { a in update { s in s.overrides[key] = a } }),
                                 allowsSensitive: GestureCatalog.info(id)?.family == .character)
                        .padding(.leading, 36)
                }
                .padding(.vertical, 2)
            }
            GesturePickerMenu(title: "동작 바꿀 제스처 추가", excluded: Set(keys.map { GestureID($0) })) { id in
                update { s in
                    if s.overrides[id.raw] == nil { s.overrides[id.raw] = state.config.action(for: id) ?? ActionSpec.none }
                }
            }
        }
    }

    private func update(_ f: (inout AppSetting) -> Void) {
        var s = setting
        f(&s)
        state.config.apps[bundleID] = s
    }

    @ViewBuilder private func gestureLabel(_ id: GestureID) -> some View {
        let info = GestureCatalog.info(id)
        HStack(spacing: 8) {
            GestureIcon(raw: id.raw, tint: info?.family.tint ?? .gray)
            VStack(alignment: .leading, spacing: 1) {
                Text(info?.name ?? id.raw)
                Text(info?.family.title ?? String(localized: "알 수 없는 제스처")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// 고전 제스처를 장치별 하위 메뉴로 고르기
struct GesturePickerMenu: View {
    var title: LocalizedStringKey
    var excluded: Set<GestureID>
    var pick: (GestureID) -> Void

    var body: some View {
        Menu(title) {
            ForEach(GestureFamily.classic, id: \.self) { fam in
                Menu(fam.title) {
                    ForEach(fam.gestures) { info in
                        Button(fam == .character ? "\(CharGlyph.glyph(info.id))  \(info.name)" : info.name) { pick(info.id) }
                            .disabled(excluded.contains(info.id))
                    }
                }
            }
        }
        .fixedSize()
    }
}
