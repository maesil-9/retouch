import Foundation

public enum CoreClientError: Error, LocalizedError {
    case unreachable(String)
    case timeout
    case badReply

    public var errorDescription: String? {
        switch self {
        case .unreachable(let s): String(localized: "코어에 연결할 수 없습니다: \(s)")
        case .timeout: String(localized: "코어가 제때 답하지 않았습니다")
        case .badReply: String(localized: "코어의 답을 읽을 수 없습니다")
        }
    }
}

/// 코어에 XPC로 묻는다. 매 요청마다 짧게 연결한다 (코어가 다시 떠도 문제없게).
public final class CoreClient: @unchecked Sendable {
    public static let shared = CoreClient()
    private let lock = NSLock()
    private var connection: NSXPCConnection?

    public init() {}

    private func conn() -> NSXPCConnection {
        lock.lock(); defer { lock.unlock() }
        if let c = connection { return c }
        let c = NSXPCConnection(machServiceName: RetouchIPC.machServiceName, options: [])
        c.remoteObjectInterface = NSXPCInterface(with: RetouchCoreProtocol.self)
        if let req = CodeIdentity.peerRequirement() { c.setCodeSigningRequirement(req) }
        c.invalidationHandler = { [weak self] in self?.drop() }
        c.interruptionHandler = { [weak self] in self?.drop() }
        c.resume()
        connection = c
        return c
    }

    private func drop() {
        lock.lock(); connection = nil; lock.unlock()
    }

    /// 동기 요청 (명령줄 도구, 훅). timeout 안에 답이 없으면 오류
    public func requestSync(_ req: IPCRequest, timeout: TimeInterval) throws -> IPCResponse {
        let data = try JSONEncoder().encode(req)
        let sem = DispatchSemaphore(value: 0)
        let box = ResultBox()
        let proxy = conn().remoteObjectProxyWithErrorHandler { err in
            box.set(.failure(CoreClientError.unreachable(err.localizedDescription)))
            sem.signal()
        } as? RetouchCoreProtocol
        guard let proxy else { throw CoreClientError.unreachable(String(localized: "프록시 없음")) }
        proxy.send(data) { reply in
            if let r = try? JSONDecoder().decode(IPCResponse.self, from: reply) {
                box.set(.success(r))
            } else {
                box.set(.failure(CoreClientError.badReply))
            }
            sem.signal()
        }
        if sem.wait(timeout: .now() + timeout) == .timedOut { throw CoreClientError.timeout }
        return try box.get()
    }

    public func request(_ req: IPCRequest, timeout: TimeInterval = 3) async throws -> IPCResponse {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                do { cont.resume(returning: try self.requestSync(req, timeout: timeout)) } catch { cont.resume(throwing: error) }
            }
        }
    }

    private final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<IPCResponse, Error>?
        func set(_ r: Result<IPCResponse, Error>) { lock.lock(); if result == nil { result = r }; lock.unlock() }
        func get() throws -> IPCResponse {
            lock.lock(); defer { lock.unlock() }
            guard let r = result else { throw CoreClientError.timeout }
            return try r.get()
        }
    }
}
