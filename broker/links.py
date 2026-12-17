"""
接続先 URI と構成定義の読み込み、構成定義からのオブジェクトの生成。

接続先 URI（教材用に創作した書式）
  node:inner?name=<接続名>&settings=<構成定義の場所>
  bundle:(<接続先 URI>,<接続先 URI>,...)      … 複数の接続先をまとめて渡す書式（入れ子にできる）

構成定義の場所
  local:<名前>   … /app/definitions/<名前>.json（配置済みの構成定義）
  それ以外       … URL として取得する

構成定義の "objects" は、factory（ファクトリの名前）ごとに FACTORIES の関数で生成する。
表にあるのは教材用の無害な関数だけで、コードやコマンドを実行するものは置いていない。
"""
import json
import pathlib
import re
import urllib.error
import urllib.request
from urllib.parse import parse_qs

DEFINITIONS_DIR = pathlib.Path("/app/definitions")
MARKERS_DIR = pathlib.Path("/app/markers")
LOCAL_NAME_RE = re.compile(r"[a-z0-9][a-z0-9-]{0,39}")
ID_RE = re.compile(r"[a-z0-9][a-z0-9-]{0,59}")
MAX_DEFINITION_BYTES = 64 * 1024


class LinkError(Exception):
    def __init__(self, status: int, detail: str):
        super().__init__(detail)
        self.status = status
        self.detail = detail


# --- ファクトリ（オブジェクトを生成する関数）の表 ---------------------------------

def _record_creation(factory: str, object_id: str) -> None:
    """生成したことの印として、ファクトリの名前と ID を1行だけ書く。"""
    with (MARKERS_DIR / "created.log").open("a", encoding="utf-8") as f:
        f.write(f"{factory} {object_id}\n")


def make_link_pool(object_id: str, args: dict) -> dict:
    return {"id": object_id, "kind": "pool", "size": args.get("size")}


def make_link_node(object_id: str, args: dict) -> dict:
    return {"id": object_id, "kind": "node", "peer": args.get("peer")}


def make_marker_note(object_id: str, args: dict) -> dict:
    """教材用の無害な関数。決まった内容の印のファイルを1つ書くだけで、引数は使わない。"""
    (MARKERS_DIR / f"{object_id}.marker").write_text("lab marker\n", encoding="utf-8")
    return {"id": object_id, "kind": "marker"}


FACTORIES = {
    "link_pool": make_link_pool,
    "link_node": make_link_node,
    "marker_note": make_marker_note,
}


def create_object(spec: dict) -> dict:
    factory = spec.get("factory") if isinstance(spec, dict) else None
    object_id = spec.get("id") if isinstance(spec, dict) else None
    args = spec.get("args", {}) if isinstance(spec, dict) else None
    if not isinstance(factory, str) or factory not in FACTORIES:
        raise LinkError(422, "unknown_factory")
    if not isinstance(object_id, str) or not ID_RE.fullmatch(object_id) or not isinstance(args, dict):
        raise LinkError(422, "invalid_definition")
    obj = FACTORIES[factory](object_id, args)
    _record_creation(factory, object_id)
    return obj


# --- 接続先 URI ---------------------------------------------------------------

def split_bundle(inner: str) -> list[str]:
    parts, depth, current = [], 0, ""
    for ch in inner:
        if ch == "," and depth == 0:
            parts.append(current)
            current = ""
            continue
        depth += {"(": 1, ")": -1}.get(ch, 0)
        current += ch
    parts.append(current)
    return parts


def parse_link_uri(uri: str) -> list[tuple[str, str]]:
    """接続先 URI を（接続名, 構成定義の場所）の一覧にする。"""
    scheme, _, rest = uri.partition(":")
    if scheme == "bundle" and rest.startswith("(") and rest.endswith(")"):
        nodes = []
        for part in split_bundle(rest[1:-1]):
            nodes.extend(parse_link_uri(part))
        return nodes
    if scheme == "node":
        _, _, query = rest.partition("?")
        params = parse_qs(query)
        name = params.get("name", [""])[-1]
        settings = params.get("settings", [""])[-1]
        if ID_RE.fullmatch(name) and settings:
            return [(name, settings)]
    raise LinkError(422, "invalid_link_uri")


# --- 構成定義の読み込みと、接続先の追加 -------------------------------------------

def load_definition(location: str) -> dict:
    if location.startswith("local:"):
        name = location.removeprefix("local:")
        if not LOCAL_NAME_RE.fullmatch(name):
            raise LinkError(422, "invalid_definition_name")
        path = DEFINITIONS_DIR / f"{name}.json"
        if not path.is_file():
            raise LinkError(404, "definition_not_found")
        raw = path.read_bytes()[:MAX_DEFINITION_BYTES]
    else:
        try:
            with urllib.request.urlopen(location, timeout=3) as r:
                raw = r.read(MAX_DEFINITION_BYTES)
        except ValueError:
            raise LinkError(422, "invalid_definition_location")
        except (urllib.error.URLError, OSError):
            raise LinkError(502, "definition_fetch_failed")
    try:
        definition = json.loads(raw)
    except ValueError:
        raise LinkError(422, "invalid_definition")
    if not isinstance(definition, dict) or not isinstance(definition.get("objects"), list):
        raise LinkError(422, "invalid_definition")
    return definition


def check_definition(definition: dict) -> dict:
    """接続先として使える構成定義かを確かめ、接続の本体になるオブジェクトの定義を返す。"""
    nodes = [o for o in definition["objects"] if o["factory"] == "link_node"]
    if len(nodes) != 1:
        raise LinkError(422, "definition_has_no_link_node")
    if not isinstance(nodes[0].get("args", {}).get("peer"), str):
        raise LinkError(422, "link_node_has_no_peer")
    return nodes[0]


def attach(uri: str, links: dict, objects: list) -> list[dict]:
    """接続先 URI の構成定義を読み込み、オブジェクトを生成して、接続先の一覧に加える。"""
    attached = []
    for name, location in parse_link_uri(uri):
        if name in links:
            raise LinkError(409, "link_already_exists")
        definition = load_definition(location)
        created = []
        for spec in definition["objects"]:
            obj = create_object(spec)
            objects.append(obj)
            created.append(obj["id"])
        node = check_definition(definition)
        links[name] = {"name": name, "peer": node["args"]["peer"], "objects": created}
        attached.append(links[name])
    return attached
