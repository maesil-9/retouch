import AppKit
import CMultitouch
import CryptoKit
import Foundation
import GestureEngine
import IOKit

/// 단조 시계 (초). 엔진, EventGate, 코어가 같은 시계를 쓴다.
public enum MonoClock {
    public static func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }
}

public struct TouchDevice: Sendable, Hashable {
    public var id: DeviceID
    public var kind: DeviceKind
    public var name: String
    public var transport: String
    public var familyID: Int
    public var surfaceMM: Vec2
    public var mtID: UInt64
    public var entryID: UInt64
}

/// MultitouchSupport 장치를 열고, 연결과 해제, 절전 복귀를 따라가며 TouchFrame을 내보낸다.
/// 비공개 API는 이 파일과 CMultitouch에만 있다.
public final class TouchHub: @unchecked Sendable {
    public static let shared = TouchHub()

    final class Handle {
        let ptr: UnsafeRawPointer
        let device: TouchDevice
        /// 장치 포인터를 살려 두는 목록
        let list: CFArray
        var lastFrame: Double = 0
        var frames = 0
        var dead = false
        init(ptr: UnsafeRawPointer, device: TouchDevice, list: CFArray) { self.ptr = ptr; self.device = device; self.list = list }
    }

    /// MT 콜백 스레드에서 불린다. 짧게 끝내야 한다.
    public var onFrame: ((TouchFrame) -> Void)?
    /// 메인 스레드에서 불린다
    public var onDevicesChanged: (([TouchDevice]) -> Void)?
    public var onLog: ((String) -> Void)?

    private let lock = NSLock()
    private var handles: [Handle] = []
    private var byPtr: [UnsafeRawPointer: Handle] = [:]
    private var notifyPort: IONotificationPortRef?
    private var addIter: io_iterator_t = 0
    private var termIter: io_iterator_t = 0
    private var lastRestart: Double = 0
    public private(set) var loadError: String?
    public private(set) var started = false

    public var devices: [TouchDevice] {
        lock.lock(); defer { lock.unlock() }
        return handles.filter { !$0.dead }.map(\.device)
    }

    /// 장치별 마지막 프레임 시각 (MonoClock)
    public var lastFrames: [DeviceID: Double] {
        lock.lock(); defer { lock.unlock() }
        var d: [DeviceID: Double] = [:]
        for h in handles where !h.dead && h.lastFrame > 0 { d[h.device.id] = max(d[h.device.id] ?? 0, h.lastFrame) }
        return d
    }

