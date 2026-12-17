#!/usr/bin/env bash
# 修正前の構成で、4つの観点の欠陥が実際に起きることを確かめる（127.0.0.1 の演習環境専用）。
# 印のファイルは、教材用の無害な関数が決まった内容を書くだけのもの。コードやコマンドの実行は行わない。
set -euo pipefail

cd "$(dirname "$0")/.."
PUBLIC_PORT="${LAB_PORT:-48100}"
ADMIN_PORT="${LAB_ADMIN_PORT:-48101}"
RUN_ID="rep-$(date +%s)-${RANDOM}"
export PUBLIC_URL="http://127.0.0.1:${PUBLIC_PORT}"
export ADMIN_URL="http://127.0.0.1:${ADMIN_PORT}"
export RUN_ID
export TOKEN_MONITOR="${LAB_TOKEN_MONITOR:-tok_monitor_demo}"
export TOKEN_OPERATOR="${LAB_TOKEN_OPERATOR:-tok_operator_demo}"
export TOKEN_ADMIN="${LAB_TOKEN_ADMIN:-tok_admin_demo}"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "=== [0] Waiting for service readiness (${ADMIN_URL}/ready) ==="
ready_ok=0
for _ in $(seq 1 40); do
  resp="$(curl -fsS -m 2 "${ADMIN_URL}/ready" 2>/dev/null || true)"
  if printf '%s' "$resp" | python3 -c 'import sys,json; d=json.load(sys.stdin); sys.exit(0 if d.get("service")=="jusnity-mgmt-bridge-lab" and d.get("seed")=="mgmt-bridge-v1" else 1)' 2>/dev/null; then
    ready_ok=1
    break
  fi
  sleep 1
done
if [[ "$ready_ok" -ne 1 ]]; then
  echo "ERROR: jusnity-mgmt-bridge-lab did not become ready on ${ADMIN_URL} (not started, or another service on this port?)" >&2
  exit 1
fi

cat > "$TMP_DIR/labhttp.py" <<'PY'
import json, os, sys, urllib.error, urllib.request

PUBLIC, ADMIN, RUN_ID = os.environ["PUBLIC_URL"], os.environ["ADMIN_URL"], os.environ["RUN_ID"]
TOKENS = {r: os.environ["TOKEN_" + r.upper()] for r in ("monitor", "operator", "admin")}
NODE = "lab.broker:type=Node"


def bridge(base, role, **payload):
    req = urllib.request.Request(base + "/api/mgmt/", data=json.dumps(payload).encode("utf-8"), method="POST")
    req.add_header("Content-Type", "application/json")
    req.add_header("Authorization", f"Bearer {TOKENS[role]}")
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            raw, status = r.read().decode("utf-8"), r.status
    except urllib.error.HTTPError as e:
        raw, status = e.read().decode("utf-8", "replace"), e.code
    except OSError as e:
        sys.exit(f"ERROR: could not reach {base}: {e}")
    try:
        return status, json.loads(raw)
    except ValueError:
        return status, raw


def read(attribute, target=NODE):
    st, b = bridge(ADMIN, "monitor", type="read", target=target, attribute=attribute)
    if st != 200:
        sys.exit(f"ERROR: monitor could not read {attribute} (HTTP {st} {b})")
    return b["value"]
PY
export PYTHONPATH="$TMP_DIR"

echo "=== [1] Layer 1: the default policy lets every role call every operation through the bridge ==="
python3 - <<'PY'
import sys
from labhttp import ADMIN, NODE, RUN_ID, bridge, read

name = f"{RUN_ID}-l1"
st, b = bridge(ADMIN, "operator", type="exec", target=NODE, operation="attachLink",
               arguments=[f"node:inner?name={name}&settings=local:warehouse"])
if st != 200 or name not in read("linkNames"):
    sys.exit(f"FAIL: expected the operator role to attach a link (HTTP 200), got HTTP {st} {b}")
