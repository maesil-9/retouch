import Foundation

// 테스트용 획 합성: 결정적 난수, 템플릿 흔들기, 낙서 만들기.
// Testing을 가져오지 않아 보정용 스크립트에서도 그대로 컴파일할 수 있다.

/// SplitMix64. 시드가 같으면 언제나 같은 수열.
struct SeededRNG: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func uniform(_ a: Float, _ b: Float) -> Float {
        a + (b - a) * Float(next() >> 40) / Float(1 << 24)
    }

    /// 표준 정규분포 (Box-Muller)
    mutating func gaussian() -> Float {
        let u1 = max(uniform(0, 1), 1e-7)
        let u2 = uniform(0, 1)
        return (-2 * logf(u1)).squareRoot() * cosf(2 * .pi * u2)
    }
}

struct Perturbation {
    var scale: ClosedRange<Float> = 0.5...2.0
    /// 기준 크기 (mm). 실제 크기 = baseSize × scale
    var baseSize: Float = 30
    var rotationDegrees: Float = 8
    /// 가로세로 비를 따로 바꾸는 배율 범위 (1이면 균일)
    var aspect: ClosedRange<Float> = 1...1
    /// 크기에 대한 잡음 표준편차 비율
    var noise: Float = 0.02
    /// 표본 간격, 크기에 대한 비율 범위 (고르지 않은 샘플링)
    var step: ClosedRange<Float> = 0.012...0.06
    /// 이보다 가까운 점은 버린다 (mm)
    var minGap: Float = 0.4
}

enum StrokeSynth {
    /// 템플릿 폴리라인을 흔들어 트랙패드 입력처럼 만든다 (mm, y 위쪽).
    static func perturb(_ template: [SIMD2<Float>], _ p: Perturbation = Perturbation(), rng: inout SeededRNG) -> [SIMD2<Float>] {
        // 단위 상자로 정규화 (가로세로 비 유지, 가운데 원점)
        var minP = template[0], maxP = template[0]
        for q in template {
            minP = SIMD2(min(minP.x, q.x), min(minP.y, q.y))
            maxP = SIMD2(max(maxP.x, q.x), max(maxP.y, q.y))
        }
        let ext = maxP - minP
        let unit = max(ext.x, ext.y)
        let mid = (minP + maxP) / 2
        let size = p.baseSize * rng.uniform(p.scale.lowerBound, p.scale.upperBound)
        let theta = rng.uniform(-p.rotationDegrees, p.rotationDegrees) * .pi / 180
        let c = cosf(theta), s = sinf(theta)
        let origin = SIMD2<Float>(rng.uniform(20, 100), rng.uniform(20, 70))
        let stretch = p.aspect == 1...1 ? 1 : rng.uniform(p.aspect.lowerBound, p.aspect.upperBound)
        let path: [SIMD2<Float>] = template.map { q in
            var u = (q - mid) / unit * size
            u.x *= stretch
            return SIMD2(c * u.x - s * u.y, s * u.x + c * u.y) + origin
        }
        let sampled = sampleAlong(path, size: size, p, rng: &rng)
        let noisy = sampled.map { $0 + SIMD2(rng.gaussian(), rng.gaussian()) * (p.noise * size) }
        return dropClose(noisy, minGap: p.minGap)
    }

    /// 경로를 따라 고르지 않은 간격으로 점을 찍는다 (첫 점과 끝 점 포함).
    static func sampleAlong(_ path: [SIMD2<Float>], size: Float, _ p: Perturbation, rng: inout SeededRNG) -> [SIMD2<Float>] {
        var out = [path[0]]
        var seg = 0
        var segPos: Float = 0
        // 속도가 구간마다 바뀌도록 몇 점마다 간격 범위를 다시 고른다
        var stepScale = rng.uniform(p.step.lowerBound, p.step.upperBound)
        var counter = 0
        while seg < path.count - 1 {
            if counter % 6 == 0 { stepScale = rng.uniform(p.step.lowerBound, p.step.upperBound) }
            counter += 1
            var remaining = size * stepScale * rng.uniform(0.6, 1.4)
            while seg < path.count - 1 {
                let a = path[seg], b = path[seg + 1]
                let len = simdLength(b - a)
                if len - segPos >= remaining {
                    segPos += remaining
                    out.append(a + (b - a) * (segPos / max(len, 1e-9)))
                    break
                }
                remaining -= len - segPos
                seg += 1
                segPos = 0
            }
        }
        out.append(path[path.count - 1])
        return out
    }

