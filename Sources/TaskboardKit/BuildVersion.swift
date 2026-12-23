/// このビルドの版。公開の workflow（`.github/workflows/release.yml`）が、ビルドの前に `release` の行を公開の版で書き換える。
/// 手元のビルドは nil のままで、公開の版より新しいか古いかを決められないので、更新の対象にしない
public enum BuildVersion {
    public static let release: String? = nil

    /// 画面・health・`--version` に出す版
    public static var display: String { release ?? "local" }
}
