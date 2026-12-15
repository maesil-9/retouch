import AgentBridge
import AppKit
import GestureEngine
import RetouchConfig
import SwiftUI

/// 고급: 타이밍 매개변수, 디버그 기록, 설정 파일, 초기화, 제거
struct AdvancedPane: View {
    @Environment(AppState.self) private var state
    @State private var confirmReset = false
    @State private var confirmUninstall = false
    @State private var trashSettings = true
    @State private var uninstallLog: [String] = []
    @State private var uninstalling = false

    static let tccCommand = "tccutil reset Accessibility local.retouch.Retouch"

    var body: some View {
        @Bindable var state = state
        Form {
            if state.status?.configError != nil || state.configFileError != nil {
                Section {
                    if let e = state.status?.configError {
                        Callout(.danger, title: "코어가 설정 파일을 읽지 못했습니다", text: e)
                    }
                    if let e = state.configFileError, e != state.status?.configError {
                        Callout(.danger, title: "설정 파일 오류", text: e)
                    }
                    Footnote("깨진 설정 파일이면 마지막 정상 설정을 씁니다. 파일을 고치면 바로 다시 읽습니다.")
                }
            }

            Section {
                ForEach(ParamField.all) { f in
                    ParamRow(field: f)
                }
            } header: {
                HStack {
                    Text("타이밍 매개변수")
                    Spacer()
                    Button("기본값으로") { state.config.advanced.params = nil }
                        .controlSize(.small)
                        .disabled(state.config.advanced.params == nil)
                }
            } footer: {
                Footnote("모두 초기 추정치입니다. 감도 슬라이더는 이 값들을 한꺼번에 비례 조정하지만, 멈춤 시간(palmCover)과 ✓ 기준은 바꾸지 않습니다. 바꾼 값만 설정 파일에 남습니다.")
            }

            Section("디버그") {
                Toggle("디버그 기록", isOn: $state.config.advanced.debugLogging)
                Footnote("인식기 상태를 로그에 자세히 남깁니다. 버그를 신고할 때만 켜세요.")
                HStack {
                    Button("로그 폴더 열기") {
                        RetouchPaths.ensure()
                        NSWorkspace.shared.open(RetouchPaths.logs)
                    }
                    Button("녹화 폴더 열기") {
                        RetouchPaths.ensure()
                        NSWorkspace.shared.open(RetouchPaths.recordings)
                    }
                    Button("터치 시각화 열기") { WindowManager.shared.show(.visualizer) }
                }
            }

            Section {
                LabeledContent("위치") {
                    Text(RetouchPaths.config.path)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
                HStack {
                    Button("편집기에서 열기") { NSWorkspace.shared.open(RetouchPaths.config) }
                    Button("Finder에서 보기") { SystemLinks.reveal(RetouchPaths.config) }
                }
            } header: {
                Text("설정 파일")
            } footer: {
                Footnote("파일을 직접 고쳐도 바로 반영됩니다. 다만 에이전트 설정과 앱 실행, URL, 단축어, 스크립트 동작은 트랙패드에 ✓를 그려 확인해야 적용됩니다.")
            }

            Section("초기화") {
                LabeledContent("모든 설정을 기본값으로") {
                    Button("설정 초기화…", role: .destructive) { confirmReset = true }
                }
            }

            uninstallSection
        }
        .formStyle(.grouped)
        .confirmationDialog("모든 설정을 기본값으로 되돌릴까요?", isPresented: $confirmReset) {
            Button("초기화", role: .destructive) { state.resetConfig() }
        } message: {
            Text("제스처 동작, 앱별 설정, 에이전트 설정이 모두 기본값이 됩니다. 에이전트 설정 변경은 트랙패드 ✓로 확인해야 적용됩니다.")
        }
        .confirmationDialog("Retouch를 제거할까요?", isPresented: $confirmUninstall) {
            Button("제거", role: .destructive) { uninstall() }
        } message: {
            Text(uninstallSummary)
        }
    }

    // MARK: 제거

    @ViewBuilder private var uninstallSection: some View {
        Section {
            Footnote("로그인 항목(메뉴 막대 앱과 코어), Claude Code 훅, MCP 등록을 지우고, 설정 폴더를 휴지통으로 옮깁니다. 기록(~/Library/Logs/Retouch)은 남깁니다.")
            Toggle("설정 폴더도 휴지통으로 옮기기", isOn: $trashSettings)
            LabeledContent("설정 폴더") {
                Text(RetouchPaths.support.path).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            }
            if state.isFrozen {
                Callout(.warning, text: "에이전트가 멈춘 동안에는 제거할 수 없습니다. 먼저 트랙패드 ✓나 Touch ID로 재개하세요. 그대로 지우면 정지한 프로세스가 깨어나지 않습니다.")
            }
            LabeledContent("제거") {
                Button("Retouch 제거…", role: .destructive) { confirmUninstall = true }
                    .disabled(state.isFrozen || uninstalling)
            }
            if !uninstallLog.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(uninstallLog, id: \.self) { Text("• \($0)").font(.callout) }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("손쉬운 사용 권한은 터미널에서 아래 명령으로 지웁니다. 끝나면 Retouch.app을 휴지통으로 옮기세요.")
                    .font(.callout)
                HStack {
                    Text(Self.tccCommand)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                    Spacer()
                    Button("복사") { SystemLinks.copy(Self.tccCommand) }.controlSize(.small)
                }
                .padding(8)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }
            if !uninstallLog.isEmpty {
                Button("Retouch 메뉴 종료") { NSApp.terminate(nil) }
            }
        } header: {
            Text("제거")
        }
    }

