#!/usr/bin/env python3
"""第 4 步自测：动作（shortcut/launch/activate/system/ref）、去重、权限、面板快照/增量/resync、上下文、
面板校验与用户覆盖、panels.reload、系统读数。record 模式，不真正执行动作。"""
import asyncio, json, sys, time, subprocess
from pdlib import *


def events_since(n):
    rc, r = ctl({"cmd": "events", "since": n})
    return r["events"], r["next"]


def strip(e):
    return {k: v for k, v in e.items() if k not in ("n", "t")}


async def invoke(ws, seq, action, rid=None):
    rid = rid or f"r_{seq}_{time.time_ns()}"
    await ws.send(json.dumps({"type": "action.invoke", "seq": seq, "ts": 0, "request_id": rid, "action": action}))
    m, _ = await recv_until(ws, "action.result")
    return m, rid


def put_user_panel(name, obj):
    payload = json.dumps(obj, ensure_ascii=False).replace("'", "'\\''")
    subprocess.run(["ssh", SSH, f"mkdir -p {DATA_DIR}/panels && printf '%s' '{payload}' > {DATA_DIR}/panels/{name}"], check=True)


def item(i, action, label="x"):
    return {"id": i, "label": label, "icon": None, "action": action}


async def patch_for(ws, bundle_id, timeout=5):
    """等到上下文是 bundle_id 的那条 patch。Mac 上真的切了应用也会推 patch，跳过那些。"""
    end = time.monotonic() + timeout
    while True:
        p, _ = await recv_until(ws, "panel.patch", timeout=end - time.monotonic())
        if p["set"].get("context", {}).get("bundle_id") == bundle_id:
            return p


