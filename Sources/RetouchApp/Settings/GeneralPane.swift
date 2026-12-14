import GestureEngine
import RetouchConfig
import RetouchIPC
import SwiftUI

struct GeneralPane: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        Form {
            Section {
                Toggle("제스처 켜기", isOn: Binding(get: { state.isEnabled }, set: { state.setEnabled($0) }))
                if let until = state.pausedUntil {
                    LabeledContent("일시 정지 중") {
                        HStack {
                            Text("\(Fmt.time(until))까지").foregroundStyle(.secondary)
                            Button("풀기") { state.resumeFromPause() }
                        }
                    }
                } else {
                    LabeledContent("일시 정지") {
                        Button("1시간 동안 일시 정지") { state.pauseOneHour() }
                            .disabled(!state.coreReachable || !state.isEnabled)
                    }
                    LabeledContent("모두 끄기") {
                        Button("Retouch 끄기") { state.quitRetouch() }
                    }
                }
            } footer: {
                Footnote("제스처 켜기를 끄거나 일시 정지해도 고전 제스처만 멈춥니다. 에이전트 안전 기능은 그대로 동작합니다. Retouch 끄기는 안전 기능까지 모두 끄며, 안전 기능이 켜져 있으면 트랙패드에 ✓를 그려 확인합니다.")
            }

            Section {
                Picker("언어", selection: Binding(get: { state.language }, set: { state.setLanguage($0) })) {
                    Text("시스템 설정 따르기").tag(AppLanguage.system)
                    Text(verbatim: "한국어").tag(AppLanguage.korean)
                    Text(verbatim: "English").tag(AppLanguage.english)
                }
                if state.languageNeedsRelaunch {
                    HStack {
                        Text("Retouch를 다시 시작하면 바뀝니다").font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button("지금 다시 시작") { state.relaunchForLanguage() }
                            .disabled(state.isFrozen)
                    }
                }
            }

            Section("시작") {
                Toggle("로그인할 때 열기", isOn: Binding(get: { state.openAtLogin }, set: { state.setOpenAtLogin($0) }))
                LabeledContent("제스처 코어") {
                    HStack {
                        StatusDot(ok: state.coreReachable, text: coreText, warn: !state.didFirstPoll)
                        if !state.coreReachable && state.coreAgent != .requiresApproval {
                            Button("시작") { state.startCore() }
                        }
                    }
                }
                if state.coreAgent == .requiresApproval {
                    Callout(.warning, title: "시스템 설정에서 허용해야 합니다") {
                        Text("시스템 설정 > 일반 > 로그인 항목에서 Retouch를 켜세요.")
                        Button("로그인 항목 설정 열기…") { LoginItems.openSystemSettings() }
                    }
                }
                if let e = state.loginError {
                    Text(e).font(.caption).foregroundStyle(.red)
                }
                Footnote("제스처는 화면 없는 코어가 처리합니다. 코어가 도는 동안에는 메뉴 막대 아이콘이 보이고, 코어가 죽으면 바로 다시 뜹니다. 아이콘이 보이지 않으면 노치에 가렸거나 시스템 설정 > 메뉴 막대에서 꺼져 있을 수 있습니다. 그래도 Retouch 앱을 열면 이 창이 열리고, 여기서 끌 수 있습니다. 다시 켜려면 Retouch 앱을 여세요.")
            }

            Section("권한") {
                LabeledContent("손쉬운 사용") {
                    StatusDot(ok: axTrusted, text: axTrusted ? "허용됨" : "허용 필요")
                }
                if !axTrusted {
                    HStack {
                        Button("허용 요청") { AXHelper.prompt() }
                        Button("시스템 설정 열기") { SystemLinks.accessibility() }
                    }
                }
                if let s = state.status, s.axTrusted {
                    LabeledContent("이벤트 탭") {
                        StatusDot(ok: s.eventTapActive, text: s.eventTapActive ? "동작 중" : "꺼짐, 다시 켜는 중")
                    }
                }
                Footnote("필요한 권한은 손쉬운 사용 하나입니다. 메뉴 막대 앱과 코어는 같은 항목을 씁니다. 입력 모니터링은 묻지 않습니다.")
            }

