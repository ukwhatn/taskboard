# サイドバーの「会話」の組の確かめ方の共通の手順（source して使う。check-sidebar.sh・check-ipad-sidebar.sh・check-phone-nav.sh）。
# fixtures（demo+demo-laptop）の時刻は固定なので、debug の /fixture/conversation で今から数えた時刻の会話に替える（docs/app/home.md「会話の組」）。
#
#   seed_conversations <port>   入れる
#   CONVERSATIONS_RUNNING・CONVERSATIONS_RECENT   入れた後に出るはずの並び（会話の id）

# 実行中: 始まった時刻の新しい順。定期起動の回（d-sched-run）は出ない
CONVERSATIONS_RUNNING="d-e2e d-checkout d-deps"
# 最近終わった: 終わった時刻の新しい順に 10 件。d-coupon は終了。d-old-7・d-old-8 は 10 件を超え、d-day は 24 時間より前、d-sched は定期起動の回なので出ない
CONVERSATIONS_RECENT="d-lead d-orch d-review d-coupon d-old-1 d-old-2 d-old-3 d-old-4 d-old-5 d-old-6"

seed_conversations() {
    local port=$1
    inject() { curl -sf -XPOST "http://127.0.0.1:$port/fixture/conversation" -d "$1" >/dev/null || echo "FAIL /fixture/conversation $1" >&2; }
    inject '{"id": "d-e2e", "phase": "running", "startedAgo": 60}'
    inject '{"id": "d-checkout", "phase": "running", "startedAgo": 300}'
    inject '{"id": "d-deps", "phase": "running", "startedAgo": 900}'
    inject '{"id": "d-deps", "as": "d-sched-run", "title": "定期起動の回（実行中）", "purpose": "schedule", "phase": "running", "startedAgo": 10}'
    inject '{"id": "d-lead", "phase": "idle", "endedAgo": 60}'
    inject '{"id": "d-orch", "phase": "idle", "endedAgo": 120}'
    inject '{"id": "d-review", "phase": "idle", "endedAgo": 300}'
    inject '{"id": "d-coupon", "phase": "stopped", "runner": "none", "endedAgo": 600}'
    for i in 1 2 3 4 5 6 7 8; do
        inject "{\"id\": \"d-review\", \"as\": \"d-old-$i\", \"title\": \"過去の会話 $i\", \"phase\": \"idle\", \"endedAgo\": $((i * 3600))}"
    done
    inject '{"id": "d-review", "as": "d-day", "title": "前の日の会話", "phase": "idle", "endedAgo": 90000}'
    inject '{"id": "d-review", "as": "d-sched", "title": "定期起動の回", "purpose": "schedule", "phase": "idle", "endedAgo": 30}'
    sleep 1
}
