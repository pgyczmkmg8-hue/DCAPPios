import Foundation
import Network

// MARK: - 인증 프록시용 로컬 중계
// WKWebView(WebKit 네트워크 프로세스)는 외부 프록시의 아이디·비밀번호를 보내지 못해서 인증이 필요한 SOCKS5/HTTP(S) 프록시에 연결하면 멈춘다.
// 그래서 앱 안에 인증 없는 로컬 SOCKS5 서버(127.0.0.1)를 띄우고, 웹뷰는 이 중계에 연결한다.
// 중계는 요청마다 외부 프록시에 (SOCKS5: 아이디·비밀번호 인증 / HTTP: Proxy-Authorization Basic) 연결해 양쪽 바이트를 그대로 전달한다.

nonisolated final class ExternalProxyBridge: @unchecked Sendable {
    static let shared = ExternalProxyBridge()

    private let queue = DispatchQueue(label: "dcapp.proxy-bridge")
    private var listener: NWListener?
    private var pending: NWListener?
    private var generation = UUID()
    private var port: UInt16 = 0
    private var conns: [ObjectIdentifier: NWConnection] = [:]
    private let lock = NSLock()

    struct Upstream: Sendable {
        var mode: String      // socks5 / http / https
        var host: String
        var port: UInt16
        var user: String
        var pass: String
    }
    private var upstream: Upstream?

    @MainActor
    var isReady: Bool {
        guard let listener, case .ready = listener.state else { return false }
        return port > 0 && listener.port?.rawValue == port
    }

    /// 리스너 교체와 준비 완료 처리는 터널 설정과 같은 액터에서 직렬화한다.
    @MainActor
    func start(mode: String, host: String, port: UInt16, user: String, pass: String) async -> UInt16? {
        guard !Task.isCancelled else { return nil }
        if isReady, let up = upstream, up.mode == mode, up.host == host, up.port == port,
           up.user.utf8.elementsEqual(user.utf8), up.pass.utf8.elementsEqual(pass.utf8), self.port > 0 {
            return self.port
        }
        stop()
        let current = generation
        let config = Upstream(mode: mode, host: host, port: port, user: user, pass: pass)
        do {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
            let l = try NWListener(using: params)
            pending = l
            l.newConnectionHandler = { [weak self] c in
                Task { @MainActor in
                    guard let self, self.generation == current, self.listener != nil else { c.cancel(); return }
                    self.accept(c, upstream: config)
                }
            }
            let result: UInt16? = await withCheckedContinuation { (cont: CheckedContinuation<UInt16?, Never>) in
                let once = OnceBox()
                l.stateUpdateHandler = { [weak l] state in
                    switch state {
                    case .ready: once.run { cont.resume(returning: l?.port?.rawValue) }
                    case .failed, .cancelled: once.run { cont.resume(returning: nil) }
                    default: break
                    }
                }
                l.start(queue: queue)
                queue.asyncAfter(deadline: .now() + 5) { once.run { cont.resume(returning: nil) } }
            }
            guard !Task.isCancelled, generation == current, case .ready = l.state, let result, result > 0 else {
                if generation == current { pending = nil }
                l.cancel()
                return nil
            }
            pending = nil
            upstream = config
            listener = l
            self.port = result
            return result
        } catch {
            return nil
        }
    }

    @MainActor
    func stop() {
        generation = UUID()
        pending?.cancel()
        pending = nil
        listener?.cancel()
        listener = nil
        port = 0
        upstream = nil
        lock.lock()
        let cs = conns
        conns = [:]
        lock.unlock()
        cs.values.forEach { $0.cancel() }
    }

    private final class OnceBox: @unchecked Sendable {
        private var done = false
        private let l = NSLock()
        func run(_ f: () -> Void) { l.lock(); let go = !done; done = true; l.unlock(); if go { f() } }
    }

    // MARK: 연결 처리

    private func track(_ c: NWConnection) { lock.lock(); conns[ObjectIdentifier(c)] = c; lock.unlock() }
    private func untrack(_ c: NWConnection) { lock.lock(); conns[ObjectIdentifier(c)] = nil; lock.unlock() }

    private func accept(_ client: NWConnection, upstream: Upstream) {
        track(client)
        client.start(queue: queue)
        Task.detached { [weak self] in
            guard let self else { client.cancel(); return }
            await self.serve(client, upstream: upstream)
            client.cancel(); self.untrack(client)
        }
    }

    private func serve(_ client: NWConnection, upstream up: Upstream) async {
        do {
            // 1) SOCKS5 인사: 인증 없음으로 답함
            let greet = try await client.readExactly(2)
            guard greet[0] == 5 else { return }
            _ = try await client.readExactly(Int(greet[1]))
            try await client.writeAll(Data([5, 0]))
            // 2) 연결 요청
            let head = try await client.readExactly(4)
            guard head[0] == 5, head[1] == 1 else { try await client.writeAll(Data([5, 7, 0, 1, 0, 0, 0, 0, 0, 0])); return }
            var host = ""
            switch head[3] {
            case 1: host = try await client.readExactly(4).map(String.init).joined(separator: ".")
            case 3:
                let n = Int(try await client.readExactly(1)[0])
                host = String(decoding: try await client.readExactly(n), as: UTF8.self)
            case 4:
                let b = try await client.readExactly(16)
                host = stride(from: 0, to: 16, by: 2).map { String(format: "%x", Int(b[$0]) << 8 | Int(b[$0 + 1])) }.joined(separator: ":")
            default: return
            }
            let pb = try await client.readExactly(2)
            let port = UInt16(pb[0]) << 8 | UInt16(pb[1])
            // 3) 외부 프록시에 인증해서 연결
            let remote = try await connectUpstream(up, targetHost: host, targetPort: port)
            track(remote)
            defer { remote.cancel(); untrack(remote) }
            try await client.writeAll(Data([5, 0, 0, 1, 0, 0, 0, 0, 0, 0]))
            // 4) 양쪽 전달
            await withTaskGroup(of: Void.self) { g in
                g.addTask { await Self.pump(from: client, to: remote) }
                g.addTask { await Self.pump(from: remote, to: client) }
                await g.next()
                client.cancel(); remote.cancel()
                await g.waitForAll()
            }
        } catch {
            try? await client.writeAll(Data([5, 1, 0, 1, 0, 0, 0, 0, 0, 0]))
        }
    }

    private static func pump(from a: NWConnection, to b: NWConnection) async {
        while let d = try? await a.readSome(), !d.isEmpty {
            if (try? await b.writeAll(d)) == nil { break }
        }
    }

    private func connectUpstream(_ up: Upstream, targetHost: String, targetPort: UInt16) async throws -> NWConnection {
        let params: NWParameters = up.mode == "https" ? NWParameters(tls: NWProtocolTLS.Options(), tcp: NWProtocolTCP.Options()) : .tcp
        let c = NWConnection(host: NWEndpoint.Host(up.host), port: NWEndpoint.Port(rawValue: up.port)!, using: params)
        try await c.waitReady(timeout: 12)
        if up.mode == "socks5" {
            let hasAuth = !up.user.isEmpty
            try await c.writeAll(Data(hasAuth ? [5, 2, 0, 2] : [5, 1, 0]))
            let m = try await c.readExactly(2)
            if m[1] == 2 {
                let u = Array(up.user.utf8), p = Array(up.pass.utf8)
                try await c.writeAll(Data([1, UInt8(min(u.count, 255))] + u.prefix(255) + [UInt8(min(p.count, 255))] + p.prefix(255)))
                let r = try await c.readExactly(2)
                guard r[1] == 0 else { c.cancel(); throw BridgeError.auth }
            } else if m[1] != 0 { c.cancel(); throw BridgeError.auth }
            let hb = Array(targetHost.utf8)
            try await c.writeAll(Data([5, 1, 0, 3, UInt8(min(hb.count, 255))] + hb.prefix(255) + [UInt8(targetPort >> 8), UInt8(targetPort & 0xff)]))
            let h = try await c.readExactly(4)
            guard h[1] == 0 else { c.cancel(); throw BridgeError.refused }
            switch h[3] {
            case 1: _ = try await c.readExactly(4 + 2)
            case 3: let n = Int(try await c.readExactly(1)[0]); _ = try await c.readExactly(n + 2)
            case 4: _ = try await c.readExactly(16 + 2)
            default: break
            }
            return c
        }
        // HTTP / HTTPS 프록시: CONNECT + Proxy-Authorization
        var req = "CONNECT \(targetHost):\(targetPort) HTTP/1.1\r\nHost: \(targetHost):\(targetPort)\r\nProxy-Connection: keep-alive\r\n"
        if !up.user.isEmpty { req += "Proxy-Authorization: Basic \(Data("\(up.user):\(up.pass)".utf8).base64EncodedString())\r\n" }
        req += "\r\n"
        try await c.writeAll(Data(req.utf8))
        var buf = Data()
        while buf.range(of: Data("\r\n\r\n".utf8)) == nil {
            guard buf.count < 8192, let d = try await c.readSome(), !d.isEmpty else { c.cancel(); throw BridgeError.refused }
            buf.append(d)
        }
        let line = String(decoding: buf.prefix(while: { $0 != 13 }), as: UTF8.self)
        guard line.contains(" 200") else { c.cancel(); throw line.contains(" 407") ? BridgeError.auth : BridgeError.refused }
        return c
    }

    enum BridgeError: Error { case auth, refused, closed, timeout }
}

