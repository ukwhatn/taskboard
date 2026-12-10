import Foundation
import HummingbirdWebSocket
import Logging
import NIOCore

/// 中継の daemon が持つ、外から届かない Mac の接続（`GET /v1/relay/attach`）。端末の id ごとに 1 本で、
/// アプリが `/relay/<端末の id>/...` に送った要求は、その端末の接続の上のチャンネルに載せる
actor RelayHub {
    private var links: [String: RelayLink] = [:]

    /// 新しい接続を使う。同じ端末の前の接続があれば返す（呼んだ側が閉じる。張り直した側が、切れたことに気づいていない前の接続より新しいため）
    func attach(deviceID: String, link: RelayLink) -> RelayLink? {
        let previous = links[deviceID]
        links[deviceID] = link
        return previous
    }

    func detach(deviceID: String, link: RelayLink) {
        if links[deviceID] === link { links.removeValue(forKey: deviceID) }
    }

    func link(deviceID: String) -> RelayLink? { links[deviceID] }
}

/// 繋いできた Mac との 1 本の WebSocket。チャンネルの番号を振り、届いた frame をチャンネルごとの受け口に流す。
/// 受け口は溜められるだけ溜める（1 つのチャンネルの読み手が遅くても、ほかのチャンネルと読み取りの loop を止めないため）
actor RelayLink {
    private let outbound: WebSocketOutboundWriter
    private var nextID: UInt32 = 1
    private var channels: [UInt32: AsyncStream<RelayIncoming>.Continuation] = [:]
    private var closed = false

    init(outbound: WebSocketOutboundWriter) {
        self.outbound = outbound
    }

    /// 閉じていれば nil
    func openChannel() -> (id: UInt32, incoming: AsyncStream<RelayIncoming>)? {
        guard !closed else { return nil }
        let id = nextID
        nextID = nextID == .max ? 1 : nextID + 1
        let (stream, continuation) = AsyncStream<RelayIncoming>.makeStream()
        channels[id] = continuation
        return (id, stream)
    }

    func release(_ id: UInt32) {
        channels.removeValue(forKey: id)?.finish()
    }

    func send(_ control: RelayControl) async throws {
        try await outbound.write(.text(try control.encoded()))
    }

    func send(_ payload: RelayPayload) async throws {
        try await outbound.write(.binary(ByteBuffer(bytes: payload.encoded())))
    }

    func deliver(_ incoming: RelayIncoming) {
        let id: UInt32
        switch incoming {
        case .control(let control): id = control.id
        case .payload(let payload): id = payload.id
        }
        channels[id]?.yield(incoming)
    }

    /// 接続が切れた。開いているチャンネルを全部終える（待っている要求は 502 になり、WebSocket は閉じる）
    func shutdown() {
        closed = true
        for continuation in channels.values { continuation.finish() }
        channels.removeAll()
    }

    func close() async {
        shutdown()
        try? await outbound.close(.goingAway, reason: "replaced")
    }

    /// 繋いできた Mac から届く 1 通ずつを、切れるまで受け口に流す
    func read(_ inbound: WebSocketInboundStream) async throws {
        for try await message in inbound.messages(maxSize: APIServer.webSocketFrameLimit) {
            switch message {
            case .text(let text):
                if let control = RelayControl.decode(text) { deliver(.control(control)) }
            case .binary(let buffer):
                if let payload = RelayPayload.decode(Data(buffer.readableBytesView)) { deliver(.payload(payload)) }
            }
        }
    }
}

/// アプリの要求をチャンネルに載せて返事を待つ
enum RelayForward {
    struct Reply: Sendable {
        var status: Int
        var headers: [[String]]
        var body: Data
    }

    enum Failure: Error {
        /// 繋いできた Mac の接続が無い・途中で切れた
        case offline
        case timedOut
    }

    /// 応答の頭と本文の終わりまで待つ時間（会話を起こす要求のように、数十秒かかる口がある）
    static let timeout: Duration = .seconds(300)

    static func http(
        link: RelayLink, method: String, path: String, query: String?, headers: [[String]], body: Data
    ) async throws -> Reply {
        guard let (id, incoming) = await link.openChannel() else { throw Failure.offline }
        defer { Task { await link.release(id) } }
        try await link.send(.open(id: id, method: method, path: path, query: query, headers: headers, websocket: false))
        for chunk in RelayPayload.chunks(id: id, body: body) { try await link.send(chunk) }
        try await link.send(.end(id: id))
        return try await withThrowingTaskGroup(of: Reply.self) { group in
            group.addTask {
                var head: (status: Int, headers: [[String]])?
                var body = Data()
                for await item in incoming {
                    switch item {
                    case .control(.response(_, let status, let headers)): head = (status, headers)
                    case .payload(let payload): body.append(payload.bytes)
                    case .control(.end):
                        guard let head else { throw Failure.offline }
                        return Reply(status: head.status, headers: head.headers, body: body)
                    case .control(.close), .control(.open): throw Failure.offline
                    }
                }
                throw Failure.offline
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw Failure.timedOut
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    /// アプリの WebSocket とチャンネルを、どちらかが閉じるまで両方向につなぐ。繋いできた Mac が閉じた code はそのままアプリに返す（認証の 4401 など）
    static func webSocket(
        link: RelayLink, path: String, query: String?, headers: [[String]], inbound: WebSocketInboundStream, outbound: WebSocketOutboundWriter
    ) async throws {
        guard let (id, incoming) = await link.openChannel() else {
            try await outbound.close(.unexpectedServerError, reason: "relay offline")
            return
        }
        defer { Task { await link.release(id) } }
        try await link.send(.open(id: id, method: "GET", path: path, query: query, headers: headers, websocket: true))
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for try await message in inbound.messages(maxSize: APIServer.webSocketFrameLimit) {
                    switch message {
                    case .text(let text):
                        for piece in RelayPayload.split(id: id, kind: .text, bytes: Data(text.utf8)) { try await link.send(piece) }
                    case .binary(let buffer):
                        for piece in RelayPayload.split(id: id, kind: .binary, bytes: Data(buffer.readableBytesView)) { try await link.send(piece) }
                    }
                }
                try? await link.send(.close(id: id, code: 1000, reason: ""))
            }
            group.addTask {
                var assembler = RelayAssembler()
                for await item in incoming {
                    switch item {
                    case .payload(let payload):
                        guard let message = assembler.add(payload) else { continue }
                        if message.kind == .text {
                            try await outbound.write(.text(String(decoding: message.bytes, as: UTF8.self)))
                        } else {
                            try await outbound.write(.binary(ByteBuffer(bytes: message.bytes)))
                        }
                    case .control(.close(_, let code, let reason)):
                        try await outbound.close(code == 1000 ? .normalClosure : .unknown(UInt16(clamping: code)), reason: reason)
                        return
                    case .control:
                        continue
                    }
                }
                try await outbound.close(.goingAway, reason: "relay offline")
            }
            defer { group.cancelAll() }
            try await group.next()
        }
    }
}
