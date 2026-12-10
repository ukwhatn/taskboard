import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdWebSocket
import Logging
import NIOCore
import TaskboardKit

/// 外から届かない Mac の中継。その Mac は `GET /v1/relay/attach` で繋ぎ続け、アプリは `/relay/<端末の id>/...` に送る。
///
/// `/relay/...` は `/v1/pair` と同じく `Authenticator` の外（Access の内側）に置き、`Authorization` はそのまま転送する。認証は転送先の daemon が行う
extension APIServer {
    static let relayOfflineHeader = HTTPField.Name("X-Taskboard-Relay")!

    static func registerRelayAttach(sockets: RouterGroup<TaskboardRequestContext>, dependencies: Dependencies, logger: Logger) {
        sockets.ws("relay/attach") { _, _ in
            .upgrade()
        } onUpgrade: { inbound, outbound, context in
            let principal = context.requestContext.principal
            // 繋げるのは Mac の端末の token だけ（daemon の token は中継の daemon 自身、iPhone・iPad は転送する daemon を持たない）
            if case .device(let id) = principal {
                let platform = try? dependencies.requireStore().devices().first(where: { $0.info.id == id })?.info.platform
                guard platform == .macos else {
                    try await outbound.close(.policyViolation, reason: "relay needs a Mac device token")
                    return
                }
            } else if principal != nil {
                try await outbound.close(.policyViolation, reason: "relay needs a Mac device token")
                return
            }
            try await DeviceSocket.run(
                principal: principal, outbound: outbound, devices: dependencies.deviceAuth, willRegister: nil, logger: logger
            ) {
                guard case .device(let id) = principal else { return }
                let link = RelayLink(outbound: outbound)
                if let previous = await dependencies.relay.attach(deviceID: id, link: link) { await previous.close() }
                logger.info("relay attached", metadata: ["device": .string(id)])
                defer {
                    Task {
                        await link.shutdown()
                        await dependencies.relay.detach(deviceID: id, link: link)
                        logger.info("relay detached", metadata: ["device": .string(id)])
                    }
                }
                try await link.read(inbound)
            }
        }
    }

    static func registerRelayRoutes(_ router: Router<TaskboardRequestContext>, dependencies: Dependencies, logger: Logger) {
        let relay = router.group("relay").add(middleware: RelayUpgrade(hub: dependencies.relay))
        for method: HTTPRequest.Method in [.get, .post, .put, .patch, .delete] {
            relay.on("{device}/**", method: method) { request, context in
                guard let target = RelayTarget(request: request),
                      let link = await dependencies.relay.link(deviceID: target.deviceID)
                else { return relayOffline() }
                let body = try await request.body.collect(upTo: relayBodyLimit)
                do {
                    let reply = try await RelayForward.http(
                        link: link, method: request.method.rawValue, path: target.path, query: target.query, headers: target.headers,
                        body: Data(body.readableBytesView))
                    var fields = HTTPFields()
                    for pair in reply.headers where pair.count == 2 && !RelayHeaders.dropped.contains(pair[0].lowercased()) {
                        if let name = HTTPField.Name(pair[0]) { fields.append(HTTPField(name: name, value: pair[1])) }
                    }
                    return Response(
                        status: HTTPResponse.Status(code: reply.status), headers: fields, body: .init(byteBuffer: ByteBuffer(bytes: reply.body)))
                } catch RelayForward.Failure.timedOut {
                    logger.warning("relay request timed out", metadata: ["device": .string(target.deviceID), "path": .string(target.path)])
                    return Response(status: .gatewayTimeout)
                } catch {
                    return relayOffline()
                }
            }
        }
    }

    /// 会話の添付（画像）を送れる大きさ。Cloudflare の 1 要求の上限（100MB）より小さくする
    static let relayBodyLimit = 64 << 20

    static func relayOffline() -> Response {
        Response(status: .badGateway, headers: [relayOfflineHeader: "offline"])
    }
}

/// `/relay/<端末の id>/<転送する path>` を分けたもの
struct RelayTarget {
    var deviceID: String
    var path: String
    var query: String?
    var headers: [[String]]

    init?(request: Request) {
        let parts = request.uri.path.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count == 3, parts[0] == "relay" else { return nil }
        deviceID = String(parts[1])
        path = "/" + parts[2]
        let query = request.uri.query ?? ""
        self.query = query.isEmpty ? nil : query
        headers = RelayHeaders.forwarded(request.headers.map { ($0.name.rawName, $0.value) })
    }
}

/// `/relay/...` の WebSocket の upgrade を、HTTP の転送より先に受ける（同じ path の GET を 2 つのルートに分けられないため）
struct RelayUpgrade: RouterMiddleware {
    typealias Context = TaskboardRequestContext

    let hub: RelayHub

    func handle(_ request: Request, context: Context, next: (Request, Context) async throws -> Response) async throws -> Response {
        guard request.headers[.upgrade]?.lowercased() == "websocket" else { return try await next(request, context) }
        guard let target = RelayTarget(request: request), let link = await hub.link(deviceID: target.deviceID) else {
            return APIServer.relayOffline()
        }
        let upgrade = WebSocketUpgradeMiddleware<Context> { inbound, outbound, _ in
            try await RelayForward.webSocket(
                link: link, path: target.path, query: target.query, headers: target.headers, inbound: inbound, outbound: outbound)
        }
        return try await upgrade.handle(request, context: context, next: next)
    }
}
