import Foundation

/// 中継の 1 本の WebSocket に載せる frame。外から届かない Mac（転送する側）と中継の daemon の間だけで使う。
///
/// - 制御は JSON の text の 1 通（`RelayControl`）
/// - 中身は binary の 1 通で、先頭 5 バイトがチャンネルの番号（UInt32、big endian）と種類（`RelayPayloadKind`）
/// - チャンネルは要求 1 つ（HTTP の 1 往復か、WebSocket の 1 本）。番号は中継の daemon が振る
enum RelayControl: Codable, Equatable, Sendable {
    /// 中継 → 転送する側。`path` と `query` は届いた要求のまま（percent-encoding を解かない）
    case open(id: UInt32, method: String, path: String, query: String?, headers: [[String]], websocket: Bool)
    /// HTTP の本文の終わり（要求は中継 → 転送する側、応答は転送する側 → 中継）
    case end(id: UInt32)
    /// 転送する側 → 中継。HTTP の応答の頭
    case response(id: UInt32, status: Int, headers: [[String]])
    /// どちらからも。WebSocket が閉じた・チャンネルを捨てる
    case close(id: UInt32, code: Int, reason: String)

    var id: UInt32 {
        switch self {
        case .open(let id, _, _, _, _, _), .end(let id), .response(let id, _, _), .close(let id, _, _): id
        }
    }

    func encoded() throws -> String {
        String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
    }

    static func decode(_ text: String) -> RelayControl? {
        try? JSONDecoder().decode(RelayControl.self, from: Data(text.utf8))
    }
}

enum RelayPayloadKind: UInt8, Sendable {
    case body = 0
    case text = 1
    case binary = 2
}

/// 中身の 1 片。1 つの WebSocket の 1 通や本文は `chunkLimit` ごとの片に分け、最後の片の `more` を false にする
/// （state の 1 通は数 MB になり、中継の daemon が受け取る 1 通の上限（`APIServer.webSocketFrameLimit`）を超えるため）
struct RelayPayload: Equatable, Sendable {
    var id: UInt32
    var kind: RelayPayloadKind
    var more = false
    var bytes: Data

    static let chunkLimit = 256 * 1024
    private static let moreFlag: UInt8 = 0x80

    func encoded() -> Data {
        var data = Data(capacity: 5 + bytes.count)
        withUnsafeBytes(of: id.bigEndian) { data.append(contentsOf: $0) }
        data.append(kind.rawValue | (more ? Self.moreFlag : 0))
        data.append(bytes)
        return data
    }

    static func decode(_ data: Data) -> RelayPayload? {
        guard data.count >= 5 else { return nil }
        let flags = data[data.startIndex + 4]
        guard let kind = RelayPayloadKind(rawValue: flags & ~moreFlag) else { return nil }
        let id = data.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return RelayPayload(id: id, kind: kind, more: flags & moreFlag != 0, bytes: Data(data.dropFirst(5)))
    }

    /// 1 通を片に分ける。空の 1 通も 1 片にする（WebSocket の空の 1 通を届けるため）
    static func split(id: UInt32, kind: RelayPayloadKind, bytes: Data) -> [RelayPayload] {
        guard !bytes.isEmpty else { return [RelayPayload(id: id, kind: kind, bytes: bytes)] }
        return stride(from: 0, to: bytes.count, by: chunkLimit).map { start in
            let lower = bytes.startIndex + start
            let upper = min(lower + chunkLimit, bytes.endIndex)
            return RelayPayload(id: id, kind: kind, more: upper < bytes.endIndex, bytes: bytes[lower..<upper])
        }
    }

    /// 本文を片に分ける（空の本文は 1 片も作らない。終わりは `RelayControl.end` で示す）
    static func chunks(id: UInt32, body: Data) -> [RelayPayload] {
        body.isEmpty ? [] : split(id: id, kind: .body, bytes: body)
    }
}

/// WebSocket の 1 通の片を組み立てる（チャンネルごとに 1 つ持つ）
struct RelayAssembler {
    private var buffer = Data()

    /// 最後の片が届いたら、組み立てた 1 通と種類を返す
    mutating func add(_ payload: RelayPayload) -> (kind: RelayPayloadKind, bytes: Data)? {
        buffer.append(payload.bytes)
        guard !payload.more else { return nil }
        defer { buffer = Data() }
        return (payload.kind, buffer)
    }
}

/// チャンネルに届くもの（中継の daemon と転送する側の両方で、チャンネルごとの受け口に流す）
enum RelayIncoming: Sendable {
    case control(RelayControl)
    case payload(RelayPayload)
}

/// 転送するヘッダの選び方
enum RelayHeaders {
    /// 中継を越えて渡さないヘッダ（小文字）。Access の資格情報と Cookie は中継の daemon の手前のもので、hop-by-hop は接続ごとのもの。
    /// 本文の長さと圧縮は、転送する側が自分の daemon に送り直すときに URLSession が決める
    static let dropped: Set<String> = [
        "host", "connection", "upgrade", "keep-alive", "transfer-encoding", "te", "trailer", "proxy-authorization", "proxy-connection",
        "content-length", "accept-encoding", "content-encoding", "cookie", "set-cookie", "cf-access-client-id", "cf-access-client-secret",
        "cf-access-jwt-assertion", "cf-authorization",
        "sec-websocket-key", "sec-websocket-version", "sec-websocket-extensions", "sec-websocket-accept",
    ]

    static func forwarded(_ pairs: [(String, String)]) -> [[String]] {
        pairs.filter { !dropped.contains($0.0.lowercased()) }.map { [$0.0, $0.1] }
    }
}
