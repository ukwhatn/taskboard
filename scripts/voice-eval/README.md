# voice-eval

会話の入力欄の音声入力の認識と校正を、同じ音声ファイルで比べる。比べるのは次の 4 つ。

- 置き換える前の Apple の `DictationTranscriber`（`apple`。入力欄と同じく 4096 フレームずつ実時間で流す）
- 端末の中の Whisper（`whisper`。アプリの `App/Sources/Voice/WhisperRecognizer.swift` と `VoiceAudioConverter.swift` を symlink で読む）
- 端末の中の Haas（`haas`。同じく `HaasRecognizer.swift` を読む。Apple silicon の Mac だけ）
- Whisper と Haas の結果を daemon と同じ手順（`ClaudeDictationPolish`）で校正したもの（`polish`・`haas-polish`）

```sh
scripts/voice-eval/run.sh /tmp/voice-eval            # 全部の条件
scripts/voice-eval/run.sh /tmp/voice-eval mac polish # 条件を選ぶ
```

- `corpus.txt` の 1 行が 1 本の音声。`make-audio.sh` が `say -v Kyoko` で作り、`ffmpeg` で -30 dB にした小さい声の版も作る
- `context.json` は会話の文脈（タスクの題と番号、最近の発言）。Whisper の語彙と校正の文脈は、アプリと同じく `DictationVocabulary`・`DictationPolishRequest` で組む。発言には、corpus の技術語の半分ほど（Stop hook・ConversationService・snapshot test・AppDefaults・WebSocket・README）だけを入れてある
- モデルは作業ディレクトリの `models/` に取得する（アプリの置き場は使わない）
- CER は `score.py`。NFKC・小文字にそろえ、空白と句読点を除いた文字の編集距離を正解の字数で割る
- `polish` は `claude -p` を 1 本ずつ回すので、この Mac の Claude Code の利用枠を使う。校正の結果は回ごとに揺れるので、5 回以上回した平均で比べる
- `endpoint` はハンズフリーの終わりの判定（`DictationEndpoint`）を、音声の後ろに 3 秒の無音を付けて流す

## 結果（2026-12-24、M4 Pro、音声は normal）

校正後は 6 回ずつ回した平均（かっこは最小〜最大）。言い淀みは「えーと」「いや、18 Pro で」のような 4 本（リポジトリには入れていない）。

| 条件 | 認識だけの CER | 校正後の CER | 言い淀みの 4 本の校正後 | 認識の時間（平均） |
|---|---|---|---|---|
| Whisper（語彙あり） | 15.2% | 6.0%（3.8〜7.3） | 21.8%（21.3〜24.1） | 1.41 秒 |
| Haas（語彙なし。アプリの使い方） | 30.7% | 8.3%（6.5〜9.2） | 16.7%（13.0〜21.3） | 0.04 秒 |
| Haas（読みの無い会話の語彙を渡す） | 35.1% | - | - | - |
| Haas（開発の用語 22 語を読みつきで渡す） | 21.7% | 7.8%（7.1〜8.2） | 12.3%（11.1〜16.7） | 0.05 秒 |

- 精度は一長一短で、Haas を選んだ理由は速さ。離してから送るまでは、同じ音声で Whisper 2.3 秒、Haas 1.2 秒（アプリで実測）
- Haas の認識だけの CER が高いのは、英語の語をカタカナで書くため（「カンバセーションサービス」）。校正が会話の文脈で直すが、「フィーチャーブランチ」のように残る語がある
- 読みつきの辞書は校正後の差が小さく、「3 台」を「散財」にする誤りも出たので使わない
- 校正は回ごとに揺れ、1 回だけ比べると順位が入れ替わった
- 声のすぐ後で音が終わると、Haas は「いいえ」を「いい」と読んだ（4 つの声のうち 2 つ）。後ろに無音を 0.3 秒以上足すと 4 つとも読めたので、アプリは 0.5 秒足す
- 12 本を 0.4 秒の間でつないだ 66 秒の音も、文を落とさずに読めた

音声は合成音声なので、人の声・マイクの雑音・AirPods の通話用の形式での精度は測っていない。
