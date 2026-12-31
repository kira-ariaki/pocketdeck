"""protocol §6 动作、§7 权限、§8 面板、§10 其他消息。"""
import json
import os
import shlex
import time
import uuid

import pytest

from conftest import DATA, DEDUP_SEC, ctl, events_since, login, mark, pair, ssh

HERE = os.path.dirname(os.path.abspath(__file__))
PANELS = os.path.join(HERE, "..", "..", "panels")
KEYCODES = json.load(open(os.path.join(HERE, "..", "..", "protocol", "keycodes.json")))


@pytest.fixture()
def dev():
    c, d, t, _, snap = pair()
    c.snap = snap
    yield c, d, t
    c.close()
    time.sleep(0.3)


def invoke(c, action, rid=None):
    rid = rid or "r_" + uuid.uuid4().hex[:12]
    c.send(type="action.invoke", request_id=rid, action=action)
    while True:
        m = c.recv_type("action.result")
        if m["request_id"] == rid:
            return m


def test_shortcut_expands_to_two_key_events(dev):
    c, d, _ = dev
    n = mark()
    r = invoke(c, {"type": "shortcut", "keys": ["cmd", "shift", "p"]})
    assert r["ok"] is True
    ev = events_since(n, d)
    assert [(e["kind"], e["code"], e["down"], e["mods"]) for e in ev] == [
        ("key", 35, True, ["cmd", "shift"]), ("key", 35, False, ["cmd", "shift"])], ev


@pytest.mark.parametrize("name,code", [("esc", 53), ("enter", 36), ("f12", 111), ("`", 50), ("\\", 42),
                                       ("forward_delete", 117), ("pagedown", 121), ("up", 126)])
def test_shortcut_keycodes(dev, name, code):
    c, d, _ = dev
    n = mark()
    assert invoke(c, {"type": "shortcut", "keys": [name]})["ok"]
    ev = events_since(n, d)
    assert [(e["code"], e["mods"]) for e in ev] == [(code, []), (code, [])]


def test_shortcut_unknown_key(dev):
    c, d, _ = dev
    n = mark()
    r = invoke(c, {"type": "shortcut", "keys": ["cmd", "hyper"]})
    assert r == {"type": "action.result", "request_id": r["request_id"], "ok": False, "error": "bad_action"}
    assert events_since(n, d) == []


@pytest.mark.parametrize("action", [
    {"type": "exec", "cmd": "touch /tmp/pwned"},
    {"type": "shell", "cmd": "id"},
    {"type": "system", "op": "reboot"},
    {"type": "launch"},
    {"type": "shortcut", "keys": "cmd+c"},
    {"type": "shortcut", "keys": []},
])
def test_bad_actions(dev, action):
    c, d, _ = dev
    n = mark()
    r = invoke(c, action)
    assert r["ok"] is False and r["error"] == "bad_action", r
    assert events_since(n, d) == []


def test_launch_activate_system(dev):
    c, d, _ = dev
    n = mark()
    assert invoke(c, {"type": "launch", "bundle_id": "com.apple.Terminal"})["ok"]
    assert invoke(c, {"type": "activate", "bundle_id": "com.apple.finder"})["ok"]
    assert invoke(c, {"type": "system", "op": "volume_up"})["ok"]
    assert invoke(c, {"type": "system", "op": "lock_screen"})["ok"]
    ev = events_since(n, d)
    assert [(e["kind"], e.get("bundle_id") or e.get("op")) for e in ev] == [
        ("launch", "com.apple.Terminal"), ("activate", "com.apple.finder"),
        ("system", "volume_up"), ("system", "lock_screen")], ev


def test_all_system_ops_accepted(dev):
    c, d, _ = dev
    ops = ["volume_up", "volume_down", "mute", "brightness_up", "brightness_down", "play_pause",
           "next_track", "prev_track", "mission_control", "app_expose", "show_desktop", "launchpad",
           "lock_screen"]
    n = mark()
    for op in ops:
        assert invoke(c, {"type": "system", "op": op})["ok"], op
    assert [e["op"] for e in events_since(n, d)] == ops


