import Foundation

// $P 점구름 인식기 (Vatavu, Anthony, Wobbrock 2012)의 단일 획 구현과 그 준비 과정.
//
// - 획을 호 길이 기준 64점으로 샘플링해 [1, 2, 1] / 4로 세 번 다듬고 32점으로 다시 샘플링한 뒤, 무게중심을 원점으로
//   옮기고 중심에서의 RMS 거리가 0.35가 되도록 균일하게 크기를 맞춘다 (가로세로 비는 유지). 템플릿도 똑같이 한다.
//   논문은 경계 상자로 크기를 맞추지만, 잡음 한 점이 상자를 부풀려 모양 전체가 줄어드는 일을 피하려고 RMS를 쓴다.
// - 각 점에 접선 방향 특징을 붙인다 ($P+, Vatavu 2017의 각도 특징과 같은 생각). 아래 NormalizedCloud 참고.
// - 두 점구름의 거리는 가중 탐욕 매칭(GreedyCloudMatch, ε = 0.5)으로 잰다.
// - 디버그 빌드에서도 빠르도록 SIMD 제네릭 대신 Float 배열과 포인터를 쓰고, 하한(lower bound)으로 템플릿과
//   시작점을 미리 걸러 내며, 매칭 중에도 조기 중단한다.

/// 다시 샘플링하는 점 수. $P 논문의 기본값.
let sampleCount = 32

/// 정규화된 32점 획. 좌표는 무게중심 원점, 중심에서의 RMS 거리 = Geometry.rmsRadius.
/// us, vs는 각 점의 접선 방향을 두 배 각도로 나타낸 단위 벡터에 tangentWeight를 곱한 것
/// (cos 2θ, sin 2θ). 두 배 각도라서 그리는 방향과 무관하다 ($P처럼 순서를 보지 않는다).
/// 점 사이 거리는 (x, y, u, v) 4차원 유클리드 거리 ($P+의 각도 특징과 같은 생각).
/// 원과 사각형처럼 점 위치는 비슷하지만 선의 방향이 다른 모양을 가른다.
struct NormalizedCloud: Sendable {
    let xs: [Float]
    let ys: [Float]
    let us: [Float]
    let vs: [Float]
    var startX: Float { xs[0] }
    var startY: Float { ys[0] }
    var endX: Float { xs[sampleCount - 1] }
    var endY: Float { ys[sampleCount - 1] }
    /// 매처가 읽는 배치: x 32개, y 32개, u 32개, v 32개
    var packed: [Float] { xs + ys + us + vs }
}

enum Geometry {
    /// 유한한 점만 남겨 x, y 배열로 나눈다.
    static func split(_ points: [SIMD2<Float>]) -> (xs: [Float], ys: [Float]) {
        var xs: [Float] = []
        var ys: [Float] = []
        xs.reserveCapacity(points.count)
        ys.reserveCapacity(points.count)
        for p in points where p.x.isFinite && p.y.isFinite {
            xs.append(p.x)
            ys.append(p.y)
        }
        return (xs, ys)
    }

    /// 호 길이 기준으로 n점 등간격 재샘플링. 길이가 0이면 nil.
    static func resample(xs: [Float], ys: [Float], n: Int = sampleCount) -> (xs: [Float], ys: [Float], length: Float)? {
        let m = xs.count
        guard m >= 2 else { return nil }
        var total: Float = 0
        var i = 1
        while i < m {
            let dx = xs[i] - xs[i - 1], dy = ys[i] - ys[i - 1]
            total += (dx * dx + dy * dy).squareRoot()
            i += 1
        }
        guard total > 1e-6, total.isFinite else { return nil }
        let interval = total / Float(n - 1)
        var ox: [Float] = [xs[0]]
        var oy: [Float] = [ys[0]]
        ox.reserveCapacity(n)
        oy.reserveCapacity(n)
        var acc: Float = 0
        var px = xs[0], py = ys[0]
        i = 1
        while i < m {
            let qx = xs[i], qy = ys[i]
            let dx = qx - px, dy = qy - py
            let d = (dx * dx + dy * dy).squareRoot()
            if d > 0, acc + d >= interval, ox.count < n - 1 {
                let t = (interval - acc) / d
                let nx = px + t * dx, ny = py + t * dy
                ox.append(nx)
                oy.append(ny)
                px = nx
                py = ny
                acc = 0
            } else {
                acc += d
                px = qx
                py = qy
                i += 1
            }
        }
        while ox.count < n - 1 {
            ox.append(xs[m - 1])
            oy.append(ys[m - 1])
        }
        ox.append(xs[m - 1])
        oy.append(ys[m - 1])
        return (ox, oy, total)
    }

