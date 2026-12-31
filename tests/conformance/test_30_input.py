"""protocol §5 输入、租约、释放；§11.1 事件记录、§11.2 keystate。"""
import time

import pytest

from conftest import IDLE_SEC, LEASE_IDLE_SEC, Client, ctl, events_since, hello, login, mark, pair


@pytest.fixture()
def dev():
    c, d, t, _, _ = pair()
    yield c, d, t
    c.close()
    time.sleep(0.3)


def kinds(ev):
    return [e["kind"] for e in ev]


def test_move_recorded_raw(dev):
    c, d, _ = dev
    n = mark()
    for dx, dy in [(3.5, -1.0), (10, 0), (-2.25, 4)]:
        c.send(type="input.pointer", ev="move", dx=dx, dy=dy)
    ev = events_since(n, d)
    mv = [e for e in ev if e["kind"] == "move"]
    assert mv, ev
    # 允许合并移动，但总位移必须守恒，且没有拖动标志
    assert abs(sum(e["dx"] for e in mv) - 11.25) < 1e-6
    assert abs(sum(e["dy"] for e in mv) - 3.0) < 1e-6
    assert all(e["drag"] is None for e in mv)
    for e in ev:
        assert e["device"] == d and isinstance(e["n"], int) and isinstance(e["t"], (int, float))


def test_click_and_double_click_state(dev):
    c, d, _ = dev
    n = mark()
    for _ in range(2):
        c.send(type="input.pointer", ev="button", button="left", down=True, fresh=False)
        c.send(type="input.pointer", ev="button", button="left", down=False, fresh=False)
    ev = [e for e in events_since(n, d) if e["kind"] == "button"]
    assert [(e["down"], e["clicks"]) for e in ev] == [(True, 1), (False, 1), (True, 2), (False, 2)], ev


def test_fresh_breaks_double_click(dev):
    c, d, _ = dev
    n = mark()
    c.send(type="input.pointer", ev="button", button="left", down=True, fresh=False)
    c.send(type="input.pointer", ev="button", button="left", down=False, fresh=False)
    c.send(type="input.pointer", ev="button", button="left", down=True, fresh=True)
    c.send(type="input.pointer", ev="button", button="left", down=False, fresh=True)
    ev = [e for e in events_since(n, d) if e["kind"] == "button"]
    assert [e["clicks"] for e in ev] == [1, 1, 1, 1], ev


def test_click_count_resets_after_timeout(dev):
    c, d, _ = dev
    n = mark()
    c.send(type="input.pointer", ev="button", button="left", down=True)
    c.send(type="input.pointer", ev="button", button="left", down=False)
    time.sleep(0.6)
    c.send(type="input.pointer", ev="button", button="left", down=True)
    c.send(type="input.pointer", ev="button", button="left", down=False)
    ev = [e for e in events_since(n, d) if e["kind"] == "button"]
    assert [e["clicks"] for e in ev] == [1, 1, 1, 1], ev


def test_drag_flag(dev):
    c, d, _ = dev
    n = mark()
    c.send(type="input.pointer", ev="button", button="left", down=True, fresh=True)
    c.send(type="input.pointer", ev="move", dx=5, dy=5)
    c.send(type="input.pointer", ev="button", button="left", down=False)
    c.send(type="input.pointer", ev="move", dx=1, dy=1)
    ev = events_since(n, d)
    assert kinds(ev) == ["button", "move", "button", "move"], ev
    assert ev[1]["drag"] == "left" and ev[3]["drag"] is None