def test_dedup(dev):
    c, d, _ = dev
    n = mark()
    rid = "r_dedup_" + uuid.uuid4().hex[:8]
    r1 = invoke(c, {"type": "shortcut", "keys": ["cmd", "c"]}, rid=rid)
    r2 = invoke(c, {"type": "shortcut", "keys": ["cmd", "c"]}, rid=rid)
    assert r1["ok"] is True and "dedup" not in r1
    assert r2["ok"] is True and r2.get("dedup") is True
    assert len(events_since(n, d)) == 2
    # 失败结果同样去重并原样返回
    rid2 = "r_dedup_bad_" + uuid.uuid4().hex[:8]
    b1 = invoke(c, {"type": "shortcut", "keys": ["nope"]}, rid=rid2)
    b2 = invoke(c, {"type": "shortcut", "keys": ["cmd", "v"]}, rid=rid2)
    assert b1["ok"] is False and b2["ok"] is False and b2["error"] == "bad_action" and b2["dedup"] is True
    # 过了窗口就重新执行
    time.sleep(DEDUP_SEC + 1)
    n = mark()
    r3 = invoke(c, {"type": "shortcut", "keys": ["cmd", "c"]}, rid=rid)
    assert r3["ok"] is True and "dedup" not in r3
    assert len(events_since(n, d)) == 2


def test_dedup_is_per_device():
    a, da, _, _, _ = pair(name="A")
    b, db, _, _, _ = pair(name="B")
    try:
        n = mark()
        rid = "r_shared_" + uuid.uuid4().hex[:8]
        assert invoke(a, {"type": "system", "op": "mute"}, rid=rid)["ok"]
        r = invoke(b, {"type": "system", "op": "mute"}, rid=rid)
        assert r["ok"] and "dedup" not in r
        assert len(events_since(n)) == 2
    finally:
        a.close()
        b.close()


def test_scopes_enforced():
    c, d, t, _, _ = pair()
    c.close()
    # 改设备库收窄权限后重启 Host（文件格式见 protocol §4）
    ctl({"cmd": "quit"}, expect_ok=False)
    time.sleep(1.5)
    py = ("import json,sys;p=sys.argv[1];db=json.load(open(p));"
          "[x.__setitem__('scopes',['shortcut']) for x in db if x['device_id']==sys.argv[2]];"
          "json.dump(db,open(p,'w'))")
    ssh(f"/usr/bin/python3 -c {shlex.quote(py)} {DATA}/devices.json {d}")
    from conftest import start_host
    start_host(wipe=False)
    c, w, _ = login(d, t)
    try:
        assert w["scopes"] == ["shortcut"]
        n = mark()
        c.send(type="input.key", code=0, down=True, mods=[])
        e = c.recv_type("error")
        assert e["code"] == "forbidden" and e["ref_seq"] == c.seq
        c.send(type="input.pointer", ev="move", dx=1, dy=1)
        assert c.recv_type("error")["code"] == "forbidden"
        c.send(type="input.text", s="x")
        assert c.recv_type("error")["code"] == "forbidden"
        r = invoke(c, {"type": "launch", "bundle_id": "com.apple.Terminal"})
        assert r["ok"] is False and r["error"] == "forbidden"
        r = invoke(c, {"type": "system", "op": "mute"})
        assert r["ok"] is False and r["error"] == "forbidden"
        assert invoke(c, {"type": "shortcut", "keys": ["cmd", "c"]})["ok"]
        ev = events_since(n, d)
        assert [e["kind"] for e in ev] == ["key", "key"], ev
        assert ctl({"cmd": "status"})["lease"] is None
    finally:
        c.close()


# ---------- 面板 ----------

def load_builtin():
    out = {}
    for f in os.listdir(PANELS):
        if f.endswith(".json"):
            p = json.load(open(os.path.join(PANELS, f)))
            out[p["id"]] = p
    return out


def check_items(items):
    for it in items:
        assert set(it) >= {"id", "label", "icon", "action"}, it


def test_snapshot_shape(dev):
    c, d, _ = dev
    s = c.snap
    assert s["type"] == "panel.snapshot"
    for k in ("rev", "context", "strip", "deck", "apps"):
        assert k in s, k
    assert len(s["strip"]) <= 8
    check_items(s["strip"])
    deck = s["deck"]
    assert set(deck) >= {"id", "title", "cols", "rows", "items"}
    check_items(deck["items"])
    assert len(deck["items"]) <= deck["cols"] * deck["rows"]
    apps = s["apps"]
    assert isinstance(apps["favorites"], list) and isinstance(apps["running"], list)
    for a in apps["favorites"]:
        assert set(a) >= {"bundle_id", "name", "icon", "running", "active"}
        assert a["icon"] is None or a["icon"].startswith("data:image/png;base64,")
    for a in apps["running"]:
        assert set(a) >= {"bundle_id", "name", "icon", "pid", "active"}
    assert sum(1 for a in apps["running"] if a["active"]) <= 1
    favs = [a["bundle_id"] for a in apps["favorites"]]
    assert "com.apple.Terminal" in favs and "com.apple.finder" in favs