    /// 무게중심을 원점으로 옮기고, 중심에서의 RMS 거리가 rmsRadius가 되도록 균일하게 키운다.
    /// 경계 상자 대신 RMS를 쓰는 이유: 잡음 한 점이 상자를 부풀려 모양 전체가 줄어드는 일을 막는다.
    /// size는 경계 상자의 긴 변 (입력 단위). 크기가 0이면 nil.
    static func normalize(xs: [Float], ys: [Float]) -> (cloud: NormalizedCloud, size: Float)? {
        let n = xs.count
        var minX = Float.infinity, maxX = -Float.infinity
        var minY = Float.infinity, maxY = -Float.infinity
        var cx: Float = 0, cy: Float = 0
        var i = 0
        while i < n {
            let x = xs[i], y = ys[i]
            if x < minX { minX = x }
            if x > maxX { maxX = x }
            if y < minY { minY = y }
            if y > maxY { maxY = y }
            cx += x
            cy += y
            i += 1
        }
        let size = max(maxX - minX, maxY - minY)
        guard size > 1e-6 else { return nil }
        cx /= Float(n)
        cy /= Float(n)
        var ss: Float = 0
        i = 0
        while i < n {
            let dx = xs[i] - cx, dy = ys[i] - cy
            ss += dx * dx + dy * dy
            i += 1
        }
        let rms = (ss / Float(n)).squareRoot()
        guard rms > 1e-7 else { return nil }
        let inv = rmsRadius / rms
        var nx = [Float](repeating: 0, count: n)
        var ny = [Float](repeating: 0, count: n)
        i = 0
        while i < n {
            nx[i] = (xs[i] - cx) * inv
            ny[i] = (ys[i] - cy) * inv
            i += 1
        }
        let (us, vs) = tangents(xs: nx, ys: ny)
        return (NormalizedCloud(xs: nx, ys: ny, us: us, vs: vs), size)
    }

    /// 접선 특징의 무게. 두 배 각도 벡터 차이(최대 2)에 곱한다.
    static let tangentWeight: Float = 0.08

    /// 접선을 구할 때 앞뒤로 몇 점 떨어진 점을 쓸지. 넓을수록 잡음에 강하고 모서리는 무뎌진다.
    static let tangentSpan = 3

    /// 앞뒤 tangentSpan 점의 중앙 차분으로 구한 접선의 두 배 각도 벡터 × tangentWeight
    static func tangents(xs: [Float], ys: [Float]) -> (us: [Float], vs: [Float]) {
        let n = xs.count
        var us = [Float](repeating: 0, count: n)
        var vs = [Float](repeating: 0, count: n)
        var i = 0
        while i < n {
            let a = max(i - tangentSpan, 0), b = min(i + tangentSpan, n - 1)
            let tx = xs[b] - xs[a], ty = ys[b] - ys[a]
            let len2 = tx * tx + ty * ty
            if len2 > 1e-12 {
                us[i] = (tx * tx - ty * ty) / len2 * tangentWeight
                vs[i] = 2 * tx * ty / len2 * tangentWeight
            }
            i += 1
        }
        return (us, vs)
    }

    /// 정규화 뒤 중심에서의 RMS 거리. 정사각형 안의 글자가 대략 긴 변 1이 되는 값.
    static let rmsRadius: Float = 0.35

    /// 양 끝을 고정하고 [1, 2, 1] / 4 이동 평균
    static func smooth(_ v: inout [Float]) {
        let n = v.count
        guard n > 2 else { return }
        var prev = v[0]
        var i = 1
        while i < n - 1 {
            let cur = v[i]
            v[i] = (prev + 2 * cur + v[i + 1]) * 0.25
            prev = cur
            i += 1
        }
    }

