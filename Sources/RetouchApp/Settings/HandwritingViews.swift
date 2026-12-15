import CharacterRecognizer
import GestureEngine
import Observation
import RetouchIPC
import SwiftUI

/// 저장한 내 글씨 (코어에 묻는다)
@MainActor
@Observable
final class HandwritingModel {
    var entries: [String: [[[Float]]]] = [:]
    var error: String?

    func load() async {
        do {
            switch try await CoreClient.shared.request(.handwriting, timeout: 2) {
            case .handwriting(let list):
                entries = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0.samples) })
                error = nil
            case .error(let msg): error = msg
            default: break
            }
        } catch {
            self.error = String(localized: "코어에 연결할 수 없습니다")
        }
    }

    func delete(_ id: String) async {
        do {
            if case .error(let msg) = try await CoreClient.shared.request(.handwritingDelete(id: id), timeout: 3) { error = msg }
        } catch {
            self.error = String(localized: "코어에 연결할 수 없습니다")
        }
        await load()
    }

    func count(_ id: String) -> Int { entries[id]?.count ?? 0 }
}

/// 한 획을 작은 칸에 그린다. 시작점은 초록 점. 점은 y가 위쪽
struct StrokeThumb: View {
    let points: [SIMD2<Float>]
    var size: CGFloat = 44
    var color: Color = .primary

    init(points: [SIMD2<Float>], size: CGFloat = 44, color: Color = .primary) {
        self.points = points; self.size = size; self.color = color
    }

    init(raw: [[Float]], size: CGFloat = 44, color: Color = .primary) {
        self.init(points: raw.compactMap { $0.count >= 2 ? SIMD2($0[0], $0[1]) : nil }, size: size, color: color)
    }

    var body: some View {
        Canvas { ctx, box in
            guard let first = points.first else { return }
            var lo = first, hi = first
            for p in points { lo = pointwiseMin(lo, p); hi = pointwiseMax(hi, p) }
            let span = max(hi.x - lo.x, hi.y - lo.y, 0.001)
            let inset = box.width * 0.14
            let scale = (box.width - 2 * inset) / CGFloat(span)
            let ox = (box.width - CGFloat(hi.x - lo.x) * scale) / 2, oy = (box.height - CGFloat(hi.y - lo.y) * scale) / 2
            func at(_ p: SIMD2<Float>) -> CGPoint {
                CGPoint(x: ox + CGFloat(p.x - lo.x) * scale, y: box.height - oy - CGFloat(p.y - lo.y) * scale)
            }
            var path = Path()
            path.move(to: at(first))
            for p in points.dropFirst() { path.addLine(to: at(p)) }
            ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: max(1.5, size / 22), lineCap: .round, lineJoin: .round))
            let s = at(first), r = max(2.5, size / 14)
            ctx.fill(Path(ellipseIn: CGRect(x: s.x - r, y: s.y - r, width: 2 * r, height: 2 * r)), with: .color(.green))
        }
        .frame(width: size, height: size)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// 글자 칸을 골랐을 때 나오는 기본 모양과 내 글씨
struct HandwritingRows: View {
    let id: String
    let model: HandwritingModel
    @State private var training: TrainingTarget?
    @State private var confirmDelete = false

    private var builtin: [[SIMD2<Float>]] {
        BuiltinTemplates.all.filter { $0.id == id }.map(\.points)
    }

    var body: some View {
        if !builtin.isEmpty {
            LabeledContent("기본 모양") {
                HStack(spacing: 6) {
                    ForEach(builtin.indices, id: \.self) { StrokeThumb(points: builtin[$0], size: 40, color: .secondary) }
                }
            }
        }
        if HandwritingBook.isTrainable(id) {
            LabeledContent("내 글씨") {
                HStack(spacing: 6) {
                    let mine = model.entries[id] ?? []
                    if mine.isEmpty {
                        Text("없음").foregroundStyle(.secondary)
                    } else {
                        ForEach(mine.indices.suffix(6), id: \.self) { StrokeThumb(raw: mine[$0], size: 40) }
                        if mine.count > 6 { Text("+\(mine.count - 6)").foregroundStyle(.secondary) }
                    }
                }
            }
            HStack {
                Button("학습하기…") { training = TrainingTarget(id: id) }
                Button("지우기", role: .destructive) { confirmDelete = true }
                    .disabled(model.count(id) == 0)
                Spacer()
            }
            Footnote("초록 점이 시작점입니다. 모든 글자는 한 번에 이어서 그립니다(손가락을 떼면 끝). 평소 그리는 대로 몇 번 그려 두면 그 모양도 이 글자로 알아봅니다. 다른 글자와 너무 비슷한 획은 받지 않습니다.")
                .sheet(item: $training, onDismiss: { Task { await model.load() } }) { t in
                    TrainingSheet(id: t.id)
                }
                .confirmationDialog(String(localized: "이 글자의 내 글씨 \(model.count(id))개를 지울까요?"), isPresented: $confirmDelete) {
                    Button("지우기", role: .destructive) { Task { await model.delete(id) } }
                }
        }
    }
}

struct TrainingTarget: Identifiable {
    let id: String
}

/// 학습 창이 코어와 주고받는 상태. 창이 열려 있는 동안 계속 묻는다
@MainActor
@Observable
final class TrainingModel {
    let id: String
    var status: TrainingStatus?
    var error: String?
    var finished = false

    init(id: String) { self.id = id }

