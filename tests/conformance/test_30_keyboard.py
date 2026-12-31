"""protocol §14：kbd.subscribe、ime.next。record 注入器不会真的换输入法；焦点用 ctl focus 模拟。"""
import pytest

from conftest import ctl, events_since, mark, pair


@pytest.fixture
def dev():
    c, d, _, _, _ = pair()
    yield c, d
    c.close()


def test_ime_reported_and_focus_only_on_request(dev):
    c, _ = dev
    c.send(type="kbd.subscribe", on=True)
    c.drain(1.0)
    c.send(type="kbd.subscribe", on=True, focus=True)
    m = c.recv_type("kbd")
    assert set(m) == {"type", "ime", "editing"}
    assert set(m["ime"]) == {"id", "name", "short", "count"} and m["ime"]["count"] >= 1 and m["ime"]["short"]
    c.drain(0.5)
    ctl({"cmd": "focus", "editing": True})
    assert c.recv_type("kbd")["editing"] is True
    ctl({"cmd": "focus", "editing": False})
    assert c.recv_type("kbd")["editing"] is False
    # 只订输入法的连接收不到焦点
    c.send(type="kbd.subscribe", on=True, focus=False)
    c.drain(0.5)
    ctl({"cmd": "focus", "editing": True})
    assert not [x for x in c.drain(0.6) if x["type"] == "kbd"]


def test_silent_without_subscription(dev):
    c, _ = dev
    ctl({"cmd": "focus", "editing": True})
    ctl({"cmd": "focus", "editing": False})
    assert not [x for x in c.drain(0.6) if x["type"] in ("kbd", "error")]


def test_ime_next_recorded(dev):
    c, d = dev
    n = mark()
    c.send(type="ime.next", seq=900, ts=1)
    assert [e["kind"] for e in events_since(n, d)] == ["ime"]


@pytest.mark.parametrize("m", [{"type": "kbd.subscribe"}, {"type": "kbd.subscribe", "on": True, "focus": 1}])
def test_bad_fields_close(m):
    c, _, _, _, _ = pair()
    c.send(**m)
    assert c.expect_close()[0] == 4000
