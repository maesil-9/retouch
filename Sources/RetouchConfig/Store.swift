import Foundation

public enum RetouchPaths {
    /// 시험용으로 코어만 바꿀 수 있다 (RetouchCore --home). 명령줄 도구와 훅은 바꾸지 않는다
    nonisolated(unsafe) public static var overrideHome: URL?
    public static var home: URL { overrideHome ?? FileManager.default.homeDirectoryForCurrentUser }
    public static var support: URL { home.appendingPathComponent("Library/Application Support/Retouch", isDirectory: true) }
    public static var config: URL { support.appendingPathComponent("config.json") }
    /// 문자 학습으로 저장한 내 글씨
    public static var handwriting: URL { support.appendingPathComponent("handwriting.json") }
    public static var state: URL { support.appendingPathComponent("state", isDirectory: true) }
    /// 멈춤 상태. 코어가 죽어도 훅이 이것을 읽어 판단한다
    public static var freezeState: URL { state.appendingPathComponent("freeze.json") }
    /// 사람이 ✓로 확인한 안전 설정
    public static var confirmedSafety: URL { state.appendingPathComponent("confirmed-safety.json") }
    public static var heartbeat: URL { state.appendingPathComponent("core-heartbeat.json") }
    public static var logs: URL { home.appendingPathComponent("Library/Logs/Retouch", isDirectory: true) }
    public static var audit: URL { logs.appendingPathComponent("audit.jsonl") }
    public static var recordings: URL { support.appendingPathComponent("Recordings", isDirectory: true) }

    public static func ensure() {
        for d in [support, state, logs, recordings] {
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
    }
}

/// 설정 파일 읽기, 쓰기, 감시. 깨진 JSON이면 마지막 정상 설정을 유지하고 오류를 알린다.
public final class ConfigStore: @unchecked Sendable {
    public private(set) var config: RetouchConfiguration
    public private(set) var lastError: String?
    public let url: URL

    private let lock = NSLock()
    private var source: DispatchSourceFileSystemObject?
    private var dirSource: DispatchSourceFileSystemObject?
    private var lastData: Data?
    private let queue = DispatchQueue(label: "retouch.config")
    public var onChange: ((RetouchConfiguration, String?) -> Void)?

    public init(url: URL = RetouchPaths.config) {
        self.url = url
        self.config = RetouchConfiguration()
        RetouchPaths.ensure()
        reload()
    }

    /// 파일이 없으면 기본 설정을 쓴다
    @discardableResult
    public func reload() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: url) else {
            if !FileManager.default.fileExists(atPath: url.path) {
                config = RetouchConfiguration()
                lastError = nil
                try? write(config)
                return true
            }
            lastError = String(localized: "설정 파일을 읽을 수 없습니다")
            return false
        }
        if data == lastData { return false }
        do {
            let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let v = raw?["version"] as? Int ?? 1
            let c = try RetouchConfiguration.decode(data)
            if v < RetouchConfiguration.currentVersion {
                // 마이그레이션: 바꾸기 전 파일을 .bak로 남긴다
                try? data.write(to: url.appendingPathExtension("bak"))
                try? write(c)
            }
            config = c
            lastData = data
            lastError = nil
            return true
        } catch {
            lastError = String(localized: "설정 파일 오류: \(error.localizedDescription). 마지막 정상 설정을 씁니다")
            return false
        }
    }

    public func save(_ c: RetouchConfiguration) throws {
        lock.lock(); defer { lock.unlock() }
        try write(c)
        config = c
        lastError = nil
    }

    private func write(_ c: RetouchConfiguration) throws {
        let data = try c.encoded()
        try data.write(to: url, options: .atomic)
        lastData = data
    }

    /// 파일과 폴더를 감시한다 (편집기가 원자적으로 바꿔 쓰는 경우도 잡는다)
    public func watch() {
        let dirFD = open(url.deletingLastPathComponent().path, O_EVTONLY)
        guard dirFD >= 0 else { return }
        let ds = DispatchSource.makeFileSystemObjectSource(fileDescriptor: dirFD, eventMask: [.write, .rename, .delete], queue: queue)
        ds.setEventHandler { [weak self] in self?.changed() }
        ds.setCancelHandler { close(dirFD) }
        ds.resume()
        dirSource = ds
        rewatchFile()
    }

    private func rewatchFile() {
        source?.cancel()
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .rename, .delete], queue: queue)
        s.setEventHandler { [weak self] in self?.changed() }
        s.setCancelHandler { close(fd) }
        s.resume()
        source = s
    }

    private func changed() {
        // 편집기가 쓰는 도중일 수 있으니 잠깐 기다린다
        queue.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            self.rewatchFile()
            let changed = self.reload()
            if changed || self.lastError != nil { self.onChange?(self.config, self.lastError) }
        }
    }
}

/// JSON 파일 하나를 원자적으로 읽고 쓰는 도우미
public enum JSONFile {
    public static func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }

    public static func write<T: Encodable>(_ value: T, to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try enc.encode(value).write(to: url, options: .atomic)
    }
}
