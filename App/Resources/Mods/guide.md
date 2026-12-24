# Taskboard の拡張機能（mod）の書き方

mod は、JavaScript のファイル 1 つで Mac の Taskboard.app の表示を変え、画面と操作を足すもの。アプリを更新してもそのまま動く。

- 型と全部の名前: `taskboard-mods.d.ts`
- 動く見本: `examples/`。近いものを写して直すのが早い。そのまま使うなら、［設定］→［拡張機能］の「サンプル」の［追加］で置ける
- この `_reference` フォルダは、アプリが起動のたびに自分の版のものに書き直す。編集しない

## 作る

```
~/Library/Application Support/taskboard/mods/
  my-mod/
    mod.json     名前と設定（省ける）
    mod.js       中身
  _reference/    この説明（アプリが書く）
  _data/         mod が $.store に残した値（アプリが書く）
  _status.json   読み込みの結果と誤り（アプリが書く）
```

フォルダの名前が mod の名前になる。`_` と `.` で始まる名前は使えない。

```json
{
  "title": "期日の色分け",
  "description": "期日が今日までのタスクに枠を付けます。",
  "version": "1.0.0",
  "api": 1,
  "settings": [{ "key": "days", "title": "何日前から付けるか", "type": "number", "default": 0 }]
}
```

`settings` の `type` は `boolean`・`string`・`number`・`choice`（`options` に選択肢）。人が設定の画面で選び、mod は `$.options.days` で読む。

```js
/// <reference path="../_reference/taskboard-mods.d.ts" />
on('ui.render', { component: 'TaskCard' }, ($, e, next) => {
  const left = e.task.due ? (Date.parse(`${e.task.due}T23:59:59`) - $.clock.now()) / 86400000 : Infinity
  return e.task.columnKind === 'open' && left < $.options.days + 1 ? Box({ border: 'orange', radius: 10 }, next(e)) : next(e)
})
```

保存すると 1 秒以内に読み直す。初めて置いた mod は、人が［設定］→［拡張機能］で有効にするまで動かない。

## 確かめる

1. 人に［設定］→［拡張機能］で有効にしてもらう（代わりに有効にする方法は無い）
2. `_status.json` を読む。`running` が true で、`error` が無ければ読み込めている。誤りには行番号が付く
3. 動きは `$.log(...)` で残し、`_status.json` の `logs` で読む

`error` は最後に起きた誤り。描く関数の中の失敗は、その 1 か所だけが元の表示に戻り、ほかは動き続ける。

## 考え方

- **描き替え**（`ui.render`）は、状態から部品を返すだけの関数にする。アプリが、状態・`$.store`・時計が変わるたびに呼び直し、変わった所だけを画面に反映する。描く中で書き込みや通知をしない
- **出来事**（`task.moved` など）で、書き込み・効果・通知をする
- 覚えておく値は `$.store` に置く。`let` の値は、保存して読み直すと消える
- 数が多い一覧には `key` を付ける

### 描き替えの場所

| 場所 | できること |
|---|---|
| `TaskCard` `ConversationCard` | 札を包む・置き換える。`next(e)` が元の札 |
| `HomeGroup` | 会話のホームの組（対応待ち・実行中・未読・待機）の題・並べ方・表示 |
| `BoardColumn` | 列の題・色・アイコン・出す件数 |
| `SidebarTask` | サイドバーのタスクの題・色・アイコン・後ろの短い文 |
| `HomeTop` `HomeBottom` `SidebarBottom` `TaskTop` `ComposerTop` `WindowOverlay` | 中身を足す |
| `Pane` | `$.ui.pane` で足した自分の画面（ホームの切り替え・右のパネル・タスクの右の欄・シート・別ウインドウ） |

包むときは `next(e)` を必ずどこかに入れる。足すときは `Column(next(e), 自分の部品)` にすると、ほかの mod の分が残る。

### やりたいことと見本

見本の無いものは、表の下の例から始める。

| やりたいこと | 使うもの | 見本 |
|---|---|---|
| 札の見た目を変える | `TaskCard` を `Box` で包む | `due-dates` |
| 新しい並べ方の画面 | `$.ui.pane` と `Pane`。図は `Canvas` | `due-dates` |
| グラフと集計 | `Chart` `Progress` `Grid` | `weekly-stats` |
| アプリの画面を横に出す | `Native`（オーケストレーター・ボード・会話） | 例 1 |
| 会話のホームの並べ方 | `HomeGroup` | 例 2 |
| 完了や会話の終わりに反応する | `task.moved` `conversation.changed` と `$.ui.effect` `$.ui.notify` | 例 3 |
| 操作とキーを足す | `$.command.register` と `command.run` | `quick-actions` |
| 時計・タイマー | `$.clock.every` と `$.store` | `focus-timer` |

```js
// 例 1: ボードを右のパネルに出す
$.ui.pane({ id: 'board', title: 'ボード', icon: 'rectangle.split.3x1', place: 'side' })
on('ui.render', { component: 'Pane', id: 'board' }, () => Native({ name: 'Board' }))

// 例 2: 待機の会話をホームに出さない
on('ui.render', { component: 'HomeGroup', id: 'idle' }, ($, e, next) => next({ ...e, hidden: true }))

// 例 3: 会話が止まって自分の番になったら、短い知らせを出す
on('conversation.changed', { from: 'running', to: 'unread' }, ($, e) => $.ui.toast(`${e.conversation.title} が終わりました`))

// 図: 位置を決めて線と部品を置く（Pane の中で返す）
Canvas({ width: 300, height: 60 },
  Line({ from: [100, 30], to: [200, 30], color: 'secondary' }),
  Place({ x: 0, y: 15 }, Text('始まり')), Place({ x: 200, y: 15 }, Text('終わり')))
```

## できないこと

- 会話の権限の確認や質問への回答、会話への送信、削除、アプリの設定の変更
- ファイルの読み書き、外との通信（`fetch` は無い）、`setTimeout`（`$.clock.after` を使う）、`import`
- 外の URL を開く（`$.app.open`）ことと、クリップボードへの書き込み（`$.app.copy`）は、人が押した操作の中だけ
- iPhone・iPad では動かない

mod のファイルは会話のエージェントも書けるので、自分の確認を自分で通せる作りにしていない。

## 上限

- 書き込み（`$.tasks`・`$.work`）と効果（`$.ui.toast`・`notify`・`effect`・`sound`）は、mod ごとに 1 分 30 回ずつ。人が押した操作の中は数えない
- 1 回の計算が 1 秒を超えた mod は止まる
- 1 つの場所に置ける部品は 4000 個まで
- 起動の直後に落ちたら、次は全部の mod を止めて開く。［設定］→［拡張機能］の［再開］で戻す

## 更新しても壊れない書き方

`api: 1` の名前・引数・値は、アプリを更新しても消えず、意味も変わらない。

- 後の版で増えた名前を使うときは、`$.supports('名前')` で確かめる。無い名前を `on` に渡しても誤りにはならず、何も起きない
- `$.experimental` の中は約束の外。無くても動くように書く（`$.experimental?.theme?.({ cardRadius: 14 })`）
- 列の id は案件ごとに違う。`columnKind`（`open`・`closed`）で判断し、id が要るときは `settings` で選べるようにする
- 画面の文字列や並びの順に頼らない。`$.data` の値を使う