    private var uninstallSummary: String {
        trashSettings
            ? String(localized: "로그인 항목, Claude Code 훅, MCP 등록을 지우고 코어를 멈춥니다. 설정 폴더를 휴지통으로 옮깁니다. 제스처와 에이전트 멈춤 기능이 모두 꺼집니다.")
            : String(localized: "로그인 항목, Claude Code 훅, MCP 등록을 지우고 코어를 멈춥니다. 제스처와 에이전트 멈춤 기능이 모두 꺼집니다.")
    }

    private func uninstall() {
        uninstalling = true
        let trash = trashSettings
        state.flushPendingSave()
        Task {
            // 명령을 띄우거나 파일을 고치는 일이라 주 스레드 밖에서 한다
            let integration = await Task.detached { () -> [String] in
                var log: [String] = []
                do { try ClaudeIntegration.uninstallHook(); log.append(String(localized: "Claude Code 훅을 지웠습니다")) } catch {
                    log.append(String(localized: "훅을 지우지 못했습니다: \(error.localizedDescription)"))
                }
                do { try ClaudeIntegration.uninstallMCP(); log.append(String(localized: "MCP 등록을 지웠습니다")) } catch {
                    log.append(String(localized: "MCP 등록을 지우지 못했습니다: \(error.localizedDescription)"))
                }
                return log
            }.value
            var log = integration
            do { try LoginItems.unregisterMainApp(); log.append(String(localized: "메뉴 막대 앱의 로그인 항목을 지웠습니다")) } catch {
                log.append(String(localized: "메뉴 막대 앱의 로그인 항목을 지우지 못했습니다: \(error.localizedDescription)"))
            }
            do { try LoginItems.unregisterCore(); log.append(String(localized: "코어를 멈추고 등록을 지웠습니다")) } catch {
                log.append(String(localized: "코어 등록을 지우지 못했습니다: \(error.localizedDescription)"))
            }
            if trash {
                do {
                    if FileManager.default.fileExists(atPath: RetouchPaths.support.path) {
                        try FileManager.default.trashItem(at: RetouchPaths.support, resultingItemURL: nil)
                    }
                    log.append(String(localized: "설정 폴더를 휴지통으로 옮겼습니다"))
                } catch {
                    log.append(String(localized: "설정 폴더를 옮기지 못했습니다: \(error.localizedDescription)"))
                }
            }
            log.append(String(localized: "남은 일: 손쉬운 사용 권한 지우기, Retouch.app을 휴지통으로 옮기기"))
            uninstallLog = log
            uninstalling = false
            state.refreshLoginItems()
            await state.refreshHookState()
        }
    }
}

/// 타이밍 매개변수 한 줄
struct ParamField: Identifiable {
    let id: String
    let label: String
    let unit: String
    let get: (Params) -> Double
    let set: (inout Params, Double) -> Void
    let step: Double

    static func ms(_ id: String, _ label: String, _ kp: WritableKeyPath<Params, Double>) -> ParamField {
        ParamField(id: id, label: label, unit: "ms", get: { ($0[keyPath: kp] * 1000).rounded() }, set: { $0[keyPath: kp] = $1 / 1000 }, step: 10)
    }