    @discardableResult
    public func start() -> Bool {
        if started { return true }
        if cmt_load() != 0 {
            loadError = String(cString: cmt_load_error())
            log("MultitouchSupport를 불러오지 못함: \(loadError ?? "")")
            return false
        }
        started = true
        cmt_set_handler(frameTrampoline)
        scan(reason: "시작")
        installHotplug()
        // 깨어난 뒤 장치를 다시 연다 (M0: 재연결 때마다 IOService가 새로 생겼다. 절전 복귀는 아직 실측 전)
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self?.restartAll(reason: "절전 복귀") }
            }
        }
        return true
    }

    public func stop() {
        lock.lock()
        let hs = handles
        handles.removeAll(); byPtr.removeAll()
        lock.unlock()
        for h in hs where !h.dead { _ = cmt_stop(h.ptr) }
    }

    /// 모든 장치를 멈추고 목록을 새로 받아 다시 시작한다 (절전 복귀, 프레임이 끊긴 장치)
    public func restartAll(reason: String) {
        let now = MonoClock.now()
        guard now - lastRestart > 2 else { return }
        lastRestart = now
        log("장치 다시 시작: \(reason)")
        stop()
        scan(reason: reason)
    }

    /// 목록을 받아 아직 핸들이 없는 장치를 연다
    private func scan(reason: String) {
        guard let list = cmt_copy_device_list() else { return }
        var created: [TouchDevice] = []
        for i in 0..<CFArrayGetCount(list) {
            guard let ptr = CFArrayGetValueAtIndex(list, i) else { continue }
            let dev = Self.describe(ptr)
            lock.lock()
            let known = handles.contains { !$0.dead && $0.device.entryID == dev.entryID }
            lock.unlock()
            if known { continue }
            let h = Handle(ptr: ptr, device: dev, list: list)
            lock.lock(); handles.append(h); byPtr[ptr] = h; lock.unlock()
            let r = cmt_start(ptr)
            log("장치 열림 (\(reason)): \(dev.name) [\(dev.kind.rawValue), \(dev.transport), Family \(dev.familyID)] 결과 \(r)")
            created.append(dev)
        }
        if !created.isEmpty { notifyChanged() }
    }

    private func notifyChanged() {
        let ds = devices
        DispatchQueue.main.async { self.onDevicesChanged?(ds) }
    }

    fileprivate func receive(_ dev: UnsafeRawPointer?, _ t: UnsafePointer<cmt_touch>?, _ n: Int32) {
        guard let dev else { return }
        let now = MonoClock.now()
        lock.lock()
        guard let h = byPtr[dev], !h.dead else { lock.unlock(); return }
        h.lastFrame = now
        h.frames += 1
        let device = h.device
        lock.unlock()

        var contacts: [Contact] = []
        if let t, n > 0 {
            contacts.reserveCapacity(Int(n))
            for i in 0..<Int(n) {
                let c = t[i]
                contacts.append(Contact(id: c.identifier, state: TouchState(rawValue: c.state) ?? .notTracking,
                                        position: Vec2(c.normalized.pos.x, c.normalized.pos.y),
                                        velocity: Vec2(c.normalized.vel.x, c.normalized.vel.y),
                                        size: c.size, majorAxis: c.major_axis, minorAxis: c.minor_axis, angle: c.angle))
            }
        }
        onFrame?(TouchFrame(device: device.id, kind: device.kind, time: now, surfaceMM: device.surfaceMM, contacts: contacts))
    }

    // MARK: 장치 정보

    static func describe(_ ptr: UnsafeRawPointer) -> TouchDevice {
        let svc = cmt_service(ptr)
        var entry: UInt64 = 0
        if svc != 0 { IORegistryEntryGetRegistryEntryID(svc, &entry) }
        let reg = Registry(svc)
        var w: Int32 = 0, h: Int32 = 0
        cmt_surface(ptr, &w, &h)
        if w == 0 { w = Int32(reg.int("Sensor Surface Width") ?? 0) }
        if h == 0 { h = Int32(reg.int("Sensor Surface Height") ?? 0) }
        var mtid = cmt_device_id(ptr)
        if mtid == 0 { mtid = reg.uint64("Multitouch ID") ?? 0 }
        var family = Int(cmt_family_id(ptr))
        if family < 0 { family = reg.int("Family ID") ?? -1 }
        let builtIn = cmt_is_builtin(ptr) || (reg.bool("MT Built-In") ?? false)
        let usage = reg.usagePairs()
        let transport = reg.string("Transport") ?? "?"

        // 능력으로 구분한다: 내장 여부, HID Digitizer/Touch Pad, Magic Mouse Family
        let kind: DeviceKind
        if builtIn { kind = .builtinTrackpad }
        else if [112, 113].contains(family) { kind = .magicMouse }
        else if usage.contains([13, 5]) { kind = .magicTrackpad }
        else { kind = .otherTrackpad }

        // 같은 기기는 일련번호로 알아본다 (MT 장치 ID는 연결 방식마다 다르다). 원문 대신 해시를 쓴다.
        let id: DeviceID
        if builtIn {
            id = .builtin
        } else if let serial = reg.string("SerialNumber") ?? reg.parentString("SerialNumber"), !serial.isEmpty {
            let digest = SHA256.hash(data: Data(serial.utf8)).prefix(5).map { String(format: "%02x", $0) }.joined()
            id = DeviceID("\(kind == .magicMouse ? "mouse" : "trackpad")-\(digest)")
        } else {
            id = DeviceID("mt-\(mtid & 0x00FF_FFFF_FFFF_FFFF)")
        }
        let name: String
        switch kind {
        case .builtinTrackpad: name = String(localized: "내장 트랙패드")
        case .magicTrackpad: name = "Magic Trackpad"
        case .magicMouse: name = "Magic Mouse"
        case .otherTrackpad: name = String(localized: "트랙패드")
        }
        return TouchDevice(id: id, kind: kind, name: name, transport: transport, familyID: family,
                           surfaceMM: Vec2(Float(w) / 100, Float(h) / 100), mtID: mtid, entryID: entry)
    }

    // MARK: 연결과 해제

    private func installHotplug() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notifyPort = port
        IONotificationPortSetDispatchQueue(port, DispatchQueue.main)
        let me = Unmanaged.passUnretained(self).toOpaque()
        IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, IOServiceMatching("AppleMultitouchDevice"), { refcon, iter in
            Unmanaged<TouchHub>.fromOpaque(refcon!).takeUnretainedValue().serviceEvent(iter, matched: true, arming: false)
        }, me, &addIter)
        serviceEvent(addIter, matched: true, arming: true)
        IOServiceAddMatchingNotification(port, kIOTerminatedNotification, IOServiceMatching("AppleMultitouchDevice"), { refcon, iter in
            Unmanaged<TouchHub>.fromOpaque(refcon!).takeUnretainedValue().serviceEvent(iter, matched: false, arming: false)
        }, me, &termIter)
        serviceEvent(termIter, matched: false, arming: true)
    }

    private func serviceEvent(_ iter: io_iterator_t, matched: Bool, arming: Bool) {
        var entries: Set<UInt64> = []
        var svc = IOIteratorNext(iter)
        while svc != 0 {
            var entry: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(svc, &entry)
            entries.insert(entry)
            IOObjectRelease(svc)
            svc = IOIteratorNext(iter)
        }
        guard !arming, !entries.isEmpty else { return }
        if matched {
            // M0: 연결 알림 0.3초 뒤의 목록에는 매번 새 장치가 있었다. 없으면 몇 번 더 본다.
            scheduleScan(wanted: entries, delays: [0.3, 0.8, 1.5, 3.0])
        } else {
            lock.lock()
            for h in handles where entries.contains(h.device.entryID) {
                h.dead = true
                byPtr[h.ptr] = nil
            }
            handles.removeAll { $0.dead }
            lock.unlock()
            log("장치 해제: \(entries.count)개")
            notifyChanged()
        }
    }

    private func scheduleScan(wanted: Set<UInt64>, delays: [Double]) {
        guard let first = delays.first else {
            log("연결된 장치를 열지 못함")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + first) {
            self.scan(reason: "연결")
            self.lock.lock()
            let missing = wanted.filter { e in !self.handles.contains { $0.device.entryID == e && !$0.dead } }
            self.lock.unlock()
            if !missing.isEmpty { self.scheduleScan(wanted: Set(missing), delays: Array(delays.dropFirst())) }
        }
    }

    private func log(_ s: String) {
        if let onLog { onLog(s) }
    }
}