def test_context_switch_patch(dev):
    c, d, _ = dev
    builtin = load_builtin()
    rev0 = c.snap["rev"]
    ctl({"cmd": "context", "bundle_id": "com.apple.Terminal", "name": "终端"})
    p = patch_for(c, "com.apple.Terminal")
    assert p["base_rev"] >= rev0 and p["rev"] == p["base_rev"] + 1
    assert set(p["set"]) >= {"context", "strip", "deck"}
    assert p["set"]["context"]["bundle_id"] == "com.apple.Terminal"
    assert p["set"]["deck"]["id"] == "terminal"
    assert [i["id"] for i in p["set"]["strip"]] == [i["id"] for i in builtin["terminal"]["strip"]]
    assert [i["action"] for i in p["set"]["deck"]["items"]] == [i["action"] for i in builtin["terminal"]["deck"]["items"]]
    ctl({"cmd": "context", "bundle_id": "com.example.unknown", "name": "X"})
    p2 = patch_for(c, "com.example.unknown")
    assert p2["base_rev"] == p["rev"]
    assert p2["set"]["deck"]["id"] == "default"


def test_panel_resync(dev):
    c, d, _ = dev
    c.send(type="panel.resync")
    s = c.recv_type("panel.snapshot")
    assert s["rev"] >= c.snap["rev"]


def test_ref_action_uses_current_panel(dev):
    c, d, _ = dev
    ctl({"cmd": "context", "bundle_id": "com.apple.Terminal", "name": "终端"})
    c.recv_type("panel.patch")
    n = mark()
    assert invoke(c, {"type": "ref", "id": "ctrlc"})["ok"]
    ev = events_since(n, d)
    assert [(e["code"], e["mods"]) for e in ev] == [(8, ["ctrl"]), (8, ["ctrl"])]
    r = invoke(c, {"type": "ref", "id": "no-such-item"})
    assert r["ok"] is False and r["error"] == "unknown_ref"


def patch_for(c, bundle_id, timeout=5):
    """等到 context 为 bundle_id 的 patch（panels.reload 自己也会推一条，跳过它）。"""
    deadline = time.time() + timeout
    while True:
        p = c.recv_type("panel.patch", timeout=max(0.1, deadline - time.time()))
        if p["set"].get("context", {}).get("bundle_id") == bundle_id:
            return p


def put_user_panel(name, obj):
    body = obj if isinstance(obj, str) else json.dumps(obj, ensure_ascii=False)
    ssh(f"mkdir -p {DATA}/panels && cat > {DATA}/panels/{name} <<'PDEOF'\n{body}\nPDEOF")


def test_user_panels_validation_and_override(dev):
    c, d, _ = dev
    good = {"id": "terminal", "title": "我的终端", "match": {"bundle_ids": ["com.apple.Terminal"]},
            "strip": [{"id": "x", "label": "X", "icon": None, "action": {"type": "shortcut", "keys": ["ctrl", "x"]}}],
            "deck": {"cols": 1, "rows": 1, "items": [
                {"id": "y", "label": "Y", "icon": None, "action": {"type": "system", "op": "mute"}}]}}
    bad_cases = {
        "bad_exec.json": dict(good, id="b1", strip=[{"id": "e", "label": "E", "icon": None,
                                                     "action": {"type": "exec", "cmd": "id"}}]),
        "bad_grid.json": dict(good, id="b2", deck={"cols": 5, "rows": 1, "items": []}),
        "bad_overflow.json": dict(good, id="b3", deck={"cols": 1, "rows": 1, "items": good["deck"]["items"] * 2}),
        "bad_dupid.json": dict(good, id="b4", strip=good["strip"] * 2),
        "bad_key.json": dict(good, id="b5", strip=[{"id": "k", "label": "K", "icon": None,
                                                    "action": {"type": "shortcut", "keys": ["cmd", "hyper"]}}]),
        "bad_op.json": dict(good, id="b6", deck={"cols": 1, "rows": 1, "items": [
            {"id": "o", "label": "O", "icon": None, "action": {"type": "system", "op": "shutdown"}}]}),
        "bad_ref.json": dict(good, id="b7", strip=[{"id": "r", "label": "R", "icon": None,
                                                    "action": {"type": "ref", "id": "x"}}]),
        "bad_strip9.json": dict(good, id="b8", strip=[dict(good["strip"][0], id=f"s{i}") for i in range(9)]),
        "bad_json.json": "{not json",
        "bad_missing.json": {"id": "b9", "title": "缺字段"},
    }
    ssh(f"rm -rf {DATA}/panels")
    put_user_panel("my_terminal.json", good)
    for name, obj in bad_cases.items():
        put_user_panel(name, obj)
    r = ctl({"cmd": "panels.reload"})
    rej_text = json.dumps(r["rejected"], ensure_ascii=False)
    for name in bad_cases:
        assert name in rej_text, (name, r["rejected"])
    assert "my_terminal.json" not in rej_text
    assert "terminal" in r["loaded"] and "default" in r["loaded"]
    for i in range(1, 10):
        assert f"b{i}" not in r["loaded"]
    ctl({"cmd": "context", "bundle_id": "com.example.reset", "name": "R"})
    patch_for(c, "com.example.reset")
    ctl({"cmd": "context", "bundle_id": "com.apple.Terminal", "name": "终端"})
    p = patch_for(c, "com.apple.Terminal")
    assert p["set"]["deck"]["title"] == "我的终端"
    assert [i["id"] for i in p["set"]["strip"]] == ["x"]
    # 用户的 default 不合法时退回内置 default
    put_user_panel("bad_default.json", dict(good, id="default", deck={"cols": 9, "rows": 9, "items": []}))
    r = ctl({"cmd": "panels.reload"})
    assert "default" in r["loaded"]
    ctl({"cmd": "context", "bundle_id": "com.example.none", "name": "N"})
    p = patch_for(c, "com.example.none")
    assert p["set"]["deck"]["id"] == "default"
    assert [i["id"] for i in p["set"]["deck"]["items"]] == [i["id"] for i in load_builtin()["default"]["deck"]["items"]]
    ssh(f"rm -rf {DATA}/panels")
    ctl({"cmd": "panels.reload"})


