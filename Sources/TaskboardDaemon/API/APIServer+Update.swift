import Foundation
import Hummingbird
import TaskboardKit

/// Taskboard の更新の確認と入れ替え。端末の token でも通す（iPhone から、画面の無い Mac を更新できるようにする。入るのは署名を確かめた公開の版だけ）
extension APIServer {
    static func registerUpdateRoutes(v1: RouterGroup<TaskboardRequestContext>, dependencies: Dependencies, encoder: JSONEncoder) {
        @Sendable func service() throws -> UpdateService {
            guard let update = dependencies.update else { throw APIError.unavailable("手元のビルドなので更新できない") }
            return update
        }
        v1.post("update/check") { _, _ in try json(await service().check(), encoder) }
        v1.post("update/install") { _, _ in try json(await service().install(), encoder) }
    }
}
