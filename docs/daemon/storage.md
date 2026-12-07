# 保存

daemon は、ボードとタスクと会話の記録を 1 つの SQLite に持ち、外のサービスの設定と鍵を同じ support ディレクトリのファイルに置く。support ディレクトリは `~/Library/Application Support/taskboard/` で、`--support-dir` で別の場所を渡せる。

## 保存先

support ディレクトリの下に、次のファイルを置く。権限の欄が「—」のものは、決まった権限を付けていない。

| ファイル | 中身 | 権限 |
|---|---|---|
| `taskboard.db` | ボード・タスク・作業項目・会話の記録（SQLite、WAL） | — |
| `backups/` | DB の backup（3 世代）と、`cutover taskherd` の前の settings.json | — |
| `token` | daemon の token | 0600 |
| `machine-id` | マシンの id | 0600 |
| `github-accounts.json` | GitHub の owner と `gh` のアカウントの対応表 | — |
| `jira.json` | Jira のサイト・email・token のファイルの場所 | — |
| `devin.json` | Devin のアカウントと token のファイルの場所 | — |
| `claude-accounts.json` | Claude Code のアカウントと token のファイルの場所 | — |
| `claude-accounts/<名前>.json` | 各アカウントの Claude Code の settings | ディレクトリ 0700、ファイル 0600 |
| `claude-usage.json` | アカウントごとの利用枠 | — |
| `slack/<案件の id>.json` | 案件ごとの Slack アプリの設定と token | ディレクトリ 0700、ファイル 0600 |
| `apns/` | APNs の鍵（.p8）と `apns.json`（Key ID・Team ID・環境） | 鍵 600 |
| `feedback-pending/` | 未受領の回答・レビューがあるセッションの印 | — |
| `browser/` | 廃止したブラウザの欄の保存先（削除せずに残る） | — |
| `agent-host/` | agent host の `host.sock` と `host.lock` | ディレクトリ 700、`host.sock` 600 |
| `runs/` | 会話のコードの塊の実行で読ませるコードのファイル | ファイル 0600 |
| `attachments/` | 会話に添付したファイル（`attachments/files/<UUID>/<名前>`） | — |
| `bin/` | `scripts/install-cli.sh` が写して署名した実行ファイル。launchd と `~/.local/bin/taskboard` はこれを指す | — |

各ファイルの読み方は [連携](integrations.md) に書く。`agent-host/`・`runs/`・`attachments/` の使い方は [会話](conversations.md) に書く。

## データベース

ボードとタスクと作業項目は `~/Library/Application Support/taskboard/taskboard.db`（SQLite、WAL）に持つ。

- migration の前に `backups/` へ自動で backup する
- daemon は GRDB の `DatabasePool` で開く
  - 読みは書きを待たずに並べて走る
  - `read` の中では書けない
- state のイベントのたびに、未受領の回答・レビューがあるかを判定する。この判定は控え（`UndeliveredFeedbackTasks`）で絞る
  - 控えは、未受領のあるタスクの番号を持つ
  - `ask`・`review`・`workItem` への書き込みを commit したら、控えを捨てて読み直す
  - 済ませた手作業の未受領も、同じ控えで数える
- 未受領の読みと、セッションからタスクを取得する読みには index がある（migration v20）

## token と machine-id

token と machine-id は support ディレクトリに 0600 で置く。同じ Mac のアプリは token のファイルを読んで daemon に繋ぐ。token を取り消す手順は [連携](integrations.md) の「端末の token」に書く。

## taskherd からの取り込み

taskboard の前に使っていた taskherd のタスクを取り込む。`cutover taskherd` を済ませた Mac では、taskboard を正とする。

- `import taskherd` は taskherd の `tasks.lock` を取ってから読む
  - 再実行しても件数が増えない
  - タスク番号は taskherd の id を保つ
  - daemon 側の `updatedAt` が新しい行（PR の状態で列が進んだ行など）は、取り込み元の値で戻さない
- `cutover taskherd` は 1 台に 1 回だけ行う。手順は次の 3 つ
  1. hooks を切り替える
  2. 動いている taskherd 系のプロセスが終わるのを待つ
  3. 最後の `import` を行う
- 失敗したら、hooks を backup（`backups/settings.json.<stamp>.bak`）から戻す

## バックアップと戻し方

DB の backup は `backups/` に 3 世代残る。migration の前の backup は daemon が自動で取る。

```sh
.build/debug/taskboard backup --label manual           # 手で backup を取る
.build/debug/taskboard restore <file> --verify-only    # 検証だけ行う
```

本番の restore は、daemon を停止してから行う。

