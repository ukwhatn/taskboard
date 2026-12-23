import Foundation
import TaskboardKit

extension AppModel {
    /// 同梱の CLI があり、このMacに入っていない（か違う版が入っている）ときに初回の画面を出す（docs/app/setup.md）。
    /// fixtures・`--daemon-url`・offline の起動では呼ばない
    func checkSetup() {
        #if os(macOS)
        guard let paths = CLIPlacement.current() else { return }
        Task { [weak self] in
            let mode = await Task.detached { AppSetup.neededMode(paths) }.value
            guard let self, let mode, setup == nil else { return }
            let setup = AppSetup(mode: mode, paths: paths)
            setup.onFinished = { [weak self] mode in
                if mode == .install { self?.connectLocalDaemon() }
            }
            self.setup = setup
        }
        #endif
    }
}
