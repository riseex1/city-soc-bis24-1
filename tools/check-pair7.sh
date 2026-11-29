#!/usr/bin/env bash
set -euo pipefail
umask 022
out="$RUNNER_TEMP/submission"
mkdir -p "$out"
cp HARDEN.md EVENTS.md "$out/"
git worktree add --detach "$RUNNER_TEMP/before" 46c9ab0c0e8a0d3312347a6ed10e4ec80094882e
docker network create city
umask 077
token=$(openssl rand -hex 32)
key=$(openssl rand -hex 32)
client=$(openssl rand -hex 32)
for dir in "$PWD" "$RUNNER_TEMP/before"; do
  printf 'SECRET_KEY=%s\nOIDC_CLIENT_SECRET=%s\nNATS_TOKEN=%s\nNATS_URL=nats://nats:4222\n' "$key" "$client" "$token" > "$dir/.env"
done
docker run --detach --name pair7-nats --network city --network-alias nats nats:2.10-alpine --auth "$token" >/dev/null
docker run --detach --name pair7-gateway --network city -p 127.0.0.1:8080:8080 caddy:2.8-alpine caddy reverse-proxy --from :8080 --to soc:8000 >/dev/null
record() {
  local id
  id=$(docker compose ps -q web)
  for container in pair7-gateway "$id" pair7-nats; do
    printf '$ docker port %s\n' "$(docker inspect -f '{{.Name}}' "$container")"
    docker port "$container"
  done
  docker exec "$id" id
  docker exec "$id" stat -c '%a %u:%g %n' /app /data /data/soc.sqlite
  curl -fsS --retry 6 --retry-all-errors http://127.0.0.1:8080/health
  test -z "$(docker port "$id")"
  test -z "$(docker port pair7-nats)"
  test "$(docker port pair7-gateway 8080/tcp)" = '127.0.0.1:8080'
}
(
  cd "$RUNNER_TEMP/before"
  docker compose up -d --build --wait --wait-timeout 120
  record > "$out/before.txt"
  docker compose down
)
# Повторно используем тот же именованный том, как при обновлении пары 6.
docker compose up -d --build --wait --wait-timeout 120
record > "$out/after.txt"
web=$(docker compose ps -q web)
test "$(docker exec "$web" id -u)" = 10001
test "$(docker exec "$web" stat -c '%a' /data)" = 700
test "$(docker exec "$web" stat -c '%a' /data/soc.sqlite)" = 600
docker exec "$web" python -m pip check
mkdir -p "$RUNNER_TEMP/test-context"
cp requirements-dev.txt "$RUNNER_TEMP/test-context/"
docker build -q --target test -f - -t soc-seven-tests "$RUNNER_TEMP/test-context" <<'EOF'
FROM d8-soc-web AS test
USER root
COPY requirements-dev.txt .
RUN pip install -q -r requirements-dev.txt
EOF
docker run --rm --user 10001:10001 -v "$PWD/tests:/app/tests:ro" soc-seven-tests python -m pytest -q -p no:cacheprovider /app/tests | tee "$out/checks.txt"
docker compose exec -T web python - <<'PY' | tee -a "$out/checks.txt"
import asyncio, json, os, sqlite3, time
import nats
from citykit import make_event, topic_for
from citykit.logs import now_iso
async def send():
    nc = await nats.connect(os.environ["NATS_URL"], token=os.environ["NATS_TOKEN"])
    event = make_event("grid", "web", "city.grid.alarm.raised.v1", "meter/lab", {"meter":"lab"})
    await nc.publish(topic_for(event["type"]), json.dumps(event).encode())
    await nc.publish("city.logs.bank", json.dumps({"district":"bank","event":"pair7.checked","ts":now_iso(),"outcome":"success"}).encode())
    await nc.drain()
    return event["id"]
eid = asyncio.run(send())
with sqlite3.connect("/data/soc.sqlite") as db:
    for _ in range(40):
        handled = db.execute("SELECT 1 FROM handled_grid_events WHERE event_id=?", (eid,)).fetchone()
        logged = db.execute("SELECT 1 FROM logs WHERE district='bank' AND event='pair7.checked'").fetchone()
        if handled and logged:
            break
        time.sleep(.25)
    else:
        raise RuntimeError("Timed out waiting for SOC")
print("Core NATS -> SOC: bank log stored; grid alarm event handled.")
PY
# Проверяем реальный Git-снимок и предков сдаваемой ветки, без значений секретов в выводе.
test "$(git ls-files -- '.env' '.env.*')" = '.env.example'
git check-ignore -q .env
git check-ignore -q .env.local
scan="$RUNNER_TEMP/gitleaks.log"
docker run --rm -v "$PWD:/repo:ro" -w /repo -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e GIT_CONFIG_VALUE_0=/repo zricethezav/gitleaks:v8.24.3 git --redact --no-banner --no-color --log-opts=HEAD . > "$scan" 2>&1
cat "$scan"
python - "$scan" "$RUNNER_TEMP/scan.html" <<'PY'
from pathlib import Path
from html import escape
import os, sys
output = Path(sys.argv[1]).read_text()
body = "$ gitleaks git --redact --log-opts=HEAD .\n" + output + "\nExit code: 0\n\n$ git ls-files -- '.env' '.env.*'\n.env.example"
Path(sys.argv[2]).write_text("<meta charset=utf-8><title>Gitleaks</title><style>body{background:#131b24;color:#edf4f8;padding:28px;font:20px monospace}pre{white-space:pre-wrap;line-height:1.55}</style><h2>City SOC / Secret scan</h2><p>GitHub Actions run " + os.environ["GITHUB_RUN_ID"] + "</p><pre>" + escape(body) + "</pre>")
PY
google-chrome --headless --disable-gpu --no-sandbox --hide-scrollbars --window-size=1280,600 --screenshot="$out/secret-scan.png" "file://$RUNNER_TEMP/scan.html"
test -s "$out/secret-scan.png"
