import Foundation

/// Taskboard から除外するフォルダ（`MachineSettings.excludedFolders`）の照合。フォルダそのものと、その中を除外する。
/// 除外し損ねるより多めに除外する方をとり、大文字と小文字を区別しない（macOS の既定のボリュームと同じ）
public enum ExcludedFolders {
    /// どれかのパスが除外するフォルダの中にあるか。会話は途中で cwd を変えるので、呼ぶ側は起動したフォルダと今の cwd の両方を渡す
    public static func contains(_ paths: [String?], in folders: [String]) -> Bool {
        guard !folders.isEmpty else { return false }
        let excluded = folders.flatMap(spellings)
        return paths.compactMap { $0 }.filter { !$0.isEmpty }.flatMap(spellings).contains { path in
            excluded.contains { folder in path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/") }
        }
    }

    /// 保存する書き方。`~` を展開し、末尾の `/` と `..` を除く。絶対パスでなければ nil
    public static func normalize(_ path: String, home: String = NSHomeDirectory()) -> String? {
        var path = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if path == "~" { path = home } else if path.hasPrefix("~/") { path = home + "/" + path.dropFirst(2) }
        guard path.hasPrefix("/") else { return nil }
        return (path as NSString).standardizingPath
    }

    /// 渡された書き方と symlink をたどった先の両方で比べる（hook の cwd がどちらで届くかは、シェルの入り方で変わる）
    private static func spellings(_ path: String) -> [String] {
        let written = (path as NSString).standardizingPath
        return Array(Set([written, realPath(path) ?? written].map { $0.lowercased() }))
    }

    /// `URL.resolvingSymlinksInPath()` は `/private` を外すので使わない
    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