## migration の一覧

廃止した表と列は、当てた記録のある DB と形を統一するために登録を残し、読み書きしない。

| 版 | 表・列 | 何のため |
|---|---|---|
| v9 | `device` | ペアリングした端末（token は SHA-256 だけ） |
| v10 | `workdirBookmark` | 作業フォルダのブックマーク |
| v11 | `scheduleRun.failure` | 定期起動の回の失敗の理由 |
| v14 | 既定の列 | 今ある案件の先頭に常設の列を追加し、説明が空の既定の列に既定の説明を設定する |
| v15 | `inboxDismissal` | 受信箱の非表示と既読 |
| v16 | `requesterSessionId` | 質問・レビュー依頼を作成した Claude の会話 ID |
| v17 | `trimmedThrough` | host の控えから daemon が捨てた所 |
| v18 | `forkSourceId`・`forkRequestId`（UNIQUE） | フォークの元と、同じフォークの要求を 1 回にする |
| v19 | 会話の起こし方の項目、`scheduleRun.conversationId` | 会話の起こし方の記録と、定期起動の回の会話 |
| v20 | index | 未受領の読みとセッションからタスクを取得する読み |
| v21 | `taskLinkSnapshot`・`taskLinkNotice` | リンクの前の様子と知らせ |
| v23 | `task.browserProfileId`・`task.terminalSince`・`browserCleanup` | 廃止したブラウザの欄。読み書きしない |
| v24 | `wake` | 起こす予定 |
| v25 | `watch`・`watchEvent` | PR・issue の見張りと出来事 |
| v26 | `watch.tagState` | タグの見張りで見たタグ |
| v27 | `conversationSession` の `forkSourceSessionId`・`forkSourceEnd` | 写した transcript の写し元 |
| v28 | `limitPaused` | 区切る使用率での待ちと上限の待ちの見分け |
| v30 | `networkResumeAt` | 回線の回復の後に続きを送ってよい時刻 |
| v31 | `usageToken`・`usageEvent`・`usageSample`・`usageCursor` | 利用状況の記録 |
| v32 | `redoSessionId`・`redoForkSessionId`・`redoForkAt`・`forkAt` | 巻き戻しのやり直しの先と、フォークの地点 |
| v33 | `conversationSearchEntry` と FTS5 の表 | 会話の検索の索引 |
| v34 | `launch` を削除 | 前の版が pane で起こした回の結果を `scheduleRun.launched`・`failure` に写した |
| v35 | `shellId` | `shellPaneId` から改名した会話のシェルの id |
| v36 | `watch.kind` の `command` | コマンドの見張り |
| v37 | `slackRequest` | Slack からの依頼 |
| v39 | `ask.workItemId` | 質問に結んだ作業項目 |
| v40 | `conversationDigest`・`extractedRequest` | 廃止したターンの終わりの抜き出しの表。今は読み書きしないが、migration は残す（消すと記録した migration と食い違う） |
| v41 | `extractedRequest` の `options` | 同じく廃止。読み書きしない |
| v42 | `workItem` の `finishedRequest`・`finishedAt` ほか | 済ませた手作業 |
| v43 | `board.delegation`・`task.delegation`・`delegationRecord` | 廃止した委任範囲。読み書きしない |
| v44 | `workItem` の `groupName`・`code` | 作業項目のまとまりと番号 |
| v45 | `panel`・`panelPart`・`panelAnswer` | 会話が置く部品 |
| v47 | `linkStatusCache` | リンクの状態の一覧 |
| v48 | `ask.inBody`・`docDraft`、`panelAnswer` の `docName` | 本文の印が指す質問と送る文面 |
| v49 | `docRevision.externalHosts` | 文書の版が読む外のホスト（前の版も集めた） |
| v51 | `docRevision.changes` | 修正前と修正後の対比 |
| v52 | `clientPrefs` | 端末の設定の写し |
| v53 | `task` の `statusText`・`statusConversationId`・`statusSetAt` | タスクの状態の文 |
| v54 | `doc.hiddenAt` | 一覧で折りたたんだ文書 |
| v55 | `docDraft.closedAt`・`panelPart.closedAt` | 答えずに閉じた送る文面 |
| v56 | `judgmentNotice` | 利用者が理由を選んで閉じた判断待ちと、問いの説明の求め（会話への未受領の知らせ） |
| v57 | `task.leadAt`・`board.leadInstructions` | lead の印と、案件ごとの lead への追加の指示 |

各表を読み書きする仕組みは、[会話](conversations.md)・[ボード](board.md)・[連携](integrations.md)・[自動実行](automation.md) に書く。
