import GestureEngine
import RetouchConfig
import SwiftUI

/// 문자 인식: A–Z와 방향 획. 칸을 누르면 아래에서 동작을 바꾼다.
struct CharactersPane: View {
    @Environment(AppState.self) private var state
    @State private var selected: GestureID?
    @State private var handwriting = HandwritingModel()

    private let columns = [GridItem(.adaptive(minimum: 64, maximum: 90), spacing: 8)]

    var body: some View {
        @Bindable var state = state
        Form {
            Section {
                Toggle("문자 인식 켜기", isOn: $state.config.drawing.enabled)
                Toggle("그리는 궤적 보기", isOn: $state.config.drawing.showTrail)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("인식 기준")
                        Spacer()
                        Text(String(format: "%.2f", state.config.drawing.minScore)).monospacedDigit().foregroundStyle(.secondary)
                        Button("기본값") { state.config.drawing.minScore = DrawingSettings().minScore }
                            .controlSize(.small)
                            .disabled(state.config.drawing.minScore == DrawingSettings().minScore)
                    }
                    Slider(value: $state.config.drawing.minScore, in: 0.6...0.95, step: 0.01) {
                        Text("인식 기준")
                    } minimumValueLabel: {
                        Text("너그럽게").font(.caption)
                    } maximumValueLabel: {
                        Text("엄격하게").font(.caption)
                    }
                    .labelsHidden()
                }
                Footnote("기준을 높이면 애매한 글씨는 실행하지 않습니다. ✓는 승인에 쓰이므로 이 값을 낮춰도 0.82 밑으로 내려가지 않고, 첫 팔이 아주 짧은 ✓는 0.88을 씁니다.")
            } footer: {
                Footnote("트랙패드에서는 검지와 약지(또는 벌린 검지와 중지) 두 손가락으로 그립니다. Magic Mouse에서는 오른쪽 절반을 검지와 중지로 누른 채 끕니다. 오른쪽 가장자리에서 시작한 움직임은 알림 센터와 겹치지 않게 빼고 봅니다.")
            }

            Section {
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(GestureCatalog.characters) { info in
                        CharCell(info: info, selected: selected == info.id, trained: handwriting.count(info.id.raw))
                            .onTapGesture {
                                withAnimation(.snappy(duration: 0.15)) { selected = selected == info.id ? nil : info.id }
                            }
                    }
                    ForEach(agentTemplates) { info in
                        AgentCharCell(info: info, selected: selected == info.id, trained: handwriting.count(info.id.raw))
                            .onTapGesture {
                                withAnimation(.snappy(duration: 0.15)) { selected = selected == info.id ? nil : info.id }
                            }
                    }
                }
                .padding(.vertical, 4)
                .disabled(!state.config.drawing.enabled)
            } header: {
                Text("글자와 획")
            } footer: {
                Footnote("붉은 칸은 동작이 있는 글자와 획, 파란 칸은 에이전트 제스처용입니다. 칸을 누르면 그리는 법을 보고 내 글씨를 학습시킬 수 있습니다. 에이전트 칸의 동작은 바꿀 수 없습니다. I는 아래로 긋기가, 한 획으로 그린 X는 ✗(거부)가 대신하므로 따로 칸이 없습니다.")
            }

            if let id = selected, let info = GestureCatalog.info(id) {
                Section(info.name) {
                    if info.id.raw.hasPrefix("agent.") {
                        Text(info.how).font(.callout).foregroundStyle(.secondary)
                    } else {
                        Toggle("켜기", isOn: state.gestureEnabledBinding(id).binding)
                        Text(info.how).font(.callout).foregroundStyle(.secondary)
                        GestureDetail(info: info, allowsSensitive: true, indent: 0)
                            .id(id)
                    }
                    HandwritingRows(id: id.raw, model: handwriting)
                        .id("hw-\(id.raw)")
                }
            }

            Section {
                Callout(.info, text: "앱 실행, URL, 단축어, AppleScript 동작은 저장한 뒤 트랙패드에 ✓를 그려 확인해야 적용됩니다. 에이전트가 설정 파일에 스크립트를 넣어 Retouch의 권한으로 실행시키는 일을 막기 위해서입니다.")
            }
        }
        .formStyle(.grouped)
        .task { await handwriting.load() }
    }

    private var agentTemplates: [GestureInfo] {
        GestureCatalog.agent.filter { [GestureIDs.check, GestureIDs.cross, GestureIDs.question, GestureIDs.rect].contains($0.id) }
    }
}

enum CharGlyph {
    static func glyph(_ id: GestureID) -> String {
        let r = id.raw
        if r.hasPrefix("char.") { return String(r.dropFirst(5)) }
        switch r {
        case GestureIDs.strokeUp.raw: return "↑"
        case GestureIDs.strokeDown.raw: return "↓"
        case GestureIDs.strokeLeft.raw: return "←"
        case GestureIDs.strokeRight.raw: return "→"
        case GestureIDs.strokeSlashUp.raw: return "↗"
        case GestureIDs.strokeSlashDown.raw: return "↙"
        case GestureIDs.check.raw: return "✓"
        case GestureIDs.cross.raw: return "✗"
        case GestureIDs.question.raw: return "?"
        case GestureIDs.rect.raw: return "□"
        default: return "•"
        }
    }
}

struct CharCell: View {
    @Environment(AppState.self) private var state
    let info: GestureInfo
    var selected: Bool
    var trained = 0

    var body: some View {
        let enabled = state.config.isEnabled(info.id)
        let action = state.config.action(for: info.id)
        let hasAction = enabled && !(action?.isNone ?? true)
        VStack(spacing: 2) {
            Text(CharGlyph.glyph(info.id))
                .font(.system(size: 20, weight: .semibold, design: .rounded))
            Text(enabled ? (action?.summary ?? String(localized: "없음")) : String(localized: "꺼짐"))
                .font(.system(size: 9))
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(.secondary)
            if action?.isSensitive == true {
                Image(systemName: "checkmark.shield").font(.system(size: 9)).foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 56)
        .padding(.horizontal, 4)
        .background(hasAction ? Color.red.opacity(0.14) : Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
        .overlay(alignment: .topTrailing) { TrainedBadge(count: trained) }
        .opacity(enabled ? 1 : 0.55)
        .contentShape(Rectangle())
        .help("\(info.name): \(info.how)")
    }
}

struct AgentCharCell: View {
    let info: GestureInfo
    var selected = false
    var trained = 0

    var body: some View {
        VStack(spacing: 2) {
            Text(CharGlyph.glyph(info.id))
                .font(.system(size: 20, weight: .semibold, design: .rounded))
            Text(info.name)
                .font(.system(size: 9))
                .lineLimit(1)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 56)
        .padding(.horizontal, 4)
        .background(Color.blue.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
        .overlay(alignment: .topTrailing) { TrainedBadge(count: trained) }
        .contentShape(Rectangle())
        .help("\(info.name): \(info.how). 에이전트 설정에서 다룹니다")
    }
}

/// 내 글씨를 학습시킨 칸의 표시
struct TrainedBadge: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Image(systemName: "pencil.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(Color.accentColor)
                .padding(3)
                .help(String(localized: "내 글씨 \(count)개"))
        }
    }
}
