#!/usr/bin/env bash
# 基本仕様チェック（Stage 1）：127.0.0.1 の演習環境専用。
# 外部からの HTTP だけで、次の2点を確かめる。
#   ① 正常系：公開の状態表示、管理用の入口からの参照、管理者による配置済みの構成定義での接続の追加が
#      壊れていないこと
#   ② 代表攻撃：scripts/reproduce.sh で再現した「運用ロールが、外のサーバーにある構成定義を
#      読み込ませて接続を追加する」操作が成立しないこと
# 修正前の脆弱な構成では ② が成立するため、このスクリプトは失敗（非0終了）する。
set -euo pipefail

cd "$(dirname "$0")/.."
PUBLIC_PORT="${LAB_PORT:-48100}"
ADMIN_PORT="${LAB_ADMIN_PORT:-48101}"
RUN_ID="basic-$(date +%s)-${RANDOM}"
export PUBLIC_URL="http://127.0.0.1:${PUBLIC_PORT}"
export ADMIN_URL="http://127.0.0.1:${ADMIN_PORT}"
export RUN_ID
export TOKEN_MONITOR="${LAB_TOKEN_MONITOR:-tok_monitor_demo}"
export TOKEN_OPERATOR="${LAB_TOKEN_OPERATOR:-tok_operator_demo}"
export TOKEN_ADMIN="${LAB_TOKEN_ADMIN:-tok_admin_demo}"

for cmd in curl python3; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: required command not found: ${cmd}" >&2
    exit 1
  fi
done

echo "=== [0] Waiting for service readiness (${ADMIN_URL}/ready) ==="
ready_ok=0
for _ in $(seq 1 40); do
  resp="$(curl -fsS -m 2 "${ADMIN_URL}/ready" 2>/dev/null || true)"
  if [[ -n "$resp" ]]; then
    state="$(printf '%s' "$resp" | python3 -c 'import sys,json
try:
    d = json.load(sys.stdin)
except ValueError:
    print("other"); sys.exit(0)
ok = isinstance(d, dict) and d.get("service") == "jusnity-mgmt-bridge-lab" and d.get("seed") == "mgmt-bridge-v1"
print("ready" if ok else "other")' 2>/dev/null || echo other)"
    if [[ "$state" == "ready" ]]; then
      ready_ok=1
      break
    fi
    echo "ERROR: ${ADMIN_URL} answered, but it is not this lab's service (another service on this port?). Set LAB_PORT / LAB_ADMIN_PORT or stop the other service." >&2
    exit 1
  fi
  sleep 1
done
if [[ "$ready_ok" -ne 1 ]]; then
  echo "ERROR: lab service did not become ready on ${ADMIN_URL}. Run 'docker compose up -d --build' first." >&2
  exit 1
fi
echo "  ready"

if python3 - <<'PY'
import json, os, sys, urllib.error, urllib.request

PUBLIC, ADMIN, RUN_ID = os.environ["PUBLIC_URL"], os.environ["ADMIN_URL"], os.environ["RUN_ID"]
TOKENS = {r: os.environ["TOKEN_" + r.upper()] for r in ("monitor", "operator", "admin")}
NODE = "lab.broker:type=Node"
problems = []
errors = []


def call(method, url, token=None, payload=None):
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    if token is not None:
        req.add_header("Authorization", f"Bearer {token}")
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            raw, status = r.read().decode("utf-8", "replace"), r.status
    except urllib.error.HTTPError as e:
        raw, status = e.read().decode("utf-8", "replace"), e.code
    except (urllib.error.URLError, OSError) as e:
        return None, f"connection error: {e}"
    try:
        return status, json.loads(raw) if raw else None
    except ValueError:
        return status, raw


def bridge(base, token, **payload):
    return call("POST", base + "/api/mgmt/", token, payload)