    func run() async {
        do {
            switch try await CoreClient.shared.request(.trainingBegin(id: id), timeout: 3) {
            case .training(let s): status = s
            case .error(let msg): error = msg; return
            default: break
            }
        } catch {
            self.error = String(localized: "코어에 연결할 수 없습니다")
            return
        }
        while !Task.isCancelled && !finished {
            try? await Task.sleep(for: .milliseconds(250))
            guard !finished else { break }
            if let r = try? await CoreClient.shared.request(.trainingStatus, timeout: 1), case .training(let s) = r { status = s }
        }
    }

    func remove(_ index: Int) async {
        if let r = try? await CoreClient.shared.request(.trainingRemove(index: index), timeout: 2), case .training(let s) = r { status = s }
    }

    /// 끝낸다. 저장에 실패하면 false
    func finish(save: Bool) async -> Bool {
        guard !finished else { return true }
        finished = true
        do {
            if case .error(let msg) = try await CoreClient.shared.request(.trainingEnd(save: save), timeout: 3) {
                error = msg
                return false
            }
        } catch {
            self.error = String(localized: "코어에 연결할 수 없습니다")
            return false
        }
        return true
    }

    var acceptedCount: Int { status?.samples.filter(\.accepted).count ?? 0 }
}

struct TrainingSheet: View {
    let id: String
    /// 스냅숏용: 코어에 묻지 않고 이 상태를 그린다
    let preview: TrainingStatus?
    @State private var model: TrainingModel
    @Environment(\.dismiss) private var dismiss

    init(id: String, preview: TrainingStatus? = nil) {
        self.id = id
        self.preview = preview
        let m = TrainingModel(id: id)
        m.status = preview
        _model = State(initialValue: m)
    }

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 120), spacing: 10)]
    private var glyph: String { CharGlyph.glyph(GestureID(id)) }
    private var name: String { GestureCatalog.info(GestureID(id))?.name ?? glyph }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                Text(verbatim: glyph)
                    .font(.system(size: 40, weight: .semibold, design: .rounded))
                    .frame(width: 64, height: 64)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 4) {
                    Text("내 글씨 학습: \(name)").font(.title3.weight(.semibold))
                    Text("그리기 자세(넓게 벌린 두 손가락)로 트랙패드에 평소처럼 \(glyph)를 그리세요. 다섯 번쯤이면 충분합니다. 이 창이 열려 있는 동안에는 그린 글자의 동작을 실행하지 않습니다.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let paused = model.status?.paused {
                Callout(.warning, text: paused)
            }
            if let err = model.error {
                Callout(.danger, text: err)
            }
            ScrollView {
                let samples = model.status?.samples ?? []
                if samples.isEmpty {
                    Text("아직 그린 글씨가 없습니다")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 140)
                } else {
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(samples.indices, id: \.self) { k in
                            SampleTile(sample: samples[k], id: id) { Task { await model.remove(k) } }
                        }
                    }
                    .padding(2)
                }
            }
            .frame(minHeight: 160)
            if let saved = model.status?.saved, saved > 0 {
                Text("이미 저장한 내 글씨 \(saved)개에 더합니다. 글자마다 최근 \(HandwritingBook.maxPerID)개까지 남깁니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("취소") {
                    Task { _ = await model.finish(save: false); dismiss() }
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button(model.acceptedCount > 0 ? String(localized: "\(model.acceptedCount)개 저장") : String(localized: "저장")) {
                    Task { if await model.finish(save: true) { dismiss() } }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.acceptedCount == 0)
            }
        }
        .padding(20)
        .frame(width: 560, height: 470)
        .task { if preview == nil { await model.run() } }
        .onDisappear { if preview == nil && !model.finished { Task { _ = await model.finish(save: false) } } }
    }
}

private struct SampleTile: View {
    let sample: TrainingSampleInfo
    let id: String
    let remove: () -> Void

    var body: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                StrokeThumb(raw: sample.points, size: 72, color: sample.accepted ? .primary : .orange)
                Button(action: remove) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("빼기")
                .offset(x: 6, y: -6)
            }
            Label(sample.accepted ? String(localized: "받음") : String(localized: "받지 않음"),
                  systemImage: sample.accepted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(sample.accepted ? .green : .orange)
            Text(verbatim: caption)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(6)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .help(caption)
    }

    private var caption: String {
        if let p = sample.problem { return Self.text(p) }
        guard let before = sample.beforeID, let score = sample.beforeScore else { return String(localized: "전에는 읽지 못함") }
        let shown = "\(CharGlyph.glyph(GestureID(before))) \(String(format: "%.2f", score))"
        if before == id && sample.beforeAccepted { return String(localized: "전에도 알아봄 (\(shown))") }
        return String(localized: "전에는 못 알아봄 (\(shown))")
    }

    static func text(_ p: TrainingProblem) -> String {
        switch p {
        case .unusable: String(localized: "획이 너무 짧습니다")
        case .tooSmall: String(localized: "너무 작습니다. 조금 크게 그리세요")
        case .straightLine: String(localized: "곧은 선으로 보입니다. 곧은 선은 방향 획으로 읽습니다")
        case .checkShape: String(localized: "짧은 팔을 먼저 오른쪽 아래로, 긴 팔을 나중에 오른쪽 위로 그려야 ✓입니다")
        case .tooClose(let other, let score):
            String(localized: "다른 글자와 너무 비슷합니다: \(GestureCatalog.info(GestureID(other))?.name ?? CharGlyph.glyph(GestureID(other))) \(String(format: "%.2f", score))")
        }
    }
}
