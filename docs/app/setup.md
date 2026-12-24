# 初回の画面

Releases の `Taskboard.dmg` から入れた Mac のアプリが、このMacに daemon・agent host・Claude Code のフックとコネクタ（MCP）を入れるシート（`SetupSheet`・`AppSetup`）。

## 出るとき

- 公開の版のアプリだけが出す。`.github/workflows/release.yml` が `Contents/Helpers/taskboard`（CLI）と `Contents/Resources/cli/`（CLI の resource の bundle）を同梱する。`scripts/build-mac.sh` のビルドには同梱が無いので出ない
- 起動のときに、support ディレクトリ（`~/Library/Application Support/taskboard/`）の `token` か `bin/taskboard` が無ければ「Taskboardのインストール」、両方あって `bin/taskboard` の中身が同梱のものと違えば「Taskboardのアップデート」を出す（`AppSetup.neededMode`。中身は SHA-256 で比べる）。入っている方が新しい公開の版なら出さない
- fixtures・`--daemon-url`・offline の起動では出さない
- ［キャンセル］で閉じると、その起動の間は出さない。次の起動でもう一度出る

## すること

［インストール］（［アップデート］）を押すと、上から順に行う。どれかで止まると、その行に失敗を出し、［出力をコピー］で CLI の出力を写せる（画面には出さない）。［もう一度実行］で初めからやり直す。

1. このMacのTaskboard: 同梱の CLI と bundle を support ディレクトリの `bin/` に写し、前の版を `bin.prev/` に残し、`~/.local/bin` に `taskboard` と bundle の symlink を置く（`scripts/install-cli.sh` と同じ置き方。署名はし直さない）。dmg から入れたアプリの中身が持つ `com.apple.quarantine` は外す。写した `taskboard install-launchd` を動かす
   - 同梱の CLI はその場では動かさない。resource の bundle を実行ファイルの隣でしか探さず、起動の直後に落ちる
2. Claude Codeのフック: 写した CLI で `install-hooks --dry-run --exit-code` を回し、変更があれば内容をシートに出して承認を待つ。［フックを追加］で `install-hooks`、［追加しない］で飛ばす。`settings.json` が無ければ作る
   - 手で変更したフックを差し替えるとき（終了コード 2）は、変更した部分が消えることと、フォルダの除外なら設定に移してから `taskboard install-hooks` で更新できることを出し、↩ とボタンの強調は［追加しない］に付ける
3. Claude Codeのコネクタ: `install-mcp`（`claude mcp add --scope user --transport stdio taskboard -- ~/.local/bin/taskboard mcp`。登録済みなら何もしない）。`claude` がログインシェルの PATH に無ければ飛ばす
4. 会話に使うバージョンの確認: `~/.local/bin/claude`・`~/.local/bin/codex` があるものだけ `conversation check` を回す
- 1 が通った後は、2〜4 で止まっても同じ Mac の daemon に繋ぐ（インストールのとき）

シートの下には、スキルのプラグインを入れる 2 行（`/plugin marketplace add ukwhatn/taskboard`、`/plugin install taskboard@taskboard`）と［コピー］を置く。

## 確かめ方

`scripts/ui/check-setup.sh` が、fixtures で起動したアプリに `--setup-preview <段>` で見本のシートを出して撮る（CLI は動かさない）。押した後の動きは、公開の版を入れて確かめる。

## 決めていないこと

- Codex のコネクタ（`~/.codex/config.toml`）は入れない