// MARK: NWConnection async 도우미

private extension NWConnection {
    func waitReady(timeout: Double) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            final class Once { var done = false; let l = NSLock(); func run(_ f: () -> Void) { l.lock(); let go = !done; done = true; l.unlock(); if go { f() } } }
            let once = Once()
            stateUpdateHandler = { state in
                switch state {
                case .ready: once.run { cont.resume() }
                case .failed(let e): once.run { cont.resume(throwing: e) }
                case .cancelled: once.run { cont.resume(throwing: ExternalProxyBridge.BridgeError.closed) }
                default: break
                }
            }
            start(queue: DispatchQueue(label: "dcapp.proxy-bridge.up"))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { once.run { self.cancel(); cont.resume(throwing: ExternalProxyBridge.BridgeError.timeout) } }
        }
    }

    /// 한 덩어리 읽기. 끝났으면 nil
    func readSome() async throws -> Data? {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data?, Error>) in
            receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                if let error { cont.resume(throwing: error) }
                else if let data, !data.isEmpty { cont.resume(returning: data) }
                else if isComplete { cont.resume(returning: nil) }
                else { cont.resume(returning: Data()) }
            }
        }
    }

    func readExactly(_ n: Int) async throws -> Data {
        if n == 0 { return Data() }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            receive(minimumIncompleteLength: n, maximumLength: n) { data, _, _, error in
                if let error { cont.resume(throwing: error) }
                else if let data, data.count == n { cont.resume(returning: data) }
                else { cont.resume(throwing: ExternalProxyBridge.BridgeError.closed) }
            }
        }
    }

    func writeAll(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            send(content: data, completion: .contentProcessed { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            })
        }
    }
}