struct Registry {
    let svc: io_registry_entry_t
    init(_ s: io_registry_entry_t) { svc = s }
    func any(_ key: String) -> Any? {
        guard svc != 0 else { return nil }
        return IORegistryEntryCreateCFProperty(svc, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
    func string(_ k: String) -> String? { any(k) as? String }
    func int(_ k: String) -> Int? { (any(k) as? NSNumber)?.intValue }
    func uint64(_ k: String) -> UInt64? { (any(k) as? NSNumber)?.uint64Value }
    func bool(_ k: String) -> Bool? { (any(k) as? NSNumber)?.boolValue }
    func usagePairs() -> [[Int]] {
        guard let arr = any("DeviceUsagePairs") as? [[String: Any]] else { return [] }
        return arr.map { [($0["DeviceUsagePage"] as? NSNumber)?.intValue ?? -1, ($0["DeviceUsage"] as? NSNumber)?.intValue ?? -1] }
    }
    /// 위쪽 서비스에서 찾는다 (블루투스에서는 일련번호가 HID 서비스에만 있을 수 있다)
    func parentString(_ k: String) -> String? {
        guard svc != 0 else { return nil }
        let v = IORegistryEntrySearchCFProperty(svc, kIOServicePlane, k as CFString, kCFAllocatorDefault,
                                                IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents))
        return v as? String
    }
}

private let frameTrampoline: cmt_frame_handler = { dev, touches, count, _, _ in
    TouchHub.shared.receive(dev, touches, count)
}
