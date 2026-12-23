# アップデート

公開の版の daemon と Mac アプリが、GitHub の Releases の新しい版を見つけ、押されたときに自分を入れ替えるしくみ。版の付け方と公開は [development.md](../development.md)「配布」、初回の画面は [app/setup.md](../app/setup.md)。

## 決まり

- 確認は 1 日 1 回。見つけても何も入れ替えず、画面に出すだけにする。入れ替えるのは［アップデート］を押したときと、`taskboard update --install` を実行したとき
- 手元のビルド（`BuildVersion.release` が nil。`local` と名乗る）は対象にしない。版の番号が無く、公開の版より新しいかを決められない。`POST /v1/update/*` は 503、`MachineInfo.update` は nil
  - `taskboard update --install` だけは、明示して頼まれたものとして、手元のビルドから公開の版へ移す
- iPhone・iPad のアプリは Releases から更新できないので対象にしない

## 確認

`UpdateService` が `GET https://api.github.com/repos/ukwhatn/taskboard/releases/latest` を認証なしで読む。このマシンや利用者の情報は送らない。

- 起動の 1 分後と、前の確認から 24 時間たったとき（1 時間ごとに見る）。失敗したら 6 時間後に試し直す
- 結果は support ディレクトリの `update/check.json` に残し、起動し直しても 24 時間は確認し直さない
- 様子は `MachineInfo.update`（`UpdateStatus`）で配る。`phase` は `idle`・`preparing`・`installing`、`failure` は最後の失敗の種類

## 入れ替え（daemon）

1. 準備（daemon か CLI の中。`UpdatePreparation`）
   - `Taskboard.dmg` を落とし、SHA-256・署名（Team `94PKPCFVNL` の Developer ID）・公証・版を確かめる（`ReleasePackage`）。取り出した後のアプリを確かめ、今より新しい版だけを受け取る
   - CLI だけを配らないのは、CLI の隣の bundle（会話へ送る文）に署名が無く、アプリの署名の中にあるときだけ改変を見つけられるため
   - 新しい CLI を `update/staged/` に置き、`--version` が Release の版と同じことを確かめる
2. 入れ替え（新しい CLI の `update-apply`。`UpdateApplier`）。daemon とは別の process group で動くので、daemon の job を止めても残る（`launchctl kickstart -k` と `bootout` の両方で残ることを 2026-12-23 に実測）
   - agent host の protocol の版を聞き、新しい版が扱えなければ何も変えずに止まる。扱えない版を入れると daemon が drain を送り、会話が全部終わるまで新しい会話を起動できない
   - DB の控え（`backups/taskboard.<時刻>.pre-update.db`）を、migration を当てずに取る
   - 今の `bin/` を `bin.prev/` に写し、新しいものを `bin/` に置く（署名はし直さない）
   - `launchctl kickstart -k` で起こし直し、新しい版が 3 回続けて health に答えるのを待つ（45 秒）。答えなければ `bootout` と `bootstrap` で登録し直して待つ（60 秒）
   - それでも答えなければ `bin.prev/` に戻す。新しい版が DB に migration を当てていたら DB も控えに戻し、当てていなければ今の DB を使う（置き換えた DB は `update/failed.db` に残す）
   - 動いたら、会話の taskboard の MCP を再接続させる（`taskboard conversation refresh` と同じ）

agent host と会話には触らない。host は前の版のまま動き続ける（[conversations.md](conversations.md)「入れ替え」）。

記録は `update/apply.log`、結果は `update/result.json`。戻した後の daemon は `result.json` を読んで、失敗の理由を画面に出す。

## 入れ替え（Mac アプリ）

`AppUpdater`。同じ dmg を同じように確かめてから、今のアプリと置き換えて開き直す。公開の版のアプリだけで動く。

- 同じ Mac の daemon は、開き直したアプリの「Taskboardのアップデート」（初回の画面）が、アプリに同梱の CLI で入れ替える。そのため、公開の版のアプリでは「このMac」の daemon の行を出さない
- 入っている daemon の方が新しければ、初回の画面は出さない

## 画面

- 設定の［接続先］の「アップデート」: 接続先ごとに版・新しい版・進み・失敗の理由と［アップデート］（`UpdateSection`）。公開の版の接続先もアプリも無ければ出さない
- マシンの見出しの右の印: 新しい版がある接続先だけ。押すと設定の［接続先］を開く
- 情報の種類は「状況」。何もしなくても困らないので、依頼にせず、通知を鳴らさない

## 新旧の食い違い

daemon はアプリより先に新しくなることがある。アプリは `StateSnapshot` の並びを 1 件ずつ読み、知らない値を持つものだけを飛ばす。`event` も、読めなければ番号だけを進める。

この読み方が入る前のアプリは、知らない値が 1 件あるだけでそのマシンの全体を読めない。daemon が送る値の種類を増やすときは、前の版のアプリで開けるかを確かめる。

## 確かめ方

- `taskboard update --check`: 今の版と最新を比べるだけ（`--exit-code` で、新しい版があれば 1）
- 隠しの引数 `--source <URL>` で、確認先を手元の JSON（`file://`）に替えられる。daemon は環境変数 `TASKBOARD_UPDATE_SOURCE`。署名の確認は同じように行う
- 入れ替えは、一時の support ディレクトリ・port・launchd の label（`--support-dir`・`--port`・`--label`・`--local-bin`）で試す。本物の `uk.whatn.taskboardd` では試さない
