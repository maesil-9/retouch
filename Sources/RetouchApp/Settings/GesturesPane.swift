import CoreFoundation
import GestureEngine
import RetouchConfig
import RetouchIPC
import SwiftUI

/// 트랙패드와 Magic Mouse 제스처 목록. 줄을 누르면 아래에 동작과 앱별 재정의가 열린다.
struct GestureListPane: View {
    @Environment(AppState.self) private var state
    let family: GestureFamily
    @State private var selected: GestureID?

    var body: some View {
        @Bindable var state = state
        Form {
            Section {
                Toggle(family == .trackpad ? "트랙패드 제스처 켜기" : "Magic Mouse 제스처 켜기", isOn: deviceBinding)
                if !connected.isEmpty {
                    LabeledContent("연결된 장치") {
                        Text(verbatim: connected.map { DeviceKind.displayName(kind: $0.kind, name: $0.name) }.joined(separator: ", "))
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Footnote("줄을 누르면 동작을 바꿀 수 있습니다. 앱마다 다르게 하려면 앱별 설정을 쓰세요.")
            }

            Section("제스처") {
                ForEach(family.gestures) { info in
                    GestureRow(info: info, expanded: selected == info.id) {
                        withAnimation(.snappy(duration: 0.2)) { selected = selected == info.id ? nil : info.id }
                    }
                    if selected == info.id {
                        GestureDetail(info: info, allowsSensitive: false)
                            .id(info.id)
                    }
                }
            }
            .disabled(!deviceBinding.wrappedValue)

            if family == .trackpad {
                ConflictSection()
            }
        }
        .formStyle(.grouped)
    }

    private var deviceBinding: Binding<Bool> {
        family == .trackpad
            ? Binding(get: { state.config.devices.trackpad }, set: { state.config.devices.trackpad = $0 })
            : Binding(get: { state.config.devices.magicMouse }, set: { state.config.devices.magicMouse = $0 })
    }

    private var connected: [DeviceStatus] {
        (state.status?.devices ?? []).filter { d in
            let isMouse = d.kind == DeviceKind.magicMouse.rawValue
            return family == .magicMouse ? isMouse : !isMouse
        }
    }
}

/// 제스처 한 줄: 그림, 이름, 손동작, 설명, 지금 동작, 켜기 스위치
struct GestureRow: View {
    @Environment(AppState.self) private var state
    let info: GestureInfo
    var expanded: Bool
    var onTap: () -> Void

    var body: some View {
        let enabled = state.gestureEnabledBinding(info.id).binding
        HStack(alignment: .top, spacing: 10) {
            GestureIcon(raw: info.id.raw, tint: enabled.wrappedValue ? info.family.tint : .gray)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(info.name).fontWeight(.medium)
                    // 동작 이름이 제스처 이름과 같으면 두 번 쓰지 않는다
                    let summary = state.config.action(for: info.id)?.summary ?? String(localized: "없음")
                    if summary != info.name {
                        Text("→ \(summary)")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    if !state.appOverrideSummary(info.id).isEmpty {
                        Image(systemName: "square.grid.2x2").font(.caption2).foregroundStyle(.secondary)
                            .help("앱별 설정이 있습니다")
                    }
                }
                Text(info.how).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let note = info.note {
                    Label(note, systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .padding(.top, 4)
            Toggle(info.name, isOn: enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }
}

/// 고른 제스처의 동작 편집과 앱별 재정의 요약
struct GestureDetail: View {
    @Environment(AppState.self) private var state
    let info: GestureInfo
    var allowsSensitive: Bool
    var indent: CGFloat = 36

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ActionEditor(action: state.gestureActionBinding(info.id).binding, allowsSensitive: allowsSensitive)
            if let def = info.defaultSemantic.flatMap(Semantic.init(rawValue:)) {
                HStack {
                    Text("기본 동작: \(def.name)").font(.caption).foregroundStyle(.secondary)
                    if state.config.action(for: info.id) != .semantic(def) {
                        Button("기본값으로") { state.gestureActionBinding(info.id).set(.semantic(def)) }
                            .controlSize(.small)
                    }
                }
            }
            let overrides = state.appOverrideSummary(info.id)
            HStack(alignment: .firstTextBaseline) {
                Text("앱별 재정의").font(.callout)
                Text(overrides.isEmpty ? String(localized: "없음") : overrides.joined(separator: ", "))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("앱별 설정…") { state.settingsPane = .apps }
                    .controlSize(.small)
            }
        }
        .padding(.leading, indent)
        .padding(.vertical, 4)
    }
}

/// macOS 트랙패드 설정과 겹치는 제스처 점검 (읽기만 한다)
struct ConflictSection: View {
    @Environment(AppState.self) private var state
    @State private var token = 0

    var body: some View {
        let conflicts = currentConflicts
        Section {
            if conflicts.isEmpty {
                Label("macOS 트랙패드 설정과 겹치는 제스처가 없습니다", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
            ForEach(conflicts) { c in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(GestureCatalog.info(c.gesture)?.name ?? c.gesture.raw).fontWeight(.medium)
                        Text("↔︎ \(c.system)").foregroundStyle(.secondary)
                    }
                    Text(c.advice).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            if SystemPrefs.tapToClick {
                Footnote("탭하여 클릭하기가 켜져 있습니다. 한 손가락을 올려 둔 채 탭하면 macOS가 클릭도 보내는데, 제스처로 인식하면 Retouch가 그 클릭을 버립니다.")
            }
            HStack {
                Button("트랙패드 설정 열기") { SystemLinks.trackpad() }
                Button("다시 점검") { TrackpadPrefs.synchronize(); token += 1 }
            }
        } header: {
            if conflicts.isEmpty {
                Text("충돌 점검")
            } else {
                Text("충돌 점검 (\(conflicts.count)개 겹침)")
            }
        } footer: {
            Footnote("macOS 트랙패드 설정을 읽기만 하고 바꾸지는 않습니다.")
        }
    }

    private var currentConflicts: [Conflict] {
        _ = token
        return SystemPrefs.conflicts(state.config)
    }
}

enum TrackpadPrefs {
    /// 시스템 설정에서 바꾼 값을 다시 읽도록 캐시를 비운다
    static func synchronize() {
        for d in ["com.apple.AppleMultitouchTrackpad", "com.apple.driver.AppleBluetoothMultitouch.trackpad"] {
            CFPreferencesSynchronize(d as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
    }
}