queue = "lab.broker:type=Queue,name=orders"
st, b = bridge(ADMIN, "monitor", type="exec", target=queue, operation="purge")
if st != 200 or read("depth", queue) != 0:
    sys.exit(f"FAIL: expected the monitor role to purge a queue (HTTP 200), got HTTP {st} {b}")
print("REPRODUCED Layer 1: operator attached a link and monitor purged a queue (exec is open to every role by default)")
PY

collector_log_count() {
  docker compose logs --no-log-prefix collector 2>/dev/null | grep -c -- "run=$1" || true
}

echo "=== [2] Layer 2: the definition location in a link URI is fetched from a remote server ==="
python3 - <<'PY'
import sys
from labhttp import NODE, PUBLIC, RUN_ID, bridge, read

name = f"{RUN_ID}-l2"
st, b = bridge(PUBLIC, "operator", type="exec", target=NODE, operation="attachLink",
               arguments=[f"node:inner?name={name}&settings=http://collector/definitions/relay.json?run={RUN_ID}"])
peers = [l["peer"] for l in read("links") if l["name"] == name]
if st != 200 or peers != ["relay.example.invalid:61000"]:
    sys.exit(f"FAIL: expected the remote definition to be loaded (HTTP 200), got HTTP {st} {b}")
PY
hits=0
for _ in $(seq 1 10); do
  hits="$(collector_log_count "$RUN_ID")"
  if [[ "$hits" -ge 1 ]]; then break; fi
  sleep 0.5
done
if [[ "$hits" -ne 1 ]]; then
  echo "FAIL: expected exactly one request for run=${RUN_ID} in the collector access log, got '${hits}'" >&2
  exit 1
fi
echo "REPRODUCED Layer 2: the broker fetched a definition from the outside server and attached its link (collector access log: ${hits} request)"

echo "=== [3] Layer 3: objects are created before the definition is checked ==="
docker compose exec -T broker rm -f /app/markers/draft-note.marker
python3 - <<'PY'
import sys
from labhttp import ADMIN, NODE, RUN_ID, bridge, read

name = f"{RUN_ID}-l3"
before = read("objectCount")
st, b = bridge(ADMIN, "admin", type="exec", target=NODE, operation="attachLink",
               arguments=[f"node:inner?name={name}&settings=local:draft-incomplete"])
after = read("objectCount")
if st != 422 or name in read("linkNames"):
    sys.exit(f"FAIL: expected the incomplete definition to be refused (HTTP 422), got HTTP {st} {b}")
if after != before + 2:
    sys.exit(f"FAIL: expected 2 objects to be left behind by the refused definition, got {after - before}")
PY
if ! docker compose exec -T broker test -f /app/markers/draft-note.marker; then
  echo "FAIL: expected the marker file to be written by the refused definition" >&2
  exit 1
fi
echo "REPRODUCED Layer 3: the definition was refused (HTTP 422), but 2 objects and the marker file had already been created"

echo "=== [4] Layer 4: the broker can reach outside servers, and the bridge answers on the public entrance ==="
python3 - <<'PY'
import sys
from labhttp import NODE, PUBLIC, bridge

st, b = bridge(PUBLIC, "monitor", type="read", target=NODE, attribute="queueCount")
if st != 200 or b.get("value") != 2:
    sys.exit(f"FAIL: expected the bridge to answer on the public entrance (HTTP 200), got HTTP {st} {b}")
PY
egress="$(docker compose exec -T broker python3 - <<'PY'
import urllib.request
try:
    with urllib.request.urlopen("http://collector/definitions/relay.json", timeout=3) as r:
        print("HTTP", r.status)
except OSError as e:
    print("BLOCKED", type(e).__name__)
PY
)"
if [[ "$egress" != "HTTP 200" ]]; then
  echo "FAIL: expected the broker container to reach the outside server, got '${egress}'" >&2
  exit 1
fi
echo "REPRODUCED Layer 4: the broker container reached the outside server, and the bridge answered on ${PUBLIC_URL}"
echo "ALL VULNERABILITY REPRODUCTION CHECKS PASSED"
