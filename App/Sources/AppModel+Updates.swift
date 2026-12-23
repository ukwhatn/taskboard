import Foundation
import TaskboardKit

/// 接続先のTaskboard（daemon）のアップデート。様子は `MachineInfo.update` で届く（docs/daemon/update.md）
extension AppModel {
    /// アップデートの行に出す接続先。手元のビルドの daemon と、この口の無い古い daemon は出さない
    var updatableMachines: [(fleetID: String, name: String, machine: MachineInfo)] {
        orderedAllMachines.compactMap { entry in
            guard entry.state.connected, let machine = entry.state.machine, machine.update != nil, !isUpdatedWithApp(fleetID: entry.id) else { return nil }
            return (entry.id, machineName(fleetID: entry.id, state: entry.state), machine)
        }
    }

    /// このアプリと一緒に新しくする daemon か。公開の版のアプリは CLI を同梱していて、アプリを新しくした後の初回の画面が daemon を入れ替える
    private func isUpdatedWithApp(fleetID: String) -> Bool {
        #if os(macOS)
        AppUpdater.shared != nil && Self.isThisMac(fleetID: fleetID)
        #else
        false
        #endif
    }

    /// 見出しに印を出すか（入れられる新しい版があり、まだ入れ始めていない）
    func showsUpdateMark(fleetID: String, machine: MachineInfo?) -> Bool {
        guard let machine, machine.availableUpdate != nil, machine.update?.phase == .idle else { return false }
        return !isUpdatedWithApp(fleetID: fleetID)
    }

    func installUpdate(fleetID: String) async throws {
        guard let source = source(fleetID: fleetID) else { throw SessionSourceError.disconnected }
        _ = try await source.installUpdate()
    }

    /// 全部の接続先と、このアプリの最新のバージョンを確認する
    func checkForUpdates() async throws {
        var failure: (any Error)?
        for entry in updatableMachines {
            do {
                guard let source = source(fleetID: entry.fleetID) else { throw SessionSourceError.disconnected }
                _ = try await source.checkForUpdate()
            } catch {
                failure = error
            }
        }
        #if os(macOS)
        await AppUpdater.shared?.check()
        #endif
        if let failure { throw failure }
    }
}