def test_builtin_panels_valid_against_keycodes():
    names = set(KEYCODES["keys"]) | set(KEYCODES["modifiers"])
    ops = {"volume_up", "volume_down", "mute", "brightness_up", "brightness_down", "play_pause", "next_track",
           "prev_track", "mission_control", "app_expose", "show_desktop", "launchpad", "lock_screen"}
    b = load_builtin()
    assert "default" in b
    for pid, p in b.items():
        items = p["strip"] + p["deck"]["items"]
        assert len(p["strip"]) <= 8
        assert 1 <= p["deck"]["cols"] <= 4 and 1 <= p["deck"]["rows"] <= 4
        assert len(p["deck"]["items"]) <= p["deck"]["cols"] * p["deck"]["rows"]
        assert len({i["id"] for i in items}) == len(items), pid
        for i in items:
            a = i["action"]
            assert a["type"] in {"shortcut", "launch", "activate", "system"}
            if a["type"] == "shortcut":
                assert a["keys"] and all(k in names for k in a["keys"]), (pid, i)
            if a["type"] == "system":
                assert a["op"] in ops


# ---------- 其他 ----------

def test_ping_pong(dev):
    c, d, _ = dev
    c.send(type="ping", ts=123456)
    m = c.recv_type("pong")
    assert m["ts"] == 123456 and isinstance(m["host_ts"], (int, float))
    assert abs(m["host_ts"] - time.time() * 1000) < 60_000


def test_sys_subscribe(dev):
    c, d, _ = dev
    c.send(type="sys.subscribe", on=True)
    got = []
    end = time.time() + 6.5
    while time.time() < end:
        try:
            got.append(c.recv_type("sys", timeout=max(0.1, end - time.time())))
        except TimeoutError:
            break
    # 订阅时立即一条 + 6.5 秒内每 2 秒一条：3–5 条
    assert 3 <= len(got) <= 5, len(got)
    for m in got:
        assert m["cpu"] is None or 0 <= m["cpu"] <= 1
        assert m["mem_total"] is None or m["mem_total"] > 1e9
        assert m["mem_used"] is None or 0 < m["mem_used"] <= m["mem_total"]
        assert m["temp"] is None or -20 < m["temp"] < 130
        assert "battery" in m
    c.send(type="sys.subscribe", on=False)
    c.drain(0.5)
    with pytest.raises(TimeoutError):
        c.recv_type("sys", timeout=3)


def test_lan_off_drops_lan_connections(dev):
    import socket as _s
    from conftest import CERT_PORT, HOST, PORT, Client, hello
    c, d, t = dev
    c.send(type="input.key", code=56, down=True, mods=[])
    time.sleep(0.3)
    n = mark()
    try:
        ctl({"cmd": "lan", "on": False})
        code, msgs = c.expect_close(timeout=5)
        assert any(m.get("type") == "host.status" and m["lan"] is False for m in msgs), msgs
        assert code == 1001
        ev = events_since(n, d, settle=0.6)
        assert [(e["kind"], e["code"], e["release"]) for e in ev] == [("key", 56, True)]
        assert ctl({"cmd": "status"})["lan"] is False
        time.sleep(0.5)
        for port in (PORT, CERT_PORT):
            with pytest.raises(OSError):
                _s.create_connection((HOST, port), timeout=2).close()
    finally:
        ctl({"cmd": "lan", "on": True})
    time.sleep(1.0)
    c2, w, _ = login(d, t)
    assert w["host"]["lan"] is True
    c2.close()