def test_scroll_and_gesture_order_preserved(dev):
    c, d, _ = dev
    n = mark()
    seq = [("scroll", dict(dx=0, dy=10, phase="b")), ("scroll", dict(dx=0, dy=12, phase="c")),
           ("scroll", dict(dx=0, dy=0, phase="e")), ("scroll", dict(dx=0, dy=8, phase="mb")),
           ("scroll", dict(dx=0, dy=4, phase="mc")), ("scroll", dict(dx=0, dy=0, phase="me")),
           ("scroll", dict(dx=1, dy=-3, phase=None)),
           ("gesture", dict(g="mag", phase="b", v=0.0)), ("gesture", dict(g="mag", phase="c", v=0.04)),
           ("gesture", dict(g="mag", phase="e", v=0.0)), ("gesture", dict(g="smart", phase="b"))]
    for ev_, kw in seq:
        c.send(type="input.pointer", ev=ev_, **kw)
    ev = events_since(n, d)
    got = [(e["kind"], e.get("phase"), e.get("dy"), e.get("g")) for e in ev]
    want = [(k, kw.get("phase"), kw.get("dy"), kw.get("g")) for k, kw in seq]
    assert got == want, got
    assert ev[-1]["v"] is None


def test_keys_and_mods_sorted(dev):
    c, d, _ = dev
    n = mark()
    c.send(type="input.key", code=0, down=True, mods=["shift", "cmd"], rep=False)
    c.send(type="input.key", code=0, down=True, mods=["shift", "cmd"], rep=True)
    c.send(type="input.key", code=0, down=False, mods=["shift", "cmd"], rep=False)
    ev = events_since(n, d)
    assert [(e["kind"], e["code"], e["down"], e["mods"], e["rep"]) for e in ev] == [
        ("key", 0, True, ["cmd", "shift"], False), ("key", 0, True, ["cmd", "shift"], True),
        ("key", 0, False, ["cmd", "shift"], False)], ev


def test_text_unicode(dev):
    c, d, _ = dev
    n = mark()
    s = "你好 world\n😀\t末"
    c.send(type="input.text", s=s)
    ev = events_since(n, d)
    assert [e for e in ev if e["kind"] == "text"][0]["s"] == s


def test_text_too_long(dev):
    c, d, _ = dev
    n = mark()
    c.send(type="input.text", s="a" * 2001)
    m = c.recv_type("error")
    assert m["code"] == "too_long" and m.get("ref_seq") == c.seq
    assert [e for e in events_since(n, d) if e["kind"] == "text"] == []
    # 正好 2000 字符可以
    c.send(type="input.text", s="b" * 2000)
    assert len([e for e in events_since(n, d) if e["kind"] == "text"]) == 1


def test_keystate_tracks_and_release_all(dev):
    c, d, _ = dev
    c.send(type="input.key", code=56, down=True, mods=[], rep=False)
    c.send(type="input.key", code=0, down=True, mods=["shift"], rep=False)
    c.send(type="input.pointer", ev="button", button="left", down=True)
    c.send(type="input.pointer", ev="scroll", dx=0, dy=5, phase="b")
    c.send(type="input.pointer", ev="gesture", g="rot", phase="b", v=0.1)
    time.sleep(0.4)
    ks = ctl({"cmd": "keystate"})["devices"][d]
    assert ks["keys"] == [0, 56]
    assert ks["buttons"] == ["left"]
    assert ks["scroll"] == "finger"
    assert ks["gestures"] == ["rot"]
    n = mark()
    c.send(type="input.release_all")
    ev = events_since(n, d)
    assert all(e.get("release") is True for e in ev), ev
    keyrel = sorted(e["code"] for e in ev if e["kind"] == "key")
    assert keyrel == [0, 56]
    assert all(e["down"] is False and e["mods"] == [] for e in ev if e["kind"] == "key")
    assert [(e["button"], e["down"]) for e in ev if e["kind"] == "button"] == [("left", False)]
    assert [e["phase"] for e in ev if e["kind"] == "scroll"] == ["e"]
    assert [(e["g"], e["phase"]) for e in ev if e["kind"] == "gesture"] == [("rot", "e")]
    assert d not in ctl({"cmd": "keystate"})["devices"]
    # 再释放一次不产生任何事件
    n2 = mark()
    c.send(type="input.release_all")
    assert events_since(n2, d) == []


