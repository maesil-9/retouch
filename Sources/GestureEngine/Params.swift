/// 설계서 '타이밍 매개변수' 표의 값. 시간은 초, 거리는 mm.
public struct Params: Sendable, Equatable, Codable {
    public var fixStill: Double = 0.090
    public var fixDrift: Float = 2.5
    public var tapMax: Double = 0.180
    public var tapTravel: Float = 4.0
    public var doubleTapGap: Double = 0.280
    public var slideMin: Float = 12
    public var sideGap: Float = 9
    /// 네 손가락 길게 누르기 (지켜보기)
    public var holdMin: Double = 0.500
    /// 세 손가락 길게 누르기 (이거). 세 손가락을 잠깐 얹는 일이 잦아 네 손가락보다 길게 둔다
    public var pointHold: Double = 1.200
    public var palmCover: Double = 0.300
    /// 내장 트랙패드에서 손 덮기를 '멈춰'로 인정하는 시간. 키보드 바로 아래라 우연히 닿는 손이 많아 더 길게 둔다
    public var palmCoverBuiltin: Double = 0.500
    /// 내장 트랙패드에서 '멈춰'에 필요한 접촉 수 (그중 하나는 아래 가장자리 밖의 손바닥). 손가락까지 편 손 전체
    public var palmContactsBuiltin: Int = 4
    /// 내장 트랙패드에서 한 손으로 보는 접촉들의 최대 가로 폭. 양쪽 끝에 얹은 두 손바닥을 거른다
    public var palmSpan: Float = 120
    public var edgeZone: Float = 12
    public var gateHold: Double = 0.060
    public var pressHold: Double = 0.250

    /// 손가락 동시 착지로 보는 간격 (세 손가락 탭, 네 손가락 탭, 그리기 자세)
    public var together: Double = 0.120
    /// 함께 뗀 것으로 보는 간격 (최소화, 확대)
    public var liftTogether: Double = 0.150
    /// 그리기 자세의 최소 손가락 간격 (검지와 약지, 또는 벌린 검지와 중지)
    public var drawSpread: Float = 26
    /// 그리기로 인정하는 중점 최소 이동
    public var drawStart: Float = 6
    /// 손바닥으로 보는 접촉 크기와 장축(mm). M0 녹화에서 손가락은 크기 1.5, 장축 11mm를 넘지 않았다
    public var palmSize: Float = 2.6
    public var palmMajor: Float = 18
    /// 손바닥 모양이 이만큼 이어져야 손바닥으로 본다. M0 녹화에서 두 손가락이 붙는 순간 장축이 25mm로 3프레임(24ms) 튀었다
    public var palmConfirm: Double = 0.050
    /// 오른쪽 가장자리 (알림 센터 쓸기와 겹치지 않게 그리기에서 뺀다)
    public var rightEdge: Float = 10

    public init() {}

    enum CodingKeys: String, CodingKey { case fixStill, fixDrift, tapMax, tapTravel, doubleTapGap, slideMin, sideGap, holdMin, pointHold, palmCover, palmCoverBuiltin, palmContactsBuiltin, palmSpan, edgeZone, gateHold, pressHold, together, liftTogether, drawSpread, drawStart, palmSize, palmMajor, palmConfirm, rightEdge }

    /// 빠진 키는 기본값을 쓴다 (설정 파일에 일부만 적어도 된다)
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try c.decodeIfPresent(Double.self, forKey: .fixStill) { fixStill = v }
        if let v = try c.decodeIfPresent(Float.self, forKey: .fixDrift) { fixDrift = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .tapMax) { tapMax = v }
        if let v = try c.decodeIfPresent(Float.self, forKey: .tapTravel) { tapTravel = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .doubleTapGap) { doubleTapGap = v }
        if let v = try c.decodeIfPresent(Float.self, forKey: .slideMin) { slideMin = v }
        if let v = try c.decodeIfPresent(Float.self, forKey: .sideGap) { sideGap = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .holdMin) { holdMin = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .pointHold) { pointHold = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .palmCover) { palmCover = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .palmCoverBuiltin) { palmCoverBuiltin = v }
        if let v = try c.decodeIfPresent(Int.self, forKey: .palmContactsBuiltin) { palmContactsBuiltin = v }
        if let v = try c.decodeIfPresent(Float.self, forKey: .palmSpan) { palmSpan = v }
        if let v = try c.decodeIfPresent(Float.self, forKey: .edgeZone) { edgeZone = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .gateHold) { gateHold = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .pressHold) { pressHold = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .together) { together = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .liftTogether) { liftTogether = v }
        if let v = try c.decodeIfPresent(Float.self, forKey: .drawSpread) { drawSpread = v }
        if let v = try c.decodeIfPresent(Float.self, forKey: .drawStart) { drawStart = v }
        if let v = try c.decodeIfPresent(Float.self, forKey: .palmSize) { palmSize = v }
        if let v = try c.decodeIfPresent(Float.self, forKey: .palmMajor) { palmMajor = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .palmConfirm) { palmConfirm = v }
        if let v = try c.decodeIfPresent(Float.self, forKey: .rightEdge) { rightEdge = v }
    }

    /// 감도 슬라이더. 1보다 크면 더 쉽게 인식한다. 멈춤(palmCover, palmCoverBuiltin 등)과 승인 임계값은 바꾸지 않는다.
    public func scaled(by sensitivity: Double) -> Params {
        let s = max(0.5, min(2.0, sensitivity))
        var p = self
        p.fixStill = fixStill / s
        p.fixDrift = fixDrift * Float(s)
        p.tapMax = tapMax * s
        p.tapTravel = tapTravel * Float(s)
        p.doubleTapGap = doubleTapGap * s
        p.slideMin = slideMin / Float(s)
        p.sideGap = sideGap / Float(s)
        p.holdMin = holdMin / s
        p.pointHold = pointHold / s
        p.drawStart = drawStart / Float(s)
        return p
    }
}