            Section("인식") {
                Toggle("인식 결과 HUD 보기", isOn: $state.config.hud)
                Footnote("인식하는 순간 커서 옆에 0.6초 동안 제스처 이름을 띄웁니다. 잘못 인식했을 때 바로 알 수 있습니다.")
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("감도")
                        Spacer()
                        Text("\(state.config.sensitivity, specifier: "%.2f")배")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Button("기본값") { state.config.sensitivity = 1.0 }
                            .controlSize(.small)
                            .disabled(state.config.sensitivity == 1.0)
                    }
                    Slider(value: $state.config.sensitivity, in: 0.5...2.0, step: 0.05) {
                        Text("감도")
                    } minimumValueLabel: {
                        Text("엄격하게").font(.caption)
                    } maximumValueLabel: {
                        Text("쉽게").font(.caption)
                    }
                    .labelsHidden()
                }
                Footnote("타이밍 값을 한꺼번에 비례 조정합니다. 멈춤과 승인 기준은 바뀌지 않습니다.")
            }

            Section("장치") {
                Toggle("트랙패드 (내장, Magic Trackpad)", isOn: $state.config.devices.trackpad)
                Toggle("Magic Mouse", isOn: $state.config.devices.magicMouse)
                if let devices = state.status?.devices, !devices.isEmpty {
                    ForEach(devices) { d in DeviceRow(device: d) }
                } else {
                    Footnote(state.coreReachable ? "연결된 멀티터치 장치가 없습니다." : "코어에 연결되면 연결된 장치가 여기에 보입니다.")
                }
            }

            Section("안내") {
                LabeledContent("첫 실행 안내") {
                    Button("다시 보기") { WindowManager.shared.show(.onboarding) }
                }
                if !JitouchDetector.installedPaths.isEmpty || JitouchDetector.isRunning {
                    JitouchCallout()
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { state.refreshLoginItems() }
    }

    private var axTrusted: Bool { state.status?.axTrusted ?? state.axTrusted }

    private var coreText: String {
        if !state.didFirstPoll { return String(localized: "확인 중") }
        if let s = state.status { return String(localized: "실행 중 (pid \(String(s.pid)), \(s.version))") }
        return String(localized: "실행 중이 아님 · \(state.coreAgent.text)")
    }
}

/// 연결된 장치 한 줄과 가장자리 무시 폭
struct DeviceRow: View {
    @Environment(AppState.self) private var state
    let device: DeviceStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: device.kind == DeviceKind.magicMouse.rawValue ? "magicmouse" : "rectangle.and.hand.point.up.left")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: DeviceKind.displayName(kind: device.kind, name: device.name))
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                StatusDot(ok: device.alive, text: device.alive ? "동작 중" : "응답 없음")
            }
            if device.kind != DeviceKind.magicMouse.rawValue {
                Stepper(value: edgeBinding, in: 0...40, step: 1) {
                    Text("가장자리 무시 폭: \(Int(edgeBinding.wrappedValue))mm")
                        .font(.callout)
                }
            }
        }
    }

    private var kindName: String { DeviceKind.title(device.kind) }

    private var detail: String {
        var parts = [kindName, device.transport]
        if device.surfaceMM.count == 2 {
            parts.append(String(format: "%.0f × %.0f mm", device.surfaceMM[0], device.surfaceMM[1]))
        }
        parts.append("Family \(device.familyID)")
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var defaultEdge: Float { (state.config.advanced.params ?? Params()).edgeZone }

    private var edgeBinding: Binding<Float> {
        Binding(get: { state.config.devices.edgeZone[device.id] ?? defaultEdge }, set: { v in
            state.config.devices.edgeZone[device.id] = v == defaultEdge ? nil : v
        })
    }
}

/// 원본 jitouch가 함께 깔려 있을 때의 안내
struct JitouchCallout: View {
    var body: some View {
        Callout(.warning, title: "원본 jitouch가 설치되어 있습니다") {
            Text(JitouchDetector.launchAgentPath == nil
                 ? "두 앱이 함께 돌면 제스처가 두 번 실행됩니다. jitouch 환경설정에서 jitouch를 끄세요."
                 : "두 앱이 함께 돌면 제스처가 두 번 실행됩니다. jitouch 환경설정에서 끄거나, 터미널에서 아래 명령으로 LaunchAgent를 내리세요.")
            ForEach(JitouchDetector.installedPaths, id: \.self) { p in
                HStack {
                    Text(p).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    Button("Finder에서 보기") { SystemLinks.reveal(URL(fileURLWithPath: p)) }.controlSize(.small)
                }
            }
            if let plist = JitouchDetector.launchAgentPath {
                let cmd = "launchctl bootout gui/$(id -u) \"\(plist)\""
                HStack {
                    Text(cmd).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    Button("복사") { SystemLinks.copy(cmd) }.controlSize(.small)
                }
            }
            if JitouchDetector.isRunning {
                Text("지금 jitouch가 실행 중입니다.").font(.caption).foregroundStyle(.orange)
            }
        }
    }
}

extension DeviceKind {
    var title: String {
        switch self {
        case .builtinTrackpad: String(localized: "내장 트랙패드")
        case .magicTrackpad: "Magic Trackpad"
        case .magicMouse: "Magic Mouse"
        case .otherTrackpad: String(localized: "새 장치")
        }
    }

    static func title(_ raw: String) -> String { DeviceKind(rawValue: raw)?.title ?? raw }

    /// 화면에 보일 장치 이름. 코어가 보낸 이름은 코어의 언어이므로, 아는 종류면 이 앱의 언어로 다시 짓는다
    static func displayName(kind: String, name: String) -> String {
        DeviceKind(rawValue: kind)?.title ?? (name.isEmpty ? kind : name)
    }
}