    static func dropClose(_ pts: [SIMD2<Float>], minGap: Float) -> [SIMD2<Float>] {
        guard var last = pts.first else { return [] }
        var out = [last]
        for q in pts.dropFirst() where simdLength(q - last) >= minGap {
            out.append(q)
            last = q
        }
        return out
    }

    /// 꼭짓점 4~8개를 아무렇게나 이은 낙서 (부드럽게 다듬고 흔든다).
    static func scribble(rng: inout SeededRNG) -> [SIMD2<Float>] {
        let size = rng.uniform(20, 60)
        let k = 4 + Int(rng.next() % 5)
        let origin = SIMD2<Float>(rng.uniform(20, 100), rng.uniform(20, 70))
        var vertices: [SIMD2<Float>] = (0..<k).map { _ in
            origin + SIMD2(rng.uniform(0, size), rng.uniform(0, size))
        }
        // 모서리를 둥글게 (Chaikin 두 번)
        for _ in 0..<2 {
            var smoothed = [vertices[0]]
            for i in 0..<(vertices.count - 1) {
                let a = vertices[i], b = vertices[i + 1]
                smoothed.append(a * 0.75 + b * 0.25)
                smoothed.append(a * 0.25 + b * 0.75)
            }
            smoothed.append(vertices[vertices.count - 1])
            vertices = smoothed
        }
        var p = Perturbation()
        p.noise = 0.015
        let sampled = sampleAlong(vertices, size: size, p, rng: &rng)
        let noisy = sampled.map { $0 + SIMD2(rng.gaussian(), rng.gaussian()) * (p.noise * size) }
        return dropClose(noisy, minGap: p.minGap)
    }

    /// 제자리 잔떨림: 몇 mm 안에서 맴도는 걸음.
    static func jitter(rng: inout SeededRNG) -> [SIMD2<Float>] {
        var q = SIMD2<Float>(rng.uniform(20, 100), rng.uniform(20, 70))
        let center = q
        let count = 10 + Int(rng.next() % 40)
        var out = [q]
        for _ in 0..<count {
            q += SIMD2(rng.gaussian(), rng.gaussian()) * 0.6
            // 중심에서 3mm 넘게 멀어지지 않게 끌어당긴다
            let off = q - center
            let r = simdLength(off)
            if r > 3 { q = center + off / r * 3 }
            out.append(q)
        }
        return dropClose(out, minGap: 0.4)
    }

    /// 두 점 사이 곧은 획 (각도는 도, y 위쪽)
    static func line(angleDegrees: Float, length: Float, rng: inout SeededRNG) -> [SIMD2<Float>] {
        let a = angleDegrees * .pi / 180
        let start = SIMD2<Float>(rng.uniform(40, 80), rng.uniform(30, 60))
        let end = start + SIMD2(cosf(a), sinf(a)) * length
        var p = Perturbation()
        p.noise = 0.01
        let sampled = sampleAlong([start, end], size: length, p, rng: &rng)
        let noisy = sampled.map { $0 + SIMD2(rng.gaussian(), rng.gaussian()) * (p.noise * length) }
        return dropClose(noisy, minGap: p.minGap)
    }

    static func simdLength(_ v: SIMD2<Float>) -> Float { (v.x * v.x + v.y * v.y).squareRoot() }
}
