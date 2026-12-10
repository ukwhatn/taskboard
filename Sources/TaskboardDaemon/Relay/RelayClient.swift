import Foundation
import Logging
import Synchronization
import TaskboardKit

/// 中継の daemon への接続の設定（support ディレクトリの `relay.json`、600）。`taskboard relay join` が作る
public struct RelayConfig: Codable, Equatable, Sendable {
    /// 中継の daemon の URL（アプリが繋ぐのと同じ、Access の内側の URL）
    public var url: URL
    /// 中継の daemon がこの Mac に発行した端末の id と token
    public var deviceID: String
    public var token: String
    public var access: AccessCredential?

    public init(url: URL, deviceID: String, token: String, access: AccessCredential?) {
        self.url = url
        self.deviceID = deviceID
        self.token = token
        self.access = access
    }

    /// アプリがこの Mac の接続先に保存する URL
    public var relayedURL: URL { url.appending(path: "relay/\(deviceID)") }

    public static func load(_ file: URL) -> RelayConfig? {
        guard let data = FileManager.default.contents(atPath: file.path) else { return nil }
        return try? JSONDecoder().decode(RelayConfig.self, from: data)
    }

    /// 600 で置き換える。書けなければ false
    public func save(to file: URL) -> Bool {
        guard let data = try? JSONEncoder().encode(self) else { return false }
        return SecretFile.write(data, to: file)
    }
}

/// 外から届かない Mac の、中継の daemon への外向きの接続。`relay.json` がある間、切れたら張り直し、
/// 中継から届いた要求を自分の daemon（`127.0.0.1:<port>`）に送り直して、応答をチャンネルに返す
struct RelayClient: Sendable {
    let configFile: URL
    let localPort: Int
    let session: URLSession
    let local: URLSession
    private let logger = Logger(label: "uk.whatn.taskboardd.relay")

    /// `relay.json` が無いときに置かれたかを見る間隔
    static let configPoll: Duration = .seconds(30)
    static let firstRetry: Duration = .seconds(1)
    static let maxRetry: Duration = .seconds(60)

    init(configFile: URL, localPort: Int) {
        self.configFile = configFile
        self.localPort = localPort
        session = DaemonClient.cookieless
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 300
        local = URLSession(configuration: configuration)
    }

    func run() async {
        var backoff = Self.firstRetry
        while !Task.isCancelled {
            guard let config = RelayConfig.load(configFile) else {
                try? await Task.sleep(for: Self.configPoll)
                continue
            }
            let stayed = await connectOnce(config)
            if Task.isCancelled { return }
            backoff = stayed ? Self.firstRetry : min(backoff * 2, Self.maxRetry)
            try? await Task.sleep(for: backoff)
        }
    }

