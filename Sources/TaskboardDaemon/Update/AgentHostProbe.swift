import Foundation

/// 動いている agent host の protocol の版だけを聞く。`AgentHostClient` は版の合わない host に drain を送るので、
/// 入れ替えてよいかの確認には使えない（確認しただけで会話の起動が止まる）
enum AgentHostProbe {
    enum Answer: Equatable {
        case none
        case version(Int)
        case unreadable
    }

    static func protocolVersion(supportDirectory: URL, timeout seconds: Int = 5) -> Answer {
        let path = AgentHostServer.socketURL(supportDirectory: supportDirectory).path
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return .unreadable }
        defer { close(fd) }
        var wait = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        var noSignal: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return .unreadable }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        // socket が無いか、前の host が残したファイルで誰も受けていない
        guard connected == 0 else { return errno == ENOENT || errno == ECONNREFUSED ? .none : .unreadable }
        guard var hello = try? AgentHostWire.encode(AgentHostRequest(id: 1, op: .hello)), let request = hello.readBytes(length: hello.readableBytes),
            write(fd, request, request.count) == request.count
        else { return .unreadable }
        var received = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while received.count < 1 << 20 {
            let count = read(fd, &chunk, chunk.count)
            guard count > 0 else { return .unreadable }
            received.append(contentsOf: chunk[0..<count])
            while let end = received.firstIndex(of: UInt8(ascii: "\n")) {
                let line = received[received.startIndex..<end]
                received = Data(received[received.index(after: end)...])
                if case .reply(let reply)? = try? AgentHostWire.decodeFrame(Data(line)), reply.id == 1 {
                    return reply.protocolVersion.map(Answer.version) ?? .unreadable
                }
            }
        }
        return .unreadable
    }
}