    static func mm(_ id: String, _ label: String, _ kp: WritableKeyPath<Params, Float>, unit: String = "mm") -> ParamField {
        ParamField(id: id, label: label, unit: unit, get: { Double($0[keyPath: kp]) }, set: { $0[keyPath: kp] = Float($1) }, step: 0.5)
    }

    static func count(_ id: String, _ label: String, _ kp: WritableKeyPath<Params, Int>) -> ParamField {
        ParamField(id: id, label: label, unit: "", get: { Double($0[keyPath: kp]) },
                   set: { $0[keyPath: kp] = Int($1.rounded()) }, step: 1)
    }

    static let all: [ParamField] = [
        .ms("fixStill", String(localized: "고정 손가락으로 인정하는 최소 정지 시간"), \.fixStill),
        .mm("fixDrift", String(localized: "고정 손가락이 움직여도 되는 범위"), \.fixDrift),
        .ms("tapMax", String(localized: "탭으로 인정하는 최대 접촉 시간"), \.tapMax),
        .mm("tapTravel", String(localized: "탭 중 허용 이동 거리"), \.tapTravel),
        .ms("doubleTapGap", String(localized: "두 번 탭 사이 최대 간격"), \.doubleTapGap),
        .mm("slideMin", String(localized: "밀기로 인정하는 최소 이동 거리"), \.slideMin),
        .mm("sideGap", String(localized: "고정 손가락과 탭 손가락의 최소 가로 간격"), \.sideGap),
        .ms("pointHold", String(localized: "세 손가락 길게 누르기로 인정하는 시간 (이거)"), \.pointHold),
        .ms("holdMin", String(localized: "네 손가락 길게 누르기로 인정하는 시간 (지켜보기)"), \.holdMin),
        .ms("palmCover", String(localized: "손바닥 덮기를 '멈춰'로 인정하는 시간"), \.palmCover),
        .ms("palmCoverBuiltin", String(localized: "내장 트랙패드에서 손 덮기를 '멈춰'로 인정하는 시간"), \.palmCoverBuiltin),
        .count("palmContactsBuiltin", String(localized: "내장 트랙패드에서 '멈춰'에 필요한 접촉 수"), \.palmContactsBuiltin),
        .mm("palmSpan", String(localized: "내장 트랙패드에서 한 손으로 보는 접촉들의 최대 폭"), \.palmSpan),
        .mm("edgeZone", String(localized: "손바닥으로 보고 무시하는 가장자리 폭 (기본값)"), \.edgeZone),
        .ms("gateHold", String(localized: "탭 클릭을 붙잡아 둘 수 있는 최대 시간"), \.gateHold),
        .ms("pressHold", String(localized: "누르기로 시작하는 제스처에서 누름을 붙잡는 최대 시간"), \.pressHold),
        .ms("together", String(localized: "손가락이 함께 닿은 것으로 보는 간격"), \.together),
        .ms("liftTogether", String(localized: "손가락을 함께 뗀 것으로 보는 간격"), \.liftTogether),
        .mm("drawSpread", String(localized: "그리기 자세의 최소 손가락 간격"), \.drawSpread),
        .mm("drawStart", String(localized: "그리기로 인정하는 최소 이동"), \.drawStart),
        .mm("palmSize", String(localized: "손바닥으로 보는 접촉 크기"), \.palmSize, unit: ""),
        .mm("palmMajor", String(localized: "손바닥으로 보는 접촉 장축"), \.palmMajor),
        .mm("rightEdge", String(localized: "그리기에서 빼는 오른쪽 가장자리 폭"), \.rightEdge),
    ]
}

struct ParamRow: View {
    @Environment(AppState.self) private var state
    let field: ParamField

    private var defaultValue: Double { field.get(Params()) }

    private var binding: Binding<Double> {
        Binding(get: { field.get(state.config.advanced.params ?? Params()) }, set: { v in
            var p = state.config.advanced.params ?? Params()
            field.set(&p, max(0, v))
            state.config.advanced.params = p == Params() ? nil : p
        })
    }

    var body: some View {
        LabeledContent {
            HStack(spacing: 6) {
                if binding.wrappedValue != defaultValue {
                    Text("기본 \(format(defaultValue))").font(.caption).foregroundStyle(.orange)
                }
                TextField(field.id, value: binding, format: .number.precision(.fractionLength(0...2)))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 70)
                Stepper(field.label, value: binding, step: field.step)
                    .labelsHidden()
                Text(field.unit).foregroundStyle(.secondary).frame(width: 24, alignment: .leading)
            }
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(field.label)
                Text(field.id).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            }
        }
    }

    private func format(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
    }
}
