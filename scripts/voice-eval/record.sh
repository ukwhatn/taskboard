#!/bin/zsh
# corpus-voice.txt を 1 行ずつ出し、読み上げた声をマイクで録る。voice/NN.wav と refs.tsv（番号と正解の文）
# 使い方: scripts/voice-eval/record.sh [出力ディレクトリ（既定 ~/voice-eval）]
#   マイクは MIC で選ぶ（既定はシステムの入力。名前は ffmpeg -f avfoundation -list_devices true -i "" で見る）
#   録り終えた行は飛ばすので、途中でやめても同じコマンドで続きから録れる
set -uo pipefail
here=${0:A:h}
out=${1:-$HOME/voice-eval}
mic=${MIC:-default}
mkdir -p "$out/voice"
lines=("${(@f)$(<"$here/corpus-voice.txt")}")
: > "$out/refs.tsv"
for i in {1..$#lines}; do print -r -- "$(printf %02d $i)	$lines[$i]" >> "$out/refs.tsv"; done
pid=
trap '[[ -n "$pid" ]] && kill -INT $pid 2>/dev/null; rm -f "$out/voice/.rec.wav"; exit 130' INT TERM
print "いつも話す速さと声で読んでください。Enter で録り始め、読み終えたら Enter で止めます。"
for i in {1..$#lines}; do
  file="$out/voice/$(printf %02d $i).wav"
  [[ -s "$file" ]] && continue
  while true; do
    print "\n[$i/$#lines] $lines[$i]"
    read -r "?Enter で録音 " || exit 1
    rm -f "$out/voice/.rec.wav"
    ffmpeg -loglevel error -nostdin -y -f avfoundation -i ":$mic" -ac 1 -ar 48000 -flush_packets 1 "$out/voice/.rec.wav" &
    pid=$!
    # マイクが開くまでの間に話した頭が欠けないよう、音が書かれ始めてから知らせる
    until [[ $(stat -f %z "$out/voice/.rec.wav" 2>/dev/null || print 0) -gt 4096 ]]; do
      kill -0 $pid 2>/dev/null || { print -u2 "マイクを開けませんでした。システム設定の［プライバシーとセキュリティ］→［マイク］で、このターミナルを許可してください"; exit 1; }
      sleep 0.05
    done
    read -r "?● 録音中。読み終えたら Enter "
    kill -INT $pid; wait $pid 2>/dev/null; pid=
    read -r "again?Enter で次へ、r と Enter で録り直し "
    [[ "$again" == r ]] || break
  done
  mv "$out/voice/.rec.wav" "$file"
done
print "\n$#lines 本を $out/voice に録りました"
