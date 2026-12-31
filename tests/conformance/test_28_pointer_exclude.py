"""protocol §11 `pointer.exclude`。只依据 docs/protocol.md；record 模式下只看设置本身，落点由 Host 单测覆盖。"""
from conftest import ctl


def test_default_off_set_and_clear(host):
    r = ctl({"cmd": "pointer.exclude"})
    assert r["display"] is None and r["active"] is False
    assert sum(d["main"] for d in r["displays"]) == 1
    for d in r["displays"]:
        assert isinstance(d["id"], int) and isinstance(d["uuid"], str) and len(d["bounds"]) == 4
    try:
        r = ctl({"cmd": "pointer.exclude", "display": "no-such-display"})
        assert r["display"] == "no-such-display" and r["active"] is False
        bad = ctl({"cmd": "pointer.exclude", "display": 3}, expect_ok=False)
        assert bad["ok"] is False and bad["error"] == "bad_args"
        assert ctl({"cmd": "pointer.exclude"})["display"] == "no-such-display"
    finally:
        assert ctl({"cmd": "pointer.exclude", "display": None})["display"] is None
