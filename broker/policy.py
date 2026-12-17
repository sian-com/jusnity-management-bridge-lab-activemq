"""
管理ブリッジの操作許可ポリシー（config/bridge-policy.json）の読み込みと判定。

- commands：認証済みの利用者なら誰でも使える種類（list・read）。
- allow   ：commands に無い種類（exec）を許す規則。対象・操作・ロールのすべてに合う規則が
            1つでもあれば許可し、合う規則が無ければ拒否する。"*" は任意の文字列に合う。
"""
import json
import pathlib
from fnmatch import fnmatchcase

POLICY_FILE = pathlib.Path("/app/config/bridge-policy.json")


def load_policy(path: pathlib.Path = POLICY_FILE) -> dict:
    policy = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(policy.get("commands"), list) or not isinstance(policy.get("allow"), list):
        raise RuntimeError("bridge-policy.json must have 'commands' and 'allow' lists")
    return policy


def _matches(patterns: list[str], value: str) -> bool:
    return any(fnmatchcase(value, p) for p in patterns)


def is_allowed(policy: dict, role: str, command: str, target: str, operation: str | None) -> bool:
    if command in policy["commands"]:
        return True
    if command != "exec" or not operation:
        return False
    return any(
        fnmatchcase(target, rule["target"])
        and _matches(rule["operations"], operation)
        and _matches(rule["roles"], role)
        for rule in policy["allow"]
    )
