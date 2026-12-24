# 拡張機能（mod）

利用者が JavaScript のファイルで、Mac のアプリの表示を変え、画面と操作を足す仕組み。アプリの更新とは別のフォルダに置くので、更新しても残る。

- 書き方と型は、アプリが利用者のフォルダに書き出すもの（[guide.md](../../App/Resources/Mods/guide.md)・[taskboard-mods.d.ts](../../App/Resources/Mods/taskboard-mods.d.ts)・[見本](../../App/Resources/Mods/examples)）が真実源。この文書は、アプリの側の作りと決まりだけを書く
- iPhone・iPad では動かない（Mac だけ）

## 置き場

`~/Library/Application Support/taskboard/mods/`（`ModFolder`）

| 名前 | 中身 |
|---|---|
| `<名前>/mod.js`・`mod.json` | mod 1 つ |
| `_reference/` | 説明・型・見本。アプリが起動のたびに自分の版に書き直す |
| `_data/<名前>.json` | `$.store` の値 |
| `_status.json` | 読み込みの結果・誤り・記録。mod を書く会話のエージェントが、画面を見ずに読む |

- 設定の［拡張機能］（`ModSettings`）で人が有効にしたものだけが動く。有効にした一覧と設定の値は端末の設定（`AppPreferences.mods*`）に置き、フォルダからは変えられない
- 同梱の見本は、設定の「サンプル」の［追加］でフォルダに写す。写した後は利用者のもので、アプリは書き換えない
- フォルダの変化は FSEvents で受けて読み直す
- 読み込む前に印（`mods.loading`）を置き、10 秒動き続けたら外す。印が残っていたら、次の起動では全部止めて開き、設定の［再開］で戻す

## 動き

```mermaid
flowchart LR
  M[AppModel の状態] -->|写し ModSnapshot| E[ModEngine<br>専用の列の JavaScriptCore]
  E -->|変わった木だけ| B[ModBox<br>置き場ごとの結果]
  B --> V[画面 ModWrap・ModPlace]
  V -->|押した・入力した| E
  E -->|頼まれた操作| A[ModActions]
```

- JavaScript は `ModEngine`（専用の列の actor）だけで動かす。主スレッドは写しを作ることと、結果を読むことだけをする。mod の計算が遅くても、画面の操作は止まらない
- 写しは、読んだ値が変わったときに作り直す（`ModCenter`）。利用枠は statusline のたびに届くので、写しを作り直すきっかけにしない
- 画面は `ModCenter.render(_:)` で結果を引く。結果は置き場ごとの箱（`ModBox`）に入れ、変わった箱を読む画面だけが描き直される
- 札（`TaskCard`・`ConversationCard`）、値（`HomeGroup`・`BoardColumn`・`SidebarTask`）は全件を先に計算する。帯と画面（`HomeTop`・`Pane` など）は、出ている間だけ計算する（`ModMount`）
- 置き場の中にアプリの画面（`Native`）を置けるので、中の同じ置き場は描かない（`modInside`。描くと入れ子が終わらず、アプリが落ちる）
- 1 回の計算が 1 秒を超えた mod は外す。止める口（`JSContextGroupSetExecutionTimeLimit`）は公開のヘッダに無いので名前で探し、無い OS では止めない
- 重さの実測（M 系の Mac、タスク 793 件・会話 227 件・mod 8 つ）: 主スレッドの写しが約 6 ms、専用の列の計算が 55〜68 ms。時計だけが動いたときは、その mod の置き場と出ている画面だけを描く（`ModWork.scope`）

## 約束

API の版 1（`mod.json` の `api`）の名前・引数・値の語彙は、利用者の mod との約束で、アプリを変えても壊さない。

- 足すのは自由。消す・改名する・意味を変えることはしない
- 内部の型の rawValue を `$.data` に出さない。`ModWord` で、約束した語に直す。内部の列挙を変えたら、ここで元の語に合わせる
- 画面の作りを変えたときは、同じ名前の置き場を新しい画面の対応する所に付け直す。対応する所が無くなったら、呼ばれないだけにして名前は残す
- 試しているものは `$.experimental` に置く（今は `theme`）。約束の外で、使われ方が固まったら `$` に移す
- 画面（Pane）とコマンドの id は mod の中でだけ重ならない。hook は持ち主の mod にだけ渡す（見本を写すと、同じ id の mod が 2 つになる）
- `mod.json` の項目（`title`・`description`・`version`・`api`・`settings`）と、`_status.json` の `mods[].name`・`enabled`・`running`・`error`・`logs` も約束に入る（書き方の文書とスキルが読ませている）
- 約束の一覧は `scripts/mods/api-v1.json`。`scripts/ui/check-mods.sh` が、名前と `$.data` の項目が減っていないか、型の文書に全部の名前があるか、API の全部を使う mod（`scripts/mods/contract`）が動くかを確かめる。足したら `UPDATE_CONTRACT=1` で一覧に入れる

## 渡さないもの

mod のファイルは会話のエージェントも書けるので、自分の確認を自分で通せる口を作らない。

- 権限の確認と質問への回答、会話への送信、削除、設定の変更、ファイル、外との通信は `$` に無い
- 会話の本文・token・接続先の URL は `$.data` に入れない
- 外の URL を開くことと、クリップボードへの書き込みは、人が押した操作の中だけ。開ける scheme は http・https・mailto だけで、`Text` の markdown と `Html` のリンクも同じ（`ExternalLinks.isWeb`）
- 書き込みと効果は、mod ごとに 1 分 30 回まで（mod どうしの輪で止まらなくなるのを防ぐ）

## 起動の引数

- `--no-mods`: mod を読まない
- `--mods-dir <path>`: 別のフォルダを使い、承認なしで全部動かす（確かめ用）。`--mods-need-approval` を足すと、承認が要る

fixtures・debug の口・test host では、`--mods-dir` を渡さない限り、利用者の mod を読まない。
