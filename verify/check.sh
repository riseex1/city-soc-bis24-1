#!/usr/bin/env bash
set -euo pipefail
export OUT="$RUNNER_TEMP/Pair-8-SOC"
mkdir -p "$OUT"
src="$RUNNER_TEMP/snapshot-source"
git clone --quiet --single-branch -b pair-8-snapshot "https://github.com/$GITHUB_REPOSITORY.git" "$src"
cd "$src"
test "$(git rev-parse HEAD)" = "e4e0701ffddddc9de7d2c512f6256841d7ecb681"
git tag snapshot-v1.0 "e4e0701ffddddc9de7d2c512f6256841d7ecb681"
git bundle create "$OUT/district-soc.bundle" refs/heads/pair-8-snapshot refs/tags/snapshot-v1.0
git bundle verify "$OUT/district-soc.bundle"
git clone --quiet -b snapshot-v1.0 "$OUT/district-soc.bundle" "$RUNNER_TEMP/clean"
cd "$RUNNER_TEMP/clean"
test ! -e .env && test ! -e .snapshot && test -z "$(git status --porcelain)"
cp SNAPSHOT.md HARDEN.md "$OUT/"
echo "$ git clone -b snapshot-v1.0 district-soc.bundle district-soc" > "$OUT/checks.txt"
git rev-parse HEAD >> "$OUT/checks.txt"
python3 snapshot.py 2>&1 | tee "$RUNNER_TEMP/up.log"
grep -E 'docker compose up|Container soc-snapshot-.* (Started|Healthy)|HTTP 200' "$RUNNER_TEMP/up.log" | tail -15 >> "$OUT/checks.txt"
dc=(docker compose -p soc-snapshot --env-file .snapshot/runtime.env -f snapshot/compose.yaml)
id=$("${dc[@]}" ps -q web)
test "$(docker exec "$id" id -u)" = 10001
test "$(docker exec "$id" stat -c %a /data/soc.sqlite)" = 600
for s in passport transport web; do test -z "$(docker port "$("${dc[@]}" ps -q "$s")")"; done
test "$(docker port "$("${dc[@]}" ps -q gateway)" 8080/tcp)" = '127.0.0.1:8080'
"${dc[@]}" exec -T web python - <<'PY' | tee -a "$OUT/checks.txt"
import json, asyncio, os, sqlite3, time
import nats
from citykit import make_event, topic_for
from citykit.logs import now_iso
async def run():
    nc=await nats.connect(os.environ["NATS_URL"],token=os.environ["NATS_TOKEN"])
    e=make_event("grid","web","city.grid.alarm.raised.v1","meter/demo",{"meter":"demo"})
    for _ in range(2):
        await nc.publish(topic_for(e["type"]),json.dumps(e).encode())
    await nc.publish("city.logs.grid",json.dumps({"district":"grid","event":"snapshot.check","ts":now_iso(),"outcome":"success"}).encode())
    await nc.drain()
    return e["id"]
eid=asyncio.run(run())
with sqlite3.connect("/data/soc.sqlite") as db:
    for _ in range(50):
        if db.execute("select count(*) from handled_grid_events where event_id=?",(eid,)).fetchone()[0]==1 and db.execute("select count(*) from alerts where rule='grid_alarm'").fetchone()[0]==1 and db.execute("select count(*) from logs where event='snapshot.check'").fetchone()[0]==1: break
        time.sleep(.2)
    else: raise RuntimeError("SOC delivery failed")
print("Core NATS -> SOC: log stored; duplicate event -> 1 alert")
PY
python -m venv "$RUNNER_TEMP/venv"
source "$RUNNER_TEMP/venv/bin/activate"
pip -q install -r requirements-dev.txt playwright
python -m pytest -q | tee -a "$OUT/checks.txt"
docker run --rm -v "$PWD:/repo:ro" -w /repo -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e GIT_CONFIG_VALUE_0=/repo zricethezav/gitleaks:v8.24.3 git --redact --no-banner --no-color --log-opts=HEAD . 2>&1 | tee -a "$OUT/checks.txt"
test "$(git ls-files -- '.env' '.env.*')" = .env.example
test -z "$(git ls-files | grep -Ei '(^|/)(\.snapshot/|\.env$)|\.(db|sqlite|pem|key|dump|bundle|sql)$' || true)"
python -u "$GITHUB_WORKSPACE/verify/snapshot_session.py" | tee -a "$OUT/checks.txt"
test -s "$OUT/01-clean-start.png" && test -s "$OUT/02-panel.png"