def test_momentum_release_phase(dev):
    c, d, _ = dev
    c.send(type="input.pointer", ev="scroll", dx=0, dy=5, phase="mb")
    time.sleep(0.3)
    assert ctl({"cmd": "keystate"})["devices"][d]["scroll"] == "momentum"
    n = mark()
    c.send(type="input.release_all")
    ev = events_since(n, d)
    assert [(e["kind"], e["phase"]) for e in ev] == [("scroll", "me")]


def test_completed_phases_need_no_release(dev):
    c, d, _ = dev
    c.send(type="input.key", code=0, down=True, mods=[])
    c.send(type="input.key", code=0, down=False, mods=[])
    c.send(type="input.pointer", ev="scroll", dx=0, dy=5, phase="b")
    c.send(type="input.pointer", ev="scroll", dx=0, dy=0, phase="e")
    time.sleep(0.3)
    assert d not in ctl({"cmd": "keystate"})["devices"]
    n = mark()
    c.send(type="input.release_all")
    assert events_since(n, d) == []


@pytest.mark.parametrize("how", ["close", "abort"])
def test_release_on_disconnect(how):
    c, d, _, _, _ = pair()
    c.send(type="input.key", code=55, down=True, mods=[])
    c.send(type="input.pointer", ev="button", button="right", down=True)
    time.sleep(0.4)
    n = mark()
    c.close() if how == "close" else c.abort()
    deadline = time.time() + 8
    ev = []
    while time.time() < deadline:
        ev = events_since(n, d, settle=0.3)
        if len(ev) >= 2:
            break
    assert sorted((e["kind"], e.get("code"), e.get("button")) for e in ev) == [
        ("button", None, "right"), ("key", 55, None)], ev
    assert all(e["release"] for e in ev)
    assert d not in ctl({"cmd": "keystate"})["devices"]


def test_release_on_revoke():
    c, d, _, _, _ = pair()
    c.send(type="input.key", code=59, down=True, mods=[])
    time.sleep(0.3)
    n = mark()
    ctl({"cmd": "revoke", "device_id": d})
    ev = events_since(n, d, settle=0.8)
    assert [(e["kind"], e["code"], e["down"], e["release"]) for e in ev] == [("key", 59, False, True)]


def test_lease_exclusive_and_handover():
    a, da, ta, _, _ = pair(name="A")
    b, db, tb, _, _ = pair(name="B")
    try:
        a.drain(0.3)
        b.drain(0.3)
        n = mark()
        a.send(type="input.pointer", ev="move", dx=1, dy=1)
        la = a.recv_type("lease")
        lb = b.recv_type("lease")
        assert la == {"type": "lease", "held": True, "by_other": False}
        assert lb == {"type": "lease", "held": False, "by_other": True}
        assert ctl({"cmd": "status"})["lease"] == da
        b.send(type="input.pointer", ev="move", dx=50, dy=50)
        err = b.recv_type("error")
        assert err["code"] == "lease_held" and err["ref_seq"] == b.seq
        # 键盘与文字不受租约限制
        b.send(type="input.text", s="ok")
        ev = events_since(n)
        assert [e["kind"] for e in ev if e["device"] == db] == ["text"]
        assert [e["kind"] for e in ev if e["device"] == da] == ["move"]
        # 显式释放后 B 可以拿到
        a.send(type="lease.release")
        assert a.recv_type("lease") == {"type": "lease", "held": False, "by_other": False}
        assert b.recv_type("lease") == {"type": "lease", "held": False, "by_other": False}
        n = mark()
        b.send(type="input.pointer", ev="move", dx=2, dy=2)
        assert b.recv_type("lease")["held"] is True
        assert a.recv_type("lease")["by_other"] is True
        assert [e["device"] for e in events_since(n) if e["kind"] == "move"] == [db]
    finally:
        a.close()
        b.close()
        time.sleep(0.5)


