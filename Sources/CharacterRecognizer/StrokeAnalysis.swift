import Foundation

/// 입력 획을 한 번 분석해 둔 것. 직선 판정, ✓ 모양 검사, $P용 점구름.
struct InputStroke {
    let cloud: NormalizedCloud
    /// 재샘플링한 획의 경계 상자 긴 변 (입력 단위, mm)
    let size: Float
    /// 시작→끝 각도, 도 단위 [0, 360). y 위쪽, 0 = 오른쪽, 90 = 위
    let angle: Float
    /// 시작→끝 현에서 가장 멀리 벗어난 거리 / 현 길이
    let deviation: Float
    /// 현 방향으로 앞뒤로 넘어간 길이 / 현 길이 (되돌아 긋기 감지)
    let overshoot: Float
    /// ✓의 순서와 방향 조건을 만족하는가
    let checkShapeOK: Bool
    /// ✓ 모양일 때 첫 팔이 내려간 높이 / 긴 팔이 올라간 높이. ✓ 모양이 아니면 0
    let checkArmRatio: Float

    /// 직선 조건. 현에서 12% 넘게 벗어나지 않고, 시작점 앞이나 끝점 뒤로 12% 넘게 넘어가지 않는다.
    /// 손떨림 잡음에 강하도록 '현 길이 / 경로 길이' 대신 이 두 값을 쓴다.
    static let lineMaxDeviation: Float = 0.12
    static let lineMaxOvershoot: Float = 0.12

    var isLine: Bool { deviation <= Self.lineMaxDeviation && overshoot <= Self.lineMaxOvershoot }

    init?(_ points: [SIMD2<Float>]) {
        guard let p = Geometry.prepare(points) else { return nil }
        cloud = p.cloud
        size = p.size
        let xs = p.cloud.xs, ys = p.cloud.ys
        let n = xs.count
        let cx = xs[n - 1] - xs[0], cy = ys[n - 1] - ys[0]
        let chord = (cx * cx + cy * cy).squareRoot()
        if chord < 1e-4 {
            // 닫힌 획: 직선이 아니다
            angle = 0
            deviation = .infinity
            overshoot = .infinity
        } else {
            let ux = cx / chord, uy = cy / chord
            var maxPerp: Float = 0, minAlong: Float = 0, maxAlong: Float = 0
            var i = 0
            while i < n {
                let rx = xs[i] - xs[0], ry = ys[i] - ys[0]
                let along = rx * ux + ry * uy
                let perp = abs(ux * ry - uy * rx)
                if perp > maxPerp { maxPerp = perp }
                if along < minAlong { minAlong = along }
                if along > maxAlong { maxAlong = along }
                i += 1
            }
            deviation = maxPerp / chord
            overshoot = (max(0, maxAlong - chord) + max(0, -minAlong)) / chord
            var a = atan2(cy, cx) * 180 / .pi
            if a < 0 { a += 360 }
            angle = a
        }
        checkArmRatio = Self.checkArmRatio(xs: xs, ys: ys)
        checkShapeOK = checkArmRatio > 0
    }

    /// ✓: 짧은 팔이 오른쪽 아래로 먼저, 긴 팔이 오른쪽 위로 나중. 꺾이는 점(가장 낮은 점)이 앞쪽 60% 안에 있고,
    /// 올라가는 높이가 내려가는 높이의 1.3배를 넘으며(V는 두 팔이 같아 걸린다), 끝점은 시작점보다 오른쪽 위.
    /// 내려가는 높이가 올라가는 높이의 15%에 못 미치면 / 위로에 갈고리가 붙은 것과 같으므로 거른다.
    /// 승인 패널에서는 / 위로가 후보에서 빠지므로 점수 차이에 기대지 않고 여기서 막는다.
    /// $P는 순서를 보지 않으므로 거꾸로 그린 ✓를 여기서 거른다. 수치는 정규화 좌표(RMS 반지름 0.35, 대략 긴 변 1) 기준.
    static func checkArmRatio(xs: [Float], ys: [Float]) -> Float {
        let n = xs.count
        var lowest = 0
        var i = 1
        while i < n {
            if ys[i] < ys[lowest] { lowest = i }
            i += 1
        }
        let sx = xs[0], sy = ys[0], ex = xs[n - 1], ey = ys[n - 1]
        let bx = xs[lowest], by = ys[lowest]
        let drop = sy - by
        let rise = ey - by
        guard lowest >= 1, Float(lowest) <= Float(n - 1) * 0.6 else { return 0 }
        guard drop >= 0.06, drop >= rise * 0.15, rise >= 0.45, rise > drop * 1.3 else { return 0 }
        guard bx >= sx - 0.08, ex >= bx + 0.15, ex >= sx + 0.2 else { return 0 }
        return drop / rise
    }
}

/// 직선 획의 방향 분류. 각도(도, y 위쪽): 오른쪽 0, 위 90, 왼쪽 180, 아래 270.
///
/// | id | 각도 범위 |
/// |---|---|
/// | stroke.right | 335…25 |
/// | stroke.slashUp | 25…65 (왼쪽 아래 → 오른쪽 위) |
/// | stroke.up | 65…115 |
/// | stroke.left | 155…205 |
/// | stroke.slashDown | 205…245 (오른쪽 위 → 왼쪽 아래) |
/// | stroke.down | 245…295 |
///
/// 115…155(왼쪽 위)와 295…335(오른쪽 아래) 대각선은 정해진 획이 없어 가장 가까운 칸을 낮은 점수로 돌려준다.
/// 점수는 칸 안쪽으로 경계에서 10도 이상 들어오면 1, 경계에서 0.86, 경계 밖으로 나가면 빠르게 떨어진다.
/// 그래서 경계 1도 안쪽의 획은 이웃 칸과의 차이(margin)가 작아 받아들여지지 않는다.
enum LineClassifier {
    struct Bin: Sendable {
        let id: String
        let center: Float
        let halfWidth: Float
    }

    static let bins: [Bin] = [
        Bin(id: "stroke.right", center: 0, halfWidth: 25),
        Bin(id: "stroke.slashUp", center: 45, halfWidth: 20),
        Bin(id: "stroke.up", center: 90, halfWidth: 25),
        Bin(id: "stroke.left", center: 180, halfWidth: 25),
        Bin(id: "stroke.slashDown", center: 225, halfWidth: 20),
        Bin(id: "stroke.down", center: 270, halfWidth: 25),
    ]

    static var ids: Set<String> { Set(bins.map(\.id)) }

    static func angularDistance(_ a: Float, _ b: Float) -> Float {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return d > 180 ? 360 - d : d
    }

    /// 칸마다 점수, 높은 순.
    static func ranked(angle: Float, deviation: Float) -> [(id: String, score: Double)] {
        let penalty = Double(max(0, deviation - 0.04)) * 0.5
        return bins.map { bin -> (id: String, score: Double) in
            let inside = Double(bin.halfWidth - angularDistance(angle, bin.center))
            let raw = inside >= 0 ? 0.86 + 0.14 * min(inside / 10, 1) : 0.86 + 0.14 * inside / 3
            return (bin.id, min(1, max(0, raw - penalty)))
        }
        .sorted { $0.score > $1.score }
    }

    /// 가장 가까운 칸 (직선 판정을 통과하지 못한 획에 이름을 붙일 때)
    static func nearestID(angle: Float) -> String {
        ranked(angle: angle, deviation: 0)[0].id
    }
}
