import Foundation
import Hummingbird
import HummingbirdWebSocket
import Logging
import NIOCore
import NIOPosix

/// `GET /v1/tunnel/ssh`: WebSocket のバイナリを、この Mac の SSH（127.0.0.1:22）との TCP にそのまま流す。
/// 外から届かない Mac に中継越しで SSH する口で、`taskboard ssh proxy` が繋ぐ。行き先は 22 番に固定し、ほかのポートには繋がない
extension APIServer {
    static let sshTunnelPort = 22

    static func registerSSHTunnel(sockets: RouterGroup<TaskboardRequestContext>, dependencies: Dependencies, logger: Logger) {
        sockets.ws("tunnel/ssh") { _, _ in
            .upgrade()
        } onUpgrade: { inbound, outbound, context in
            let principal = context.requestContext.principal
            // iPhone・iPad の端末の token は SSH に使わない
            if case .device(let id) = principal {
                let platform = try? dependencies.requireStore().devices().first(where: { $0.info.id == id })?.info.platform
                guard platform == .macos else {
                    try await outbound.close(.policyViolation, reason: "ssh tunnel needs a Mac device token")
                    return
                }
            }
            try await DeviceSocket.run(
                principal: principal, outbound: outbound, devices: dependencies.deviceAuth, willRegister: nil, logger: logger
            ) {
                try await bridgeSSH(inbound: inbound, outbound: outbound, logger: logger)
            }
        }
    }

    private static func bridgeSSH(inbound: WebSocketInboundStream, outbound: WebSocketOutboundWriter, logger: Logger) async throws {
        let channel: NIOAsyncChannel<ByteBuffer, ByteBuffer>
        do {
            channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                .connect(host: "127.0.0.1", port: sshTunnelPort) { channel in
                    channel.eventLoop.makeCompletedFuture { try NIOAsyncChannel<ByteBuffer, ByteBuffer>(wrappingChannelSynchronously: channel) }
                }
        } catch {
            logger.warning("ssh tunnel could not reach sshd", metadata: ["error": .string("\(error)")])
            try? await outbound.close(.unexpectedServerError, reason: "sshd is not reachable (Remote Login may be off)")
            return
        }
        logger.info("ssh tunnel opened")
        defer { logger.info("ssh tunnel closed") }
        try await channel.executeThenClose { tcpInbound, tcpOutbound in
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    for try await message in inbound.messages(maxSize: 1 << 20) {
                        guard case .binary(let buffer) = message else { continue }
                        try await tcpOutbound.write(buffer)
                    }
                }
                group.addTask {
                    for try await buffer in tcpInbound { try await outbound.write(.binary(buffer)) }
                }
                defer { group.cancelAll() }
                try await group.next()
            }
        }
        try? await outbound.close(.normalClosure, reason: nil)
    }
}
