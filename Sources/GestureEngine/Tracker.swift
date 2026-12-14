/// 접촉 id를 따라가며 고정, 이동, 탭을 판단할 재료를 모은다. 장치마다 하나.
public struct TrackedContact: Sendable {
    public let id: Int32
    public let began: Double
    public var lastSeen: Double
    /// 착지 위치와 현재 위치 (mm, 원점 왼쪽 아래)
    public let startMM: Vec2
    public var posMM: Vec2
    public var normalized: Vec2
    /// 착지 위치에서 가장 멀리 간 거리
    public var travel: Float = 0
    /// 마지막으로 fixDrift 넘게 움직인 뒤 멈춰 있기 시작한 시각과 위치
    public var stillSince: Double
    public var anchorMM: Vec2
    public var size: Float
    public var major: Float
    public var isPalm = false
    /// 지금 손바닥 모양(크기나 장축이 큼)이 이어지기 시작한 시각
    public var palmLikeSince: Double?
    public var inEdge = false
    /// 이 접촉이 살아 있는 동안의 최대 동시 접촉 수 (손바닥 제외, 자신 포함)
    public var maxConcurrent = 1
    /// 착지 순간 함께 닿아 있던 접촉과 그때 고정이었는지
    public var companionsAtBegin: [Int32: Bool] = [:]
    /// 다른 제스처가 이미 이 접촉을 썼다
    public var consumed = false

    public func isFixed(at time: Double, _ p: Params) -> Bool {
        time - stillSince >= p.fixStill
    }

    public func duration(at time: Double) -> Double { time - began }
    public var net: Vec2 { posMM - startMM }
}

public struct LiftEvent: Sendable {
    public var contact: TrackedContact
    public var time: Double
    public var duration: Double { time - contact.began }
}

public struct TrackedFrame: Sendable {
    public var device: DeviceID
    public var kind: DeviceKind
    public var time: Double
    public var surfaceMM: Vec2
    /// 닿아 있는 손가락 (손바닥과 가장자리 접촉 제외), x 순서
    public var fingers: [TrackedContact]
    /// 손바닥과 가장자리 접촉까지 포함한 전부
    public var all: [TrackedContact]
    public var began: [Int32]
    public var lifted: [LiftEvent]
    /// 최근 1초 안에 뗀 손가락 (이번 프레임 포함)
    public var recentLifts: [LiftEvent]

    public func finger(_ id: Int32) -> TrackedContact? { fingers.first { $0.id == id } }
    public var palmCount: Int { all.filter(\.isPalm).count }
}

public struct Tracker: Sendable {
    public private(set) var contacts: [Int32: TrackedContact] = [:]
    /// 최근에 뗀 접촉 (두 번 탭 판정용)
    public private(set) var recentLifts: [LiftEvent] = []

    public init() {}

    public mutating func reset() {
        contacts.removeAll()
        recentLifts.removeAll()
    }

    public mutating func markConsumed(_ ids: [Int32]) {
        for id in ids { contacts[id]?.consumed = true }
        // 마지막 손가락을 떼는 프레임에 인식된 제스처는 이미 떨어진 접촉을 쓴다. 다른 인식기가 다시 쓰지 않게 표시한다
        for i in recentLifts.indices where ids.contains(recentLifts[i].contact.id) { recentLifts[i].contact.consumed = true }
    }

    public mutating func update(_ frame: TouchFrame, _ p: Params) -> TrackedFrame {
        let t = frame.time
        let surface = frame.surfaceMM
        var seen = Set<Int32>()
        var began: [Int32] = []

        for c in frame.contacts where c.state.isTouching {
            seen.insert(c.id)
            let mm = c.position * surface
            if var tc = contacts[c.id] {
                tc.lastSeen = t
                tc.posMM = mm
                tc.normalized = c.position
                tc.travel = max(tc.travel, simdLength(mm - tc.startMM))
                if simdLength(mm - tc.anchorMM) > p.fixDrift {
                    tc.anchorMM = mm
                    tc.stillSince = t
                }
                tc.size = max(tc.size, c.size)
                tc.major = max(tc.major, c.majorAxis)
                if !tc.isPalm {
                    if c.size >= p.palmSize || c.majorAxis >= p.palmMajor {
                        let since = tc.palmLikeSince ?? t
                        tc.palmLikeSince = since
                        tc.isPalm = t - since >= p.palmConfirm
                    } else {
                        tc.palmLikeSince = nil
                    }
                }
                contacts[c.id] = tc
            } else {
                var tc = TrackedContact(id: c.id, began: t, lastSeen: t, startMM: mm, posMM: mm, normalized: c.position,
                                        stillSince: t, anchorMM: mm, size: c.size, major: c.majorAxis)
                if c.size >= p.palmSize || c.majorAxis >= p.palmMajor { tc.palmLikeSince = t }
                // 내장 트랙패드 아래 가장자리에 착지한 접촉은 손바닥이나 엄지로 본다
                tc.inEdge = frame.kind == .builtinTrackpad && mm.y < p.edgeZone
                for (id, other) in contacts where !other.isPalm && !other.inEdge {
                    tc.companionsAtBegin[id] = other.isFixed(at: t, p)
                }
                contacts[c.id] = tc
                began.append(c.id)
            }
        }

        var lifted: [LiftEvent] = []
        for (id, tc) in contacts where !seen.contains(id) {
            lifted.append(LiftEvent(contact: tc, time: t))
            contacts[id] = nil
        }
        lifted.sort { $0.contact.posMM.x < $1.contact.posMM.x }

        // 동시 접촉 수 갱신
        let fingerIDs = contacts.values.filter { !$0.isPalm && !$0.inEdge }.map(\.id)
        for id in fingerIDs { contacts[id]!.maxConcurrent = max(contacts[id]!.maxConcurrent, fingerIDs.count) }

        recentLifts.append(contentsOf: lifted.filter { !$0.contact.isPalm && !$0.contact.inEdge })
        recentLifts.removeAll { t - $0.time > 1.0 }

        let all = contacts.values.sorted { $0.posMM.x < $1.posMM.x }
        return TrackedFrame(device: frame.device, kind: frame.kind, time: t, surfaceMM: surface,
                            fingers: all.filter { !$0.isPalm && !$0.inEdge }, all: all, began: began,
                            lifted: lifted.filter { !$0.contact.isPalm && !$0.contact.inEdge }, recentLifts: recentLifts)
    }
}

@inline(__always) func simdLength(_ v: Vec2) -> Float { (v.x * v.x + v.y * v.y).squareRoot() }