def test_lease_released_on_disconnect_and_idle():
    a, da, _, _, _ = pair(name="A")
    b, db, _, _, _ = pair(name="B")
    try:
        a.send(type="input.pointer", ev="move", dx=1, dy=1)
        b.recv_type("lease")
        a.abort()
        m = b.recv_type("lease", timeout=8)
        assert m == {"type": "lease", "held": False, "by_other": False}
        # 空闲释放
        b.send(type="input.pointer", ev="move", dx=1, dy=1)
        assert b.recv_type("lease")["held"] is True
        t0 = time.time()
        m = b.recv_type("lease", timeout=LEASE_IDLE_SEC + 4)
        assert m["held"] is False
        assert LEASE_IDLE_SEC - 0.5 <= time.time() - t0 <= LEASE_IDLE_SEC + 2.5
        # 按住鼠标键时不因空闲释放
        b.send(type="input.pointer", ev="button", button="left", down=True)
        assert b.recv_type("lease")["held"] is True
        with pytest.raises(TimeoutError):
            b.recv_type("lease", timeout=LEASE_IDLE_SEC + 1.5)
        b.send(type="input.pointer", ev="button", button="left", down=False)
    finally:
        b.close()
        time.sleep(0.5)


def test_message_rate_limit(dev):
    c, d, _ = dev
    n = mark()
    for i in range(900):
        c.send(type="input.pointer", ev="scroll", dx=0, dy=1, phase=None)
    msgs = c.drain(1.5)
    errs = [m for m in msgs if m.get("type") == "error" and m["code"] == "rate_limited"]
    assert len(errs) == 1, [m.get("code") for m in msgs if m.get("type") == "error"]
    ev = [e for e in events_since(n, d, settle=0.5) if e["kind"] == "scroll"]
    assert 550 <= len(ev) <= 650, len(ev)
    # 下一秒恢复
    time.sleep(1.1)
    n = mark()
    c.send(type="input.pointer", ev="scroll", dx=0, dy=1, phase=None)
    assert len(events_since(n, d)) == 1


def test_input_before_auth_rejected():
    c = Client()
    c.send(type="input.key", code=0, down=True, mods=[])
    code, _ = c.expect_close()
    assert code == 4000


def test_rate_limit_is_sliding_window(dev):
    """持续超速 2.5 秒：被接受的消息在任意 1000 ms 内都不超过 600 条（按墙钟对齐的固定窗口会在秒边界两侧各放 600 条）。"""
    c, d, _ = dev
    n = mark()
    t_end = time.time() + 2.5
    while time.time() < t_end:
        for _ in range(150):
            c.send(type="input.text", s="r")
        time.sleep(0.05)
    c.drain(1.0)
    ev = sorted(e["t"] for e in events_since(n, d, settle=0.8) if e["kind"] == "text")
    assert len(ev) >= 1200, len(ev)  # 2.5 秒里至少放行两整窗
    j = 0
    worst = 0
    for i in range(len(ev)):
        while ev[i] - ev[j] >= 990:
            j += 1
        worst = max(worst, i - j + 1)
    assert worst <= 600, worst
    time.sleep(1.1)


def test_silent_peer_released():
    """手机切后台或离开 WiFi：连接还在但什么都不发。IDLE_SEC 秒后 Host 按断开处理并补发释放。"""
    c, d, _, _, _ = pair()
    c.send(type="input.key", code=0, down=True, mods=[])
    c.send(type="input.pointer", ev="button", button="left", down=True)
    time.sleep(0.4)
    n = mark()
    c.go_silent()
    t0 = time.time()
    rel = []
    while time.time() - t0 < IDLE_SEC + 6 and len(rel) < 2:
        rel = [e for e in events_since(n, d, settle=0.5) if e.get("release")]
    dt = time.time() - t0
    assert sorted((e["kind"], e.get("code"), e.get("button")) for e in rel) == [("button", None, "left"), ("key", 0, None)], rel
    assert IDLE_SEC - 0.5 <= dt <= IDLE_SEC + 3, dt
    assert ctl({"cmd": "status"})["lease"] is None
    c.abort()


def test_active_peer_with_pings_not_dropped():
    """只发 ping、没有输入的连接不能被当成静默断线。"""
    c, d, _, _, _ = pair()
    time.sleep(IDLE_SEC + 2)
    c.send(type="ping", ts=1)
    assert c.recv_type("pong")["ts"] == 1
    c.close()