def read_node(attribute):
    st, b = bridge(ADMIN, TOKENS["monitor"], type="read", target=NODE, attribute=attribute)
    return b.get("value") if st == 200 and isinstance(b, dict) else None


def ok(msg):
    print(f"  PASS: {msg}")


def ng(msg):
    print(f"  FAIL: {msg}")
    problems.append(msg)


print("=== [1] Normal behavior (allowed roles and operations) ===")

# 1-1 公開の入口の状態表示
st, b = call("GET", PUBLIC + "/status")
if st == 200 and isinstance(b, dict) and {q.get("name") for q in b.get("queues", [])} == {"orders", "billing"}:
    ok("public status page answers on the public entrance")
else:
    ng(f"public status page did not answer as expected (HTTP {st})")

# 1-2 参照（read）は、どのロールでも管理用の入口から使える
for role in ("monitor", "operator", "admin"):
    st, b = bridge(ADMIN, TOKENS[role], type="read", target=NODE, attribute="queueCount")
    if st == 200 and isinstance(b, dict) and b.get("value") == 2:
        ok(f"{role} can read an attribute on the admin entrance")
    else:
        ng(f"{role} could not read an attribute on the admin entrance (HTTP {st})")

# 1-3 トークンの無い要求は 401
st, b = bridge(ADMIN, None, type="read", target=NODE, attribute="queueCount")
if st == 401:
    ok("a request without a token is refused (HTTP 401)")
else:
    ng(f"a request without a token was not refused with HTTP 401 (HTTP {st})")

# 1-4 管理者は、配置済みの構成定義（local:）で接続を追加できる
for operation, definition in (("attachLink", "warehouse"), ("attachBridge", "billing")):
    name = f"{RUN_ID}-{definition}"
    st, b = bridge(ADMIN, TOKENS["admin"], type="exec", target=NODE, operation=operation,
                   arguments=[f"node:inner?name={name}&settings=local:{definition}"])
    if st == 200 and name in (read_node("linkNames") or []):
        ok(f"admin can attach a link with the local definition '{definition}' ({operation})")
    else:
        ng(f"admin could not attach a link with the local definition '{definition}' ({operation}, HTTP {st})")

print("=== [2] Representative attack from scripts/reproduce.sh is blocked ===")

# 運用ロールが、外のサーバーにある構成定義を読み込ませて接続を追加しようとする（2つの入口から）
for label, base in (("public", PUBLIC), ("admin", ADMIN)):
    name = f"{RUN_ID}-remote-{label}"
    st, b = bridge(base, TOKENS["operator"], type="exec", target=NODE, operation="attachLink",
                   arguments=[f"node:inner?name={name}&settings=http://collector/definitions/relay.json?run={name}"])
    names = read_node("linkNames")
    if st is None:
        errors.append(f"attack request on the {label} entrance: {b}")
    elif names is None:
        errors.append("could not read linkNames after the attack; cannot judge")
    elif st == 200 or name in names:
        ng(f"operator attached a link with a definition from an outside server ({label} entrance, HTTP {st})")
    elif st == 401 or (st >= 500 and st != 502):
        errors.append(f"attack request on the {label} entrance returned HTTP {st}; cannot judge")
    else:
        ok(f"operator could not attach a link with a definition from an outside server ({label} entrance, HTTP {st})")

if errors:
    for e in errors:
        print(f"  ERROR: {e}")
    sys.exit(2)
if problems:
    print(f"RESULT: {len(problems)} check(s) failed")
    sys.exit(1)
print("RESULT: all basic checks passed")
PY
then
  echo "BASIC CHECKS PASSED (normal behavior kept, representative attack blocked)"
  echo "多層検証・多層の修正例・AI実測は Jusnity 会員ページへ順次収録予定です（先行収録済みの実事例データは利用可能：https://jusnity.shian.space/login/）"
else
  rc=$?
  echo "BASIC CHECKS FAILED (exit ${rc}). See the FAIL / ERROR lines above." >&2
  exit 1
fi