    /// 繋いで、切れるまで要求を受ける。pong が 1 回でも返った（繋がっていた）なら true
    private func connectOnce(_ config: RelayConfig) async -> Bool {
        var components = URLComponents(url: config.url, resolvingAgainstBaseURL: false)!
        components.scheme = components.scheme == "https" ? "wss" : "ws"
        components.path = config.url.path.trimmingSuffix("/") + "/v1/relay/attach"
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        if let access = config.access {
            request.setValue(access.clientID, forHTTPHeaderField: "CF-Access-Client-Id")
            request.setValue(access.clientSecret, forHTTPHeaderField: "CF-Access-Client-Secret")
        }
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = 4 << 20
        task.resume()
        let channels = RelayChannels()
        let connected = Mutex(false)
        let watchdog = Task { [logger, configFile] in
            while !Task.isCancelled {
                // relay join のやり直しと relay leave は、繋いだままの接続を切って次の設定で張り直す
                guard RelayConfig.load(configFile) == config else {
                    logger.info("relay config changed")
                    return task.cancel(with: .goingAway, reason: nil)
                }
                guard await task.ping(timeout: DaemonStreamConnection.pongTimeout) else {
                    logger.info("relay ping unanswered")
                    return task.cancel(with: .goingAway, reason: nil)
                }
                if !connected.withLock({ $0 }) {
                    connected.withLock { $0 = true }
                    logger.info("relay connected", metadata: ["url": .string(config.url.absoluteString)])
                }
                try? await Task.sleep(for: DaemonStreamConnection.pingInterval)
            }
        }
        defer {
            watchdog.cancel()
            task.cancel(with: .goingAway, reason: nil)
        }
        while !Task.isCancelled {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await withTaskCancellationHandler {
                    try await task.receive()
                } onCancel: {
                    task.cancel(with: .goingAway, reason: nil)
                }
            } catch {
                logger.warning(
                    "relay disconnected",
                    metadata: ["close": .stringConvertible(task.closeCode.rawValue), "error": .string(error.localizedDescription)])
                break
            }
            switch message {
            case .string(let text):
                guard let control = RelayControl.decode(text) else { continue }
                if case .open = control {
                    let incoming = await channels.open(control.id)
                    Task { await serve(control, incoming: incoming, relay: task, channels: channels) }
                } else {
                    await channels.deliver(.control(control))
                }
            case .data(let data):
                if let payload = RelayPayload.decode(data) { await channels.deliver(.payload(payload)) }
            @unknown default:
                continue
            }
        }
        await channels.shutdown()
        return connected.withLock { $0 }
    }

    private func serve(_ open: RelayControl, incoming: AsyncStream<RelayIncoming>, relay: URLSessionWebSocketTask, channels: RelayChannels) async {
        guard case .open(let id, let method, let path, let query, let headers, let websocket) = open,
              let url = URL(string: "\(websocket ? "ws" : "http")://127.0.0.1:\(localPort)\(path)\(query.map { "?" + $0 } ?? "")")
        else { return }
        var request = URLRequest(url: url)
        request.httpMethod = method
        for pair in headers where pair.count == 2 { request.addValue(pair[1], forHTTPHeaderField: pair[0]) }
        defer { Task { await channels.release(id) } }
        if websocket {
            await bridge(id: id, request: request, incoming: incoming, relay: relay)
        } else {
            await forward(id: id, request: request, incoming: incoming, relay: relay)
        }
    }

    private func forward(id: UInt32, request: URLRequest, incoming: AsyncStream<RelayIncoming>, relay: URLSessionWebSocketTask) async {
        var request = request
        var body = Data()
        var ended = false
        for await item in incoming {
            if case .payload(let payload) = item { body.append(payload.bytes) }
            if case .control(.end) = item {
                ended = true
                break
            }
            if case .control(.close) = item { return }
        }
        guard ended else { return }
        if !body.isEmpty { request.httpBody = body }
        do {
            let (data, response) = try await local.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            let headers = RelayHeaders.forwarded(http.allHeaderFields.compactMap { key, value in
                (key as? String).map { ($0, "\(value)") }
            })
            try await relay.send(.string(try RelayControl.response(id: id, status: http.statusCode, headers: headers).encoded()))
            for chunk in RelayPayload.chunks(id: id, body: data) { try await relay.send(.data(chunk.encoded())) }
            try await relay.send(.string(try RelayControl.end(id: id).encoded()))
        } catch {
            logger.warning("relay local request failed", metadata: ["path": .string(request.url?.path ?? ""), "error": .string(error.localizedDescription)])
            try? await relay.send(.string(try RelayControl.close(id: id, code: 1011, reason: "local request failed").encoded()))
        }
    }

    private func bridge(id: UInt32, request: URLRequest, incoming: AsyncStream<RelayIncoming>, relay: URLSessionWebSocketTask) async {
        let socket = local.webSocketTask(with: request)
        socket.maximumMessageSize = 16 << 20
        socket.resume()
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                var assembler = RelayAssembler()
                for await item in incoming {
                    switch item {
                    case .payload(let payload):
                        guard let message = assembler.add(payload) else { continue }
                        try? await socket.send(message.kind == .text ? .string(String(decoding: message.bytes, as: UTF8.self)) : .data(message.bytes))
                    case .control(.close(_, let code, _)):
                        socket.cancel(with: URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure, reason: nil)
                        return
                    case .control:
                        continue
                    }
                }
                socket.cancel(with: .goingAway, reason: nil)
            }
            group.addTask {
                while !Task.isCancelled {
                    let message: URLSessionWebSocketTask.Message
                    do {
                        message = try await withTaskCancellationHandler {
                            try await socket.receive()
                        } onCancel: {
                            socket.cancel(with: .goingAway, reason: nil)
                        }
                    } catch {
                        // 自分の daemon が閉じた code（認証の 4401 など）をそのまま返す。upgrade で断られたときは code が無い
                        let code = socket.closeCode == .invalid ? 1011 : socket.closeCode.rawValue
                        let reason = socket.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? ""
                        try? await relay.send(.string(try RelayControl.close(id: id, code: code, reason: reason).encoded()))
                        return
                    }
                    let pieces: [RelayPayload]
                    switch message {
                    case .string(let text): pieces = RelayPayload.split(id: id, kind: .text, bytes: Data(text.utf8))
                    case .data(let data): pieces = RelayPayload.split(id: id, kind: .binary, bytes: data)
                    @unknown default: continue
                    }
                    for piece in pieces { try? await relay.send(.data(piece.encoded())) }
                }
            }
            await group.next()
            group.cancelAll()
        }
    }
}

/// 転送する側のチャンネルの受け口。届く順に溜め、読み手が遅くても読み取りの loop を止めない
private actor RelayChannels {
    private var channels: [UInt32: AsyncStream<RelayIncoming>.Continuation] = [:]

    func open(_ id: UInt32) -> AsyncStream<RelayIncoming> {
        let (stream, continuation) = AsyncStream<RelayIncoming>.makeStream()
        channels[id]?.finish()
        channels[id] = continuation
        return stream
    }

    func deliver(_ incoming: RelayIncoming) {
        let id: UInt32
        switch incoming {
        case .control(let control): id = control.id
        case .payload(let payload): id = payload.id
        }
        channels[id]?.yield(incoming)
    }

    func release(_ id: UInt32) {
        channels.removeValue(forKey: id)?.finish()
    }

    func shutdown() {
        for continuation in channels.values { continuation.finish() }
        channels.removeAll()
    }
}

extension String {
    fileprivate func trimmingSuffix(_ suffix: String) -> String {
        hasSuffix(suffix) ? String(dropLast(suffix.count)) : self
    }
}