async def main_async(R):
    ws, dev, tok, seen = await pair_new_device("panel-test")
    snap = [m for m in seen if m["type"] == "panel.snapshot"]
    if not snap:
        snap = [(await recv_until(ws, "panel.snapshot"))[0]]
    s = snap[0]
    R.check(set(s) == {"type", "rev", "context", "strip", "deck", "apps"} and isinstance(s["rev"], int), "snapshot 顶层字段", list(s))
    R.check(set(s["apps"]) == {"favorites", "running"} and isinstance(s["apps"]["running"], list), "apps 结构")
    favs = s["apps"]["favorites"]
    R.check(any(f["bundle_id"] == "com.apple.finder" for f in favs) and all(set(f) == {"bundle_id", "name", "icon", "running", "active"} for f in favs),
            "favorites 字段（Finder 在）", favs[:1])
    run = s["apps"]["running"]
    installed_vscode = subprocess.run(["ssh", SSH, "mdfind 'kMDItemCFBundleIdentifier == com.microsoft.VSCode' | head -1"],
                                      capture_output=True, text=True).stdout.strip()
    R.check(bool(installed_vscode) == any(f["bundle_id"] == "com.microsoft.VSCode" for f in favs),
            "favorites 去掉本机没装的（以 VSCode 为例）", installed_vscode)
    R.check(run and all(set(r) == {"bundle_id", "name", "icon", "pid", "active"} for r in run), "running 字段", run[:1])
    icons = [f["icon"] for f in favs + run if f["icon"]]
    import base64, struct
    ok_icon = False
    if icons:
        png = base64.b64decode(icons[0].split(",", 1)[1])
        w, h = struct.unpack(">II", png[16:24])
        ok_icon = icons[0].startswith("data:image/png;base64,") and (w, h) == (96, 96)
    R.check(ok_icon, "图标是 96×96 PNG data URL")
    finder = [f for f in favs if f["bundle_id"] == "com.apple.finder"][0]
    finder_run = [r for r in run if r["bundle_id"] == "com.apple.finder"]
    R.check(not finder_run or finder_run[0]["icon"] == finder["icon"], "同一 bundle 图标一致（缓存）")
    rev = s["rev"]

    # 上下文切换 → patch
    rc, r = ctl({"cmd": "context", "bundle_id": "com.apple.Terminal", "name": "终端"})
    p, _ = await recv_until(ws, "panel.patch")
    R.check(p["base_rev"] == rev and p["rev"] == rev + 1 and set(p["set"]) == {"context", "strip", "deck"}
            and p["set"]["deck"]["id"] == "terminal" and p["set"]["context"] == {"bundle_id": "com.apple.Terminal", "name": "终端"},
            "context → patch(context,strip,deck)，rev 递增", p)
    R.check(p["set"]["deck"]["cols"] == 3 and p["set"]["deck"]["title"] and len(p["set"]["strip"]) == 5, "terminal 面板内容")
    rev = p["rev"]
    rc, r = ctl({"cmd": "context", "bundle_id": "com.example.unknown", "name": "未知"})
    p, _ = await recv_until(ws, "panel.patch")
    R.check(p["set"]["deck"]["id"] == "default", "没有匹配 → default")
    rev = p["rev"]
    rc, r = ctl({"cmd": "context", "bundle_id": "com.google.Chrome", "name": "Chrome"})
    p, _ = await recv_until(ws, "panel.patch")
    R.check(p["set"]["deck"]["id"] == "browser", "Chrome → browser")
    rev = p["rev"]

    # resync
    await ws.send(json.dumps({"type": "panel.resync"}))
    s2, _ = await recv_until(ws, "panel.snapshot")
    R.check(s2["rev"] == rev and s2["deck"]["id"] == "browser", "panel.resync → 完整快照", s2["rev"])

    _, base = events_since(0)
    # shortcut
    m, rid = await invoke(ws, 1, {"type": "shortcut", "keys": ["cmd", "shift", "p"]})
    R.check(m == {"type": "action.result", "request_id": rid, "ok": True}, "shortcut ok", m)
    # 去重
    m2, _ = await invoke(ws, 2, {"type": "shortcut", "keys": ["cmd", "shift", "p"]}, rid=rid)
    R.check(m2 == {"type": "action.result", "request_id": rid, "ok": True, "dedup": True}, "重复 request_id → dedup:true", m2)
    # 未知键名、错误类型、命令执行
    m, _ = await invoke(ws, 3, {"type": "shortcut", "keys": ["cmd", "nokey"]})
    R.check(m["ok"] is False and m["error"] == "bad_action", "未知键名 → bad_action", m)
    m, _ = await invoke(ws, 4, {"type": "exec", "cmd": "rm -rf /"})
    R.check(m["ok"] is False and m["error"] == "bad_action", "命令执行类 → bad_action", m)
    m, _ = await invoke(ws, 5, {"type": "system", "op": "reboot"})
    R.check(m["ok"] is False and m["error"] == "bad_action", "未知 system.op → bad_action", m)
    # launch / activate / system
    m, _ = await invoke(ws, 6, {"type": "launch", "bundle_id": "com.apple.Terminal"})
    R.check(m["ok"] is True, "launch ok（record 不执行）", m)
    m, _ = await invoke(ws, 7, {"type": "activate", "pid": 123})
    R.check(m["ok"] is True, "activate pid ok", m)
    m, _ = await invoke(ws, 8, {"type": "system", "op": "volume_up"})
    R.check(m["ok"] is True, "system ok", m)
    # ref
    m, _ = await invoke(ws, 9, {"type": "ref", "id": "nope"})
    R.check(m["ok"] is False and m["error"] == "unknown_ref", "ref 找不到 → unknown_ref", m)
    ref_id = s2["deck"]["items"][0]["id"]
    ref_action = s2["deck"]["items"][0]["action"]
    m, _ = await invoke(ws, 10, {"type": "ref", "id": ref_id})
    R.check(m["ok"] is True, f"ref {ref_id} ok", m)
    await asyncio.sleep(0.3)
    evs, nxt = events_since(base)
    got = [strip(e) for e in evs]
    want = [
        {"device": dev, "kind": "key", "code": 35, "down": True, "mods": ["cmd", "shift"], "rep": False},
        {"device": dev, "kind": "key", "code": 35, "down": False, "mods": ["cmd", "shift"], "rep": False},
        {"device": dev, "kind": "launch", "bundle_id": "com.apple.Terminal"},
        {"device": dev, "kind": "activate", "pid": 123},
        {"device": dev, "kind": "system", "op": "volume_up"},
    ]
    R.check(got[:5] == want, "动作事件记录（shortcut 两条 key、去重/失败不记）", got)
    R.check(len(got) == 7 and got[5]["kind"] == "key" and got[5]["down"] is True, f"ref 展开为被引用动作（{ref_action}）", got[5:])

    # 字段类型错：request_id 缺失 → 4000（放到最后单独连接）
    # sys
    await ws.send(json.dumps({"type": "sys.subscribe", "on": True}))
    sm, _ = await recv_until(ws, "sys")
    R.check(set(sm) == {"type", "cpu", "mem_used", "mem_total", "battery", "temp", "ts"} and sm["temp"] is None
            and (sm["cpu"] is None or 0 <= sm["cpu"] <= 1) and sm["mem_total"] > 1e9 and 0 < sm["mem_used"] < sm["mem_total"],
            "sys 字段与取值", sm)
    R.check(sm["battery"] is None or (0 <= sm["battery"]["pct"] <= 100 and isinstance(sm["battery"]["charging"], bool)), "battery 字段", sm["battery"])
    # 订阅时立刻回一次，下一次跟着 Host 的 2 秒定时器走，这段间隔是 0 到 2 秒；量定时器连着推的两次
    await recv_until(ws, "sys", timeout=4)
    t0 = time.monotonic()
    sm2, _ = await recv_until(ws, "sys", timeout=4)
    dt = time.monotonic() - t0
    R.check(1.0 < dt < 3.0 and isinstance(sm2["cpu"], float), "每 2 秒推一次，cpu 有差值", (dt, sm2["cpu"]))
    await ws.send(json.dumps({"type": "sys.subscribe", "on": False}))
    await asyncio.sleep(0.2)
    try:
        while True:
            x = await recv_json(ws, 3)
            if x["type"] == "sys":
                R.check(False, "sys.subscribe off 后停止")
                break
    except asyncio.TimeoutError:
        R.check(True, "sys.subscribe off 后停止")

    # 用户面板：覆盖内置 terminal、坏面板被拒、坏 default 退回内置
    good = {"id": "terminal", "title": "我的终端", "match": {"bundle_ids": ["com.apple.Terminal"]},
            "strip": [item("u1", {"type": "shortcut", "keys": ["ctrl", "c"]})],
            "deck": {"cols": 1, "rows": 1, "items": [item("u2", {"type": "system", "op": "mute"})]}}
    put_user_panel("terminal.json", good)
    bads = {
        "too_many_strip.json": dict(good, id="b1", strip=[item(f"s{i}", {"type": "shortcut", "keys": ["a"]}) for i in range(9)]),
        "grid_small.json": dict(good, id="b2", deck={"cols": 1, "rows": 1, "items": [item("a", {"type": "shortcut", "keys": ["a"]}), item("b", {"type": "shortcut", "keys": ["b"]})]}),
        "cols5.json": dict(good, id="b3", deck={"cols": 5, "rows": 1, "items": []}),
        "ref.json": dict(good, id="b4", strip=[item("r", {"type": "ref", "id": "u2"})]),
        "badkey.json": dict(good, id="b5", strip=[item("k", {"type": "shortcut", "keys": ["cmd", "hyper"]})]),
        "badop.json": dict(good, id="b6", strip=[item("k", {"type": "system", "op": "shutdown"})]),
        "dupid.json": dict(good, id="b7", strip=[item("u2", {"type": "shortcut", "keys": ["a"]})]),
        "exec.json": dict(good, id="b8", strip=[item("k", {"type": "exec", "cmd": "ls"})]),
        "noicon.json": dict(good, id="b9", strip=[{"id": "k", "label": "k", "action": {"type": "shortcut", "keys": ["a"]}}]),
        "default.json": dict(good, id="default", deck={"cols": 0, "rows": 1, "items": []}),
    }
    for n, o in bads.items():
        put_user_panel(n, o)
    put_user_panel("notjson.json", "{")
    rc, r = ctl({"cmd": "panels.reload"})
    rej = {x["file"].split("/")[-1]: x["reason"] for x in r["rejected"]}
    R.check(rc == 0 and sorted(r["loaded"]) == ["browser", "code", "default", "finder", "terminal"], "panels.reload loaded", r["loaded"])
    R.check(set(bads) | {"notjson.json"} == set(rej), "坏面板全部被拒并给原因", rej)
    p, _ = await recv_until(ws, "panel.patch")  # reload 会按当前上下文重推
    rc, r = ctl({"cmd": "context", "bundle_id": "com.apple.Terminal", "name": "终端"})
    p = await patch_for(ws, "com.apple.Terminal")
    R.check(p["set"]["deck"]["title"] == "我的终端" and p["set"]["strip"][0]["id"] == "u1", "用户面板同 id 覆盖内置", p["set"]["deck"])
    rc, r = ctl({"cmd": "context", "bundle_id": "x.y", "name": "x"})
    p = await patch_for(ws, "x.y")
    R.check(p["set"]["deck"]["id"] == "default" and len(p["set"]["deck"]["items"]) == 9, "坏的用户 default → 内置 default")
    # ref 指向当前面板条目
    rc, r = ctl({"cmd": "context", "bundle_id": "com.apple.Terminal", "name": "终端"})
    await patch_for(ws, "com.apple.Terminal")
    _, n0 = events_since(10**9)
    m, _ = await invoke(ws, 20, {"type": "ref", "id": "u2"})
    await asyncio.sleep(0.2)
    evs, _ = events_since(n0)
    R.check(m["ok"] and [strip(e) for e in evs] == [{"device": dev, "kind": "system", "op": "mute"}], "ref 用当前面板", evs)
    subprocess.run(["ssh", SSH, f"rm -rf {DATA_DIR}/panels"], check=True)
    ctl({"cmd": "panels.reload"})

    # 字段错 → 4000
    await ws.send(json.dumps({"type": "action.invoke", "seq": 30, "ts": 0, "action": {"type": "system", "op": "mute"}}))
    code, msgs = await expect_close(ws)
    R.check(code == 4000, "action.invoke 缺 request_id → 4000", (code, msgs[-1:]))

    # 去重是按设备的：另一台设备同 request_id 照常执行
    ws1, _ = await auth(dev, tok)
    ws2, dev2, tok2, _ = await pair_new_device("other")
    m1, rid = await invoke(ws1, 1, {"type": "system", "op": "mute"}, rid="same-rid")
    m2, _ = await invoke(ws2, 1, {"type": "system", "op": "mute"}, rid="same-rid")
    R.check("dedup" not in m1 and "dedup" not in m2, "request_id 去重按设备")
    await ws1.close(); await ws2.close()


async def dedup_expiry(R):
    start_instance(PD_DEDUP_SEC="2")
    rc, devs = ctl({"cmd": "devices"})
    ws, dev, tok, _ = await pair_new_device("dedup")
    m1, rid = await invoke(ws, 1, {"type": "system", "op": "mute"}, rid="exp")
    await asyncio.sleep(2.3)
    m2, _ = await invoke(ws, 2, {"type": "system", "op": "mute"}, rid="exp")
    R.check("dedup" not in m2, "去重时限过后重新执行", m2)
    await ws.close()


def main():
    R = Results("step4")
    start_instance(fresh=True)
    asyncio.run(main_async(R))
    asyncio.run(dedup_expiry(R))
    stop_instance()
    sys.exit(0 if R.summary() else 1)


if __name__ == "__main__":
    main()
