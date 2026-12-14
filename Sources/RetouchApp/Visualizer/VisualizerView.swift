import AppKit
import GestureEngine
import Observation
import RetouchConfig
import RetouchIPC
import SwiftUI

/// 터치 시각화 창의 상태. 창이 열려 있는 동안만 코어에 30Hz로 묻는다.
@MainActor
@Observable
final class VisualizerModel {
    var snapshot: VisualizerSnapshot?
    var error: String?
    var isRecording = false
    var recordingPath: String?
    var savedPath: String?
    var expect = ""
    var note = ""
    var busy = false

    func run() async {
        while !Task.isCancelled {
            do {
                let r = try await CoreClient.shared.request(.visualizer, timeout: 0.5)
                switch r {
                case .visualizer(let s):
                    snapshot = s
                    error = nil
                case .error(let msg):
                    error = msg
                default:
                    break
                }
                try? await Task.sleep(for: .milliseconds(33))
            } catch {
                self.error = String(localized: "코어에 연결할 수 없습니다")
                snapshot = nil
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func startRecording() async {
        busy = true
        defer { busy = false }
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let r = try await CoreClient.shared.request(.startRecording(expect: expect.isEmpty ? [] : [expect],
                                                                         note: trimmed.isEmpty ? nil : trimmed), timeout: 3)
            switch r {
            case .recording(let path): isRecording = true; recordingPath = path; savedPath = nil
            case .ok: isRecording = true; recordingPath = nil; savedPath = nil
            case .error(let msg): error = msg
            default: break
            }
        } catch {
            self.error = String(localized: "녹화를 시작하지 못했습니다: \(error.localizedDescription)")
        }
    }

    func stopRecording() async {
        busy = true
        defer { busy = false }
        do {
            let r = try await CoreClient.shared.request(.stopRecording, timeout: 5)
            switch r {
            case .recording(let path): isRecording = false; savedPath = path ?? recordingPath; recordingPath = nil
            case .ok: isRecording = false; savedPath = recordingPath; recordingPath = nil
            case .error(let msg): error = msg
            default: break
            }
        } catch {
            self.error = String(localized: "녹화를 멈추지 못했습니다: \(error.localizedDescription)")
        }
    }
}

/// 개발자 도구: 실시간 접촉 점, id, 인식 결과와 힌트, 녹화
struct VisualizerView: View {
    @Environment(AppState.self) private var state
    @State private var model = VisualizerModel()

    var body: some View {
        HStack(spacing: 0) {
            devicesArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            sidePanel
                .frame(width: 300)
        }
        .frame(minWidth: 760, minHeight: 460)
        .task { await model.run() }
        .onAppear {
            if let p = state.status?.recording {
                model.isRecording = true
                model.recordingPath = p
            }
        }
    }

    // MARK: 장치

    @ViewBuilder private var devicesArea: some View {
        if let devices = model.snapshot?.devices, !devices.isEmpty {
            GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 18) {
                        ForEach(devices, id: \.id) { d in
                            DeviceSurface(device: d)
                                .frame(maxWidth: min(geo.size.width - 40, 720))
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity)
                }
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "rectangle.and.hand.point.up.left")
                    .font(.system(size: 40))
                    .foregroundStyle(.tertiary)
                Text(model.error ?? (model.snapshot == nil ? String(localized: "코어에 묻는 중…") : String(localized: "연결된 멀티터치 장치가 없습니다")))
                    .foregroundStyle(.secondary)
                if model.error != nil && !state.coreReachable {
                    Button("코어 시작") { state.startCore() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: 오른쪽

    private var sidePanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            GroupBox("인식기 힌트") {
                let hints = model.snapshot?.hints ?? []
                VStack(alignment: .leading, spacing: 2) {
                    if hints.isEmpty { Text("없음").foregroundStyle(.secondary) }
                    ForEach(Array(hints.enumerated()), id: \.offset) { _, h in
                        Text(h).font(.system(.caption, design: .monospaced))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding([.horizontal, .top], 12)

            GroupBox("최근 인식") {
                let events = Array((model.snapshot?.events ?? []).reversed())
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        if events.isEmpty { Text("없음").foregroundStyle(.secondary) }
                        ForEach(Array(events.enumerated()), id: \.offset) { i, e in
                            Text(e)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(i == 0 ? .primary : .secondary)
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding([.horizontal, .top], 12)
            .frame(maxHeight: .infinity)

            recordingBox
                .padding(12)
        }
        .background(Color.secondary.opacity(0.04))
    }

    private var recordingBox: some View {
        GroupBox("녹화") {
            VStack(alignment: .leading, spacing: 8) {
                Picker("기대 제스처", selection: $model.expect) {
                    Text("없음 (일상 사용 녹화)").tag("")
                    ForEach(GestureFamily.allCases, id: \.self) { fam in
                        Section(fam.title) {
                            ForEach(fam.gestures) { info in
                                Text(fam == .character ? "\(CharGlyph.glyph(info.id))  \(info.name)" : info.name).tag(info.id.raw)
                            }
                        }
                    }
                }
                .disabled(model.isRecording)
                TextField("메모", text: $model.note, prompt: Text("예: 왼손, 빠르게"))
                    .disabled(model.isRecording)
                HStack {
                    if model.isRecording {
                        Button {
                            Task { await model.stopRecording() }
                        } label: {
                            Label("녹화 중지", systemImage: "stop.fill")
                        }
                        .tint(.red)
                        .buttonStyle(.borderedProminent)
                        Circle().fill(.red).frame(width: 8, height: 8)
                        Text("녹화 중").font(.caption).foregroundStyle(.red)
                    } else {
                        Button {
                            Task { await model.startRecording() }
                        } label: {
                            Label("녹화 시작", systemImage: "record.circle")
                        }
                        .disabled(!state.coreReachable)
                    }
                    Spacer()
                    if model.busy { ProgressView().controlSize(.small) }
                }
                if let p = model.recordingPath, model.isRecording {
                    Text(p).font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary).lineLimit(2)
                }
                if let p = model.savedPath {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("저장했습니다").font(.caption).foregroundStyle(.green)
                        Text(p)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(3)
                        Button("Finder에서 보기") { SystemLinks.reveal(URL(fileURLWithPath: p)) }
                            .controlSize(.small)
                    }
                }
                if let e = model.error, state.coreReachable {
                    Text(e).font(.caption).foregroundStyle(.red)
                }
                Text("원시 접촉 프레임을 .mtrec 파일로 저장합니다. 손가락 위치만 들어가고 키 입력은 들어가지 않습니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// 장치 하나: 실제 비율의 둥근 사각형 위에 접촉 점
struct DeviceSurface: View {
    let device: VisualizerSnapshot.Device

    private var surface: CGSize {
        guard device.surfaceMM.count == 2, device.surfaceMM[0] > 0, device.surfaceMM[1] > 0 else {
            return CGSize(width: 157.8, height: 97.8)
        }
        return CGSize(width: CGFloat(device.surfaceMM[0]), height: CGFloat(device.surfaceMM[1]))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(DeviceKind.title(device.kind)).font(.headline)
                Text(device.id).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                Spacer()
                let w = String(format: "%.1f", surface.width), h = String(format: "%.1f", surface.height)
                Text("\(w) × \(h) mm · 접촉 \(device.touches.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Canvas { ctx, size in
                draw(ctx: &ctx, size: size)
            }
            .aspectRatio(surface.width / surface.height, contentMode: .fit)
        }
    }

    private func draw(ctx: inout GraphicsContext, size: CGSize) {
        let rect = CGRect(origin: .zero, size: size)
        let body = RoundedRectangle(cornerRadius: 16).path(in: rect.insetBy(dx: 1, dy: 1))
        ctx.fill(body, with: .color(Color.secondary.opacity(0.10)))
        ctx.stroke(body, with: .color(Color.secondary.opacity(0.45)), lineWidth: 1.5)

        // 1cm 격자
        let ptPerMM = size.width / surface.width
        var grid = Path()
        var x: CGFloat = 10
        while x < surface.width {
            grid.move(to: CGPoint(x: x * ptPerMM, y: 0)); grid.addLine(to: CGPoint(x: x * ptPerMM, y: size.height)); x += 10
        }
        var y: CGFloat = 10
        while y < surface.height {
            grid.move(to: CGPoint(x: 0, y: y * ptPerMM)); grid.addLine(to: CGPoint(x: size.width, y: y * ptPerMM)); y += 10
        }
        ctx.stroke(grid, with: .color(Color.secondary.opacity(0.08)), lineWidth: 0.5)

        for t in device.touches {
            // 정규화 좌표는 아래쪽이 0이다
            let p = CGPoint(x: CGFloat(t.x) * size.width, y: (1 - CGFloat(t.y)) * size.height)
            let radiusMM = max(2.5, CGFloat(t.size) * 4)
            let r = max(6, radiusMM * ptPerMM)
            let circle = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
            if t.palm {
                ctx.fill(circle, with: .color(.orange.opacity(0.30)))
                ctx.stroke(circle, with: .color(.orange), style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
            } else if t.fixed {
                ctx.fill(circle, with: .color(.accentColor.opacity(0.85)))
            } else {
                ctx.fill(circle, with: .color(.accentColor.opacity(0.18)))
                ctx.stroke(circle, with: .color(.accentColor), lineWidth: 2)
            }
            let label = t.palm ? String(localized: "\(t.id) 손바닥") : (t.fixed ? String(localized: "\(t.id) 고정") : "\(t.id)")
            ctx.draw(Text(label).font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundColor(t.fixed && !t.palm ? .white : .primary),
                     at: CGPoint(x: p.x, y: p.y))
            ctx.draw(Text(String(format: "%.2f", t.size)).font(.system(size: 9, design: .monospaced)).foregroundColor(.secondary),
                     at: CGPoint(x: p.x, y: p.y + r + 8))
        }
    }
}