    /// 템플릿과 입력을 같은 방식으로 준비한다: 64점 재샘플링 → 두 번 다듬기 → 32점 재샘플링 → 정규화.
    static func prepare(_ points: [SIMD2<Float>]) -> (cloud: NormalizedCloud, size: Float)? {
        let (xs, ys) = split(points)
        guard var fine = resample(xs: xs, ys: ys, n: sampleCount * 2) else { return nil }
        for _ in 0..<smoothingPasses {
            smooth(&fine.xs)
            smooth(&fine.ys)
        }
        guard let r = resample(xs: fine.xs, ys: fine.ys) else { return nil }
        guard let norm = normalize(xs: r.xs, ys: r.ys) else { return nil }
        return (norm.cloud, norm.size)
    }

    /// 64점 단계에서 [1, 2, 1] / 4 다듬기를 몇 번 할지 (템플릿과 입력에 똑같이)
    static let smoothingPasses = 3
}

extension NormalizedCloud {
    /// 원점(무게중심) 둘레로 theta(라디안)만큼 돌린 점구름. 두 배 각도 접선은 2·theta 돈다.
    func rotated(by theta: Float) -> NormalizedCloud {
        let c = cos(theta), s = sin(theta)
        let c2 = c * c - s * s, s2 = 2 * s * c
        let n = xs.count
        var rx = [Float](repeating: 0, count: n), ry = rx, ru = rx, rv = rx
        var i = 0
        while i < n {
            rx[i] = xs[i] * c - ys[i] * s
            ry[i] = xs[i] * s + ys[i] * c
            ru[i] = us[i] * c2 - vs[i] * s2
            rv[i] = us[i] * s2 + vs[i] * c2
            i += 1
        }
        return NormalizedCloud(xs: rx, ys: ry, us: ru, vs: rv)
    }
}

/// $P 가중 탐욕 매칭. 인식 한 번에 하나씩 만들어 쓴다 (스레드 사이에 공유하지 않는다).
/// 디버그 빌드에서도 빠르도록 제네릭과 배열 대신 미리 잡아 둔 포인터 버퍼와 while 루프를 쓴다.
final class CloudMatcher {
    static let n = sampleCount
    /// 매칭 순서 k번째 점의 가중치 1 - k/n
    static let weights: [Float] = (0..<sampleCount).map { 1 - Float($0) / Float(sampleCount) }
    /// 가중치 합. 거리를 '점당 평균 거리'로 나타내려고 나눈다.
    static let weightSum: Float = weights.reduce(0, +)
    /// 시작점 간격 floor(n^(1-ε)), ε = 0.5
    static let startStep = Int(Float(sampleCount).squareRoot())
    static let startCount = (sampleCount + startStep - 1) / startStep

    /// 매칭 하나를 가리키는 (시작점, 방향)
    struct Alignment: Sendable {
        var start = 0
        var inputToTemplate = true
    }

    private let matrix: UnsafeMutablePointer<Float>   // n*n, [입력 i * n + 템플릿 j]
    private let rowMin: UnsafeMutablePointer<Float>   // 입력 점마다 가장 가까운 템플릿 점까지
    private let colMin: UnsafeMutablePointer<Float>   // 템플릿 점마다 가장 가까운 입력 점까지
    private let free: UnsafeMutablePointer<Int>       // 아직 짝이 없는 점 번호 (앞쪽 count개)
    private let partner: UnsafeMutablePointer<Int>    // 정렬용: 입력 점 i와 짝지어진 템플릿 점
    private let lbs: UnsafeMutablePointer<Float>      // (시작점, 방향)마다 하한
    private let w: UnsafeMutablePointer<Float>
    private let inX: UnsafeMutablePointer<Float>
    private let inY: UnsafeMutablePointer<Float>
    private let inU: UnsafeMutablePointer<Float>
    private let inV: UnsafeMutablePointer<Float>
    /// 마지막 distance 호출에서 가장 좋았던 매칭
    private(set) var lastAlignment = Alignment()

