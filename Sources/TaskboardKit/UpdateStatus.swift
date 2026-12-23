import Foundation

/// daemon の更新の様子（`MachineInfo.update`）。手元のビルドと、この欄を知らない前の版の daemon では nil
public struct UpdateStatus: Codable, Hashable, Sendable {
    public enum Phase: String, Codable, Hashable, Sendable {
        case idle
        /// 新しい版を落として確かめている
        case preparing
        /// 入れ替えている（この後 daemon が起動し直し、接続が切れる）
        case installing
    }

    /// 失敗の種類。画面の文はアプリが組む
    public enum Failure: String, Codable, Hashable, Sendable {
        /// Releases を確認できなかった
        case check
        case download
        /// 署名・公証・版が合わない
        case untrusted
        /// 動いている会話の agent host を、新しい版が扱えない
        case hostIncompatible = "host_incompatible"
        /// 新しい版が起動せず、前の版に戻した
        case rolledBack = "rolled_back"
        case other
    }

    /// 公開されている最新の版（まだ確認していなければ nil）
    public var latest: String?
    /// 最新の版の Release のページ
    public var page: URL?
    /// 最新の版を初めて見つけた時刻
    public var foundAt: Date?
    public var checkedAt: Date?
    public var phase: Phase
    public var failure: Failure?

    public init(latest: String? = nil, page: URL? = nil, foundAt: Date? = nil, checkedAt: Date? = nil, phase: Phase = .idle, failure: Failure? = nil) {
        self.latest = latest
        self.page = page
        self.foundAt = foundAt
        self.checkedAt = checkedAt
        self.phase = phase
        self.failure = failure
    }

    private enum CodingKeys: String, CodingKey { case latest, page, foundAt, checkedAt, phase, failure }

    /// 後の版が足した値で、マシンの情報の全体を読めなくしない
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        latest = try c.decodeIfPresent(String.self, forKey: .latest)
        page = try? c.decodeIfPresent(URL.self, forKey: .page)
        foundAt = try c.decodeIfPresent(Date.self, forKey: .foundAt)
        checkedAt = try c.decodeIfPresent(Date.self, forKey: .checkedAt)
        phase = (try? c.decodeIfPresent(Phase.self, forKey: .phase)) ?? .idle
        failure = try c.decodeIfPresent(String.self, forKey: .failure).map { Failure(rawValue: $0) ?? .other }
    }
}

extension MachineInfo {
    /// 入れられる新しい版。無ければ nil
    public var availableUpdate: ReleaseVersion? {
        guard let latest = update?.latest.flatMap(ReleaseVersion.init), UpdateAvailability(installed: daemonVersion, latest: latest) == .newer else { return nil }
        return latest
    }
}
