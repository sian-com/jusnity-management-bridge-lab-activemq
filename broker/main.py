"""
教材用の最小メッセージ中継アプリと、その HTTP 管理ブリッジ（非公式・架空データ）。

- GET  /status    ：公開の状態表示（キューの件数だけ）
- POST /api/mgmt/ ：管理ブリッジ。管理対象の一覧（list）、属性の参照（read）、操作の呼び出し（exec）

この main ブランチには、教材用に次の欠陥を意図的に残している。
  1. 既定の操作許可ポリシーが、どのロールにも全操作の exec を許す（config/bridge-policy.json）。
  2. 接続先 URI の settings に書かれた場所から、スキームも取得先も確かめずに構成定義を読み込む（links.py）。
  3. 構成定義を確かめる前に、その中のオブジェクトをすべて生成する（links.py）。
  4. 中継アプリから外のサーバーへ通信でき、公開の入口からも管理ブリッジに届く（docker-compose.yml・gateway）。
"""
import hmac
import os
import threading
from typing import Literal

from fastapi import FastAPI, Header, HTTPException
from pydantic import BaseModel, ConfigDict, Field

import links as linklib
from policy import is_allowed, load_policy

SERVICE = "jusnity-mgmt-bridge-lab"
SEED = "mgmt-bridge-v1"
VARIANT = "vulnerable-main"

NODE = "lab.broker:type=Node"
QUEUE_PREFIX = "lab.broker:type=Queue,name="

TOKENS = {
    "monitor": os.environ["BRIDGE_TOKEN_MONITOR"],
    "operator": os.environ["BRIDGE_TOKEN_OPERATOR"],
    "admin": os.environ["BRIDGE_TOKEN_ADMIN"],
}
if not all(TOKENS.values()) or len(set(TOKENS.values())) != len(TOKENS):
    raise RuntimeError("BRIDGE_TOKEN_* must be non-empty and different from each other")

POLICY = load_policy()
LOCK = threading.Lock()
QUEUES: dict[str, int] = {"orders": 12, "billing": 4}
LINKS: dict[str, dict] = {}
OBJECTS: list[dict] = []

app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)


class BridgeRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    type: Literal["list", "read", "exec"]
    target: str = Field(default="", max_length=200)
    attribute: str | None = Field(default=None, max_length=60)
    operation: str | None = Field(default=None, max_length=60)
    arguments: list[str] = Field(default_factory=list, max_length=4)


def authenticate(authorization: str | None) -> str:
    """Bearer トークンからロールを決める。トークンが無い・空・一致しないときは 401。"""
    scheme, _, presented = (authorization or "").partition(" ")
    if scheme == "Bearer" and presented:
        for role, token in TOKENS.items():
            if hmac.compare_digest(presented.encode("utf-8"), token.encode("utf-8")):
                return role
    raise HTTPException(status_code=401, detail="authentication_required")


def read_attribute(target: str, attribute: str | None):
    if target == NODE:
        values = {
            "linkCount": len(LINKS),
            "linkNames": sorted(LINKS),
            "links": [LINKS[n] for n in sorted(LINKS)],
            "objectCount": len(OBJECTS),
            "queueCount": len(QUEUES),
        }
    elif target.removeprefix(QUEUE_PREFIX) in QUEUES and target.startswith(QUEUE_PREFIX):
        values = {"depth": QUEUES[target.removeprefix(QUEUE_PREFIX)]}
    else:
        raise HTTPException(status_code=404, detail="unknown_target")
    if attribute not in values:
        raise HTTPException(status_code=404, detail="unknown_attribute")
    return values[attribute]


def execute(target: str, operation: str | None, arguments: list[str]):
    if target == NODE and operation in ("attachLink", "attachBridge"):
        if len(arguments) != 1 or len(arguments[0]) > 2000:
            raise HTTPException(status_code=422, detail="one_link_uri_required")
        try:
            return linklib.attach(arguments[0], LINKS, OBJECTS)
        except linklib.LinkError as exc:
            raise HTTPException(status_code=exc.status, detail=exc.detail)
    if target.startswith(QUEUE_PREFIX) and target.removeprefix(QUEUE_PREFIX) in QUEUES and operation == "purge":
        name = target.removeprefix(QUEUE_PREFIX)
        removed, QUEUES[name] = QUEUES[name], 0
        return {"queue": name, "removed": removed}
    raise HTTPException(status_code=404, detail="unknown_operation")


@app.get("/ready")
def ready():
    return {"service": SERVICE, "seed": SEED, "variant": VARIANT}


@app.get("/status")
def status():
    with LOCK:
        return {"service": SERVICE, "queues": [{"name": n, "depth": d} for n, d in sorted(QUEUES.items())]}


@app.post("/api/mgmt/")
def bridge(req: BridgeRequest, authorization: str | None = Header(default=None)):
    role = authenticate(authorization)
    if not is_allowed(POLICY, role, req.type, req.target, req.operation):
        raise HTTPException(status_code=403, detail="operation_not_allowed")
    with LOCK:
        if req.type == "list":
            value = {NODE: ["attachLink", "attachBridge"], **{QUEUE_PREFIX + n: ["purge"] for n in sorted(QUEUES)}}
        elif req.type == "read":
            value = read_attribute(req.target, req.attribute)
        else:
            value = execute(req.target, req.operation, req.arguments)
    return {"type": req.type, "value": value}