    init(input: NormalizedCloud) {
        let n = Self.n
        matrix = .allocate(capacity: n * n)
        rowMin = .allocate(capacity: n)
        colMin = .allocate(capacity: n)
        free = .allocate(capacity: n)
        partner = .allocate(capacity: n)
        lbs = .allocate(capacity: Self.startCount * 2)
        w = .allocate(capacity: n)
        inX = .allocate(capacity: n)
        inY = .allocate(capacity: n)
        inU = .allocate(capacity: n)
        inV = .allocate(capacity: n)
        var i = 0
        while i < n {
            w[i] = Self.weights[i]
            inX[i] = input.xs[i]
            inY[i] = input.ys[i]
            inU[i] = input.us[i]
            inV[i] = input.vs[i]
            i += 1
        }
    }

    deinit {
        matrix.deallocate()
        rowMin.deallocate()
        colMin.deallocate()
        free.deallocate()
        partner.deallocate()
        lbs.deallocate()
        w.deallocate()
        inX.deallocate()
        inY.deallocate()
        inU.deallocate()
        inV.deallocate()
    }

    /// 템플릿 하나가 차지하는 Float 수 (packed 배치)
    static let stride = 4 * sampleCount

    /// 1단계: 이 템플릿까지 거리의 하한 (점당 평균 거리 단위). 매칭의 일대일 제약을 빼고, 각 점에서 가장 가까운
    /// 점까지의 거리에 가중치를 곱해 더한 값이라 실제 거리보다 클 수 없다. 거리 행렬은 만들지 않는다.
    func lowerBound(template t: UnsafePointer<Float>) -> Float {
        let n = Self.n
        var j = 0
        while j < n {
            colMin[j] = .infinity
            j += 1
        }
        let tx = t, ty = t + n, tu = t + 2 * n, tv = t + 3 * n
        var i = 0
        while i < n {
            let x = inX[i], y = inY[i], u = inU[i], v = inV[i]
            var rmin = Float.infinity
            j = 0
            while j < n {
                let dx = x - tx[j], dy = y - ty[j], du = u - tu[j], dv = v - tv[j]
                let d2 = dx * dx + dy * dy + du * du + dv * dv
                if d2 < rmin { rmin = d2 }
                if d2 < colMin[j] { colMin[j] = d2 }
                j += 1
            }
            rowMin[i] = rmin.squareRoot()
            i += 1
        }
        j = 0
        while j < n {
            colMin[j] = colMin[j].squareRoot()
            j += 1
        }
        var best = Float.infinity
        var s = 0
        while s < Self.startCount {
            let start = s * Self.startStep
            let a = boundSum(rowMin, start)
            if a < best { best = a }
            let b = boundSum(colMin, start)
            if b < best { best = b }
            s += 1
        }
        return best / Self.weightSum
    }

    /// 2단계: 실제 $P 거리. limit 이상이면 일찍 그만두고 limit 이상의 값을 돌려준다.
    /// limit보다 작은 값을 찾으면 그 매칭을 lastAlignment에 남긴다.
    func distance(template t: UnsafePointer<Float>, limit: Float) -> Float {
        fill(t)
        let limitRaw = limit * Self.weightSum
        var best = limitRaw
        let count = Self.startCount * 2
        var s = 0
        while s < Self.startCount {
            lbs[2 * s] = boundSum(rowMin, s * Self.startStep)
            lbs[2 * s + 1] = boundSum(colMin, s * Self.startStep)
            s += 1
        }
        // 하한이 작은 (시작점, 방향)부터 시도해서 좋은 값을 빨리 찾는다
        var tried = 0
        while tried < count {
            var pick = -1
            var pickLB = Float.infinity
            var k = 0
            while k < count {
                if lbs[k] < pickLB { pickLB = lbs[k]; pick = k }
                k += 1
            }
            if pick < 0 || pickLB >= best { break }
            lbs[pick] = .infinity
            tried += 1
            let a = Alignment(start: (pick / 2) * Self.startStep, inputToTemplate: pick % 2 == 0)
            let d = greedy(a, limitRaw: best, lb: pickLB, record: false)
            if d < best {
                best = d
                lastAlignment = a
            }
        }
        return best / Self.weightSum
    }

