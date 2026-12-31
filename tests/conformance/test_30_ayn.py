"""protocol §15 AYN 键：默认关，关着时控制口不能触发。"""
from conftest import ctl


def test_off_by_default(host):
    r = ctl({"cmd": "ayn"})
    assert r["on"] is False and r["status"] is None and r["shorts"] == 0 and r["longs"] == 0
    assert ctl({"cmd": "ayn", "press": "short"}, expect_ok=False)["error"] == "off"
    assert ctl({"cmd": "ayn", "press": "x"}, expect_ok=False)["error"] == "bad_args"
