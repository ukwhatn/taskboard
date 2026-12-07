# サイドバーの「会話」の組の確かめ方の共通の手順（source して使う。check-sidebar.sh・check-ipad-sidebar.sh・check-phone-nav.sh）。
# fixtures（demo+demo-laptop）の時刻は固定なので、debug の /fixture/conversation で今から数えた時刻の会話に替える（docs/app/home.md「会話の組」）。
#
#   seed_conversations <port>   入れる
#   CONVERSATIONS_RUNNING・CONVERSATIONS_RECENT・CONVERSATIONS_ENDED   入れた後に出るはずの並び（タスクの番号）

# 行はタスクの単位（番号）。委譲先の会話は行にせず、そのタスクの状態に数える。タスクに結ばれていない会話（d-orch）は出さない
# 実行中: 会話の始まりの新しい順。#214 は d-checkout と委譲先の d-e2e の 2 本で 1 行、定期起動の回（d-sched-run）は数えない
CONVERSATIONS_RUNNING="214 302"
# 最近終わった: 終わった時刻の新しい順に 10 件。#209 は委譲先 d-sub が 30 秒前に終わったので先頭、#222 は終了。
# #203 は 10 件を超え、#223 は 24 時間より前、定期起動の回（d-sched、#219）は数えないので出ない
CONVERSATIONS_RECENT="209 200 222 199 215 216 211 217 218 207"
CONVERSATIONS_ENDED="222"

seed_conversations() {
    local port=$1
    inject() { curl -sf -XPOST "http://127.0.0.1:$port/fixture/conversation" -d "$1" >/dev/null || echo "FAIL /fixture/conversation $1" >&2; }
    inject '{"id": "d-e2e", "phase": "running", "startedAgo": 60}'
    inject '{"id": "d-checkout", "phase": "running", "startedAgo": 300}'
    inject '{"id": "d-deps", "phase": "running", "startedAgo": 900}'
    inject '{"id": "d-deps", "as": "d-sched-run", "title": "定期起動の回（実行中）", "purpose": "schedule", "phase": "running", "startedAgo": 10}'
    inject '{"id": "d-lead", "phase": "idle", "endedAgo": 60}'
    inject '{"id": "d-orch", "phase": "idle", "endedAgo": 20}'
    inject '{"id": "d-review", "phase": "idle", "endedAgo": 300}'
    inject '{"id": "d-review", "as": "d-sub", "title": "在庫 API の調査（委譲先）", "parent": "d-review", "phase": "idle", "endedAgo": 30}'
    inject '{"id": "d-coupon", "phase": "stopped", "runner": "none", "endedAgo": 600}'
    local i=1
    for task in 199 215 216 211 217 218 207 203; do
        inject "{\"id\": \"d-review\", \"as\": \"d-old-$i\", \"title\": \"過去の会話 $i\", \"task\": $task, \"phase\": \"idle\", \"endedAgo\": $((i * 3600))}"
        i=$((i + 1))
    done
    inject '{"id": "d-review", "as": "d-day", "title": "前の日の会話", "task": 223, "phase": "idle", "endedAgo": 90000}'
    inject '{"id": "d-review", "as": "d-sched", "title": "定期起動の回", "task": 219, "purpose": "schedule", "phase": "idle", "endedAgo": 10}'
    sleep 1
}