    /// 매칭 a로 입력을 템플릿에 맞추는 회전각(라디안, 2D Procrustes). 거리 행렬을 새로 채운다.
    func alignmentAngle(template t: UnsafePointer<Float>, _ a: Alignment) -> Float {
        fill(t)
        _ = greedy(a, limitRaw: .infinity, lb: 0, record: true)
        var cross: Float = 0, dot: Float = 0
        var i = 0
        while i < Self.n {
            let j = partner[i]
            let px = inX[i], py = inY[i], qx = t[j], qy = t[Self.n + j]
            cross += px * qy - py * qx
            dot += px * qx + py * qy
            i += 1
        }
        return atan2(cross, dot)
    }

    /// 거리 행렬과 행, 열 최솟값을 채운다. t는 [x 32개, y 32개, u 32개, v 32개].
    private func fill(_ t: UnsafePointer<Float>) {
        let n = Self.n
        var j = 0
        while j < n {
            colMin[j] = .infinity
            j += 1
        }
        let tx = t, ty = t + n, tu = t + 2 * n, tv = t + 3 * n
        var i = 0
        while i < n {
            let x = inX[i], y = inY[i], u = inU[i], v = inV[i]
            let row = matrix + i * n
            var rmin = Float.infinity
            j = 0
            while j < n {
                let dx = x - tx[j], dy = y - ty[j], du = u - tu[j], dv = v - tv[j]
                let d = (dx * dx + dy * dy + du * du + dv * dv).squareRoot()
                row[j] = d
                if d < rmin { rmin = d }
                if d < colMin[j] { colMin[j] = d }
                j += 1
            }
            rowMin[i] = rmin
            i += 1
        }
    }

    /// 시작점 start부터 원형으로 돌며 가중치를 곱한 최소 거리 합 (매칭 제약을 뺀 하한)
    private func boundSum(_ mins: UnsafeMutablePointer<Float>, _ start: Int) -> Float {
        let n = Self.n
        var sum: Float = 0
        var k = 0
        var i = start
        while k < n {
            sum += w[k] * mins[i]
            k += 1
            i += 1
            if i == n { i = 0 }
        }
        return sum
    }

    /// GreedyCloudMatch의 한 번. inputToTemplate이면 입력 점을 start부터 돌며 가장 가까운 남은 템플릿 점과,
    /// 아니면 템플릿 점을 돌며 가장 가까운 남은 입력 점과 짝짓는다.
    /// 지금까지의 합 + 남은 점들의 하한이 limitRaw 이상이 되면 limitRaw + 1을 돌려주고 그만둔다.
    private func greedy(_ a: Alignment, limitRaw: Float, lb: Float, record: Bool) -> Float {
        let n = Self.n
        var count = n
        var j = 0
        while j < n {
            free[j] = j
            j += 1
        }
        var sum: Float = 0
        var remaining = lb
        var k = 0
        var i = a.start
        let forward = a.inputToTemplate
        let mins = forward ? rowMin : colMin
        while k < n {
            var best = Float.infinity
            var bestSlot = 0
            var slot = 0
            if forward {
                let row = matrix + i * n
                while slot < count {
                    let d = row[free[slot]]
                    if d < best { best = d; bestSlot = slot }
                    slot += 1
                }
            } else {
                let col = matrix + i
                while slot < count {
                    let d = col[free[slot] * n]
                    if d < best { best = d; bestSlot = slot }
                    slot += 1
                }
            }
            let bestJ = free[bestSlot]
            count -= 1
            free[bestSlot] = free[count]
            if record {
                if forward { partner[i] = bestJ } else { partner[bestJ] = i }
            }
            let wk = w[k]
            sum += wk * best
            remaining -= wk * mins[i]
            if sum + remaining >= limitRaw { return limitRaw + 1 }
            k += 1
            i += 1
            if i == n { i = 0 }
        }
        return sum
    }
}
