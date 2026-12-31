#!/usr/bin/env python3
"""第 3 步自测：输入消息 → 事件记录、按键状态、连击数、释放补发、租约、权限与字段校验。全部在 record 模式下。"""
import asyncio, json, sys, time
from pdlib import *


def events_since(n):
    rc, r = ctl({"cmd": "events", "since": n})
    return r["events"], r["next"]


def strip(e):
    return {k: v for k, v in e.items() if k not in ("n", "t")}


async def send(ws, seq, **m):
    m.setdefault("ts", int(time.time() * 1000))
    m["seq"] = seq
    await ws.send(json.dumps(m))


async def main_async(R):
    rc, r = ctl({"cmd": "injector", "mode": "record"})
    R.check(rc == 0 and r["injector"] == "record", "ctl injector record")
    A, devA, tokA, _ = await pair_new_device("A")
    B, devB, tokB, _ = await pair_new_device("B")
    _, base = events_since(0)

    # 指针：第一条取得租约
    await send(A, 1, type="input.pointer", ev="move", dx=3.5, dy=-1.0)
    la, _ = await recv_until(A, "lease")
    lb, _ = await recv_until(B, "lease")
    R.check(la == {"type": "lease", "held": True, "by_other": False} and lb == {"type": "lease", "held": False, "by_other": True},
            "首条 pointer 取得租约，双方收到 lease", (la, lb))
    rc, st = ctl({"cmd": "status"})
    R.check(st["lease"] == devA, "status.lease = A")
    # B 被拒
    await send(B, 1, type="input.pointer", ev="move", dx=1, dy=1)
    await send(B, 2, type="input.pointer", ev="move", dx=1, dy=1)
    e, _ = await recv_until(B, "error")
    R.check(e["code"] == "lease_held" and e["ref_seq"] == 1, "租约被占 → lease_held + ref_seq", e)
    try:
        e2 = await recv_json(B, 0.8)
        R.check(e2.get("code") != "lease_held", "lease_held 每 2 秒最多一次", e2)
    except asyncio.TimeoutError:
        R.check(True, "lease_held 每 2 秒最多一次")
    # 键盘不受租约限制
    await send(B, 3, type="input.key", code=0, down=True, mods=["shift", "cmd"], rep=False)
    await send(B, 4, type="input.key", code=0, down=True, mods=["shift", "cmd"], rep=True)
    await send(B, 5, type="input.key", code=0, down=False, mods=[])
    # 按钮 + 连击
    await send(A, 2, type="input.pointer", ev="button", button="left", down=True, fresh=False)
    await send(A, 3, type="input.pointer", ev="button", button="left", down=False)
    await send(A, 4, type="input.pointer", ev="button", button="left", down=True, fresh=False)
    await send(A, 5, type="input.pointer", ev="button", button="left", down=False)
    await send(A, 6, type="input.pointer", ev="button", button="left", down=True, fresh=True)
    await send(A, 7, type="input.pointer", ev="move", dx=10, dy=0)
    await send(A, 8, type="input.pointer", ev="button", button="left", down=False)
    await send(A, 9, type="input.pointer", ev="scroll", dx=0, dy=-24, phase="c")
    await send(A, 10, type="input.pointer", ev="scroll", dx=0, dy=5, phase=None)
    await send(A, 11, type="input.pointer", ev="gesture", g="mag", phase="b", v=0.04)
    await send(A, 12, type="input.pointer", ev="gesture", g="smart", phase=None)
    await send(A, 13, type="input.text", s="你好 world\n")
    await asyncio.sleep(0.5)
    evs, nxt = events_since(base)
    got = [strip(e) for e in evs]
    want = [
        {"device": devA, "kind": "move", "dx": 3.5, "dy": -1.0, "drag": None},
        {"device": devB, "kind": "key", "code": 0, "down": True, "mods": ["cmd", "shift"], "rep": False},
        {"device": devB, "kind": "key", "code": 0, "down": True, "mods": ["cmd", "shift"], "rep": True},
        {"device": devB, "kind": "key", "code": 0, "down": False, "mods": [], "rep": False},
        {"device": devA, "kind": "button", "button": "left", "down": True, "clicks": 1},
        {"device": devA, "kind": "button", "button": "left", "down": False, "clicks": 1},
        {"device": devA, "kind": "button", "button": "left", "down": True, "clicks": 2},
        {"device": devA, "kind": "button", "button": "left", "down": False, "clicks": 2},
        {"device": devA, "kind": "button", "button": "left", "down": True, "clicks": 1},
        {"device": devA, "kind": "move", "dx": 10, "dy": 0, "drag": "left"},
        {"device": devA, "kind": "button", "button": "left", "down": False, "clicks": 1},
        {"device": devA, "kind": "scroll", "dx": 0, "dy": -24, "phase": "c"},
        {"device": devA, "kind": "scroll", "dx": 0, "dy": 5, "phase": None},
        {"device": devA, "kind": "gesture", "g": "mag", "phase": "b", "v": 0.04},
        {"device": devA, "kind": "gesture", "g": "smart", "phase": None, "v": None},
        {"device": devA, "kind": "text", "s": "你好 world\n"},
    ]
    # 两台设备走两条 TCP 连接，协议不保证跨连接的先后；只比每台设备自己的事件序列
    def per(dev, xs): return [x for x in xs if x["device"] == dev]
    ok = all(per(dv, got) == per(dv, want) for dv in (devA, devB)) and len(got) == len(want)
    R.check(ok, "事件记录内容与顺序（被拒的 B pointer 不记）",
            "\n" + "\n".join(f"  got  {g}\n  want {w}" for dv in (devA, devB) for g, w in zip(per(dv, got), per(dv, want)) if g != w)
            + f"\n len {len(got)} vs {len(want)}")
    R.check(all(isinstance(e["n"], int) and isinstance(e["t"], int) for e in evs) and
            [e["n"] for e in evs] == list(range(base, base + len(evs))) and nxt == base + len(evs), "n 连续、next 正确")
    # 双击隔开 > 0.4s
    await send(A, 14, type="input.pointer", ev="button", button="right", down=True)
    await send(A, 15, type="input.pointer", ev="button", button="right", down=False)
    await asyncio.sleep(0.5)
    await send(A, 16, type="input.pointer", ev="button", button="right", down=True)
    await send(A, 17, type="input.pointer", ev="button", button="right", down=False)
    # 移动 > 6 点打断连击
    await send(A, 18, type="input.pointer", ev="button", button="left", down=True)
    await send(A, 19, type="input.pointer", ev="button", button="left", down=False)
    await send(A, 20, type="input.pointer", ev="move", dx=5, dy=5)
    await send(A, 21, type="input.pointer", ev="button", button="left", down=True)
    await send(A, 22, type="input.pointer", ev="button", button="left", down=False)
    await asyncio.sleep(0.3)
    evs, nxt2 = events_since(nxt)
    clicks = [(e["button"], e["down"], e["clicks"]) for e in evs if e["kind"] == "button"]
    R.check(clicks == [("right", True, 1), ("right", False, 1), ("right", True, 1), ("right", False, 1),
                       ("left", True, 1), ("left", False, 1), ("left", True, 1), ("left", False, 1)],
            "间隔 >0.4s 或移动 >6 点不合成连击", clicks)

    # keystate：A 手指滚动中、mag 手势进行中；按住键与鼠标键
    rc, ks = ctl({"cmd": "keystate"})
    R.check(ks["devices"].get(devA) == {"keys": [], "buttons": [], "scroll": "finger", "gestures": ["mag"]} and devB not in ks["devices"],
            "keystate 记录未收尾相位", ks)
    await send(A, 23, type="input.key", code=56, down=True)
    await send(A, 24, type="input.key", code=0, down=True, mods=["shift"])
    await send(A, 25, type="input.pointer", ev="button", button="right", down=True)
    await asyncio.sleep(0.3)
    rc, ks = ctl({"cmd": "keystate"})
    R.check(ks["devices"].get(devA) == {"keys": [0, 56], "buttons": ["right"], "scroll": "finger", "gestures": ["mag"]},
            "keystate 键升序、鼠标键", ks)

    # input.release_all → 补发
    _, n0 = events_since(10**9)
    await A.send(json.dumps({"type": "input.release_all"}))
    await asyncio.sleep(0.3)
    evs, _ = events_since(n0)
    got = [strip(e) for e in evs]
    want = [
        {"device": devA, "kind": "key", "code": 0, "down": False, "mods": [], "rep": False, "release": True},
        {"device": devA, "kind": "key", "code": 56, "down": False, "mods": [], "rep": False, "release": True},
        {"device": devA, "kind": "button", "button": "right", "down": False, "clicks": 1, "release": True},
        {"device": devA, "kind": "scroll", "dx": 0, "dy": 0, "phase": "e", "release": True},
        {"device": devA, "kind": "gesture", "g": "mag", "phase": "e", "v": 0, "release": True},
    ]
    R.check(got == want, "release_all 补发全部抬起与收尾", got)
    rc, ks = ctl({"cmd": "keystate"})
    R.check(ks["devices"] == {}, "release_all 后 keystate 为空", ks)
    _, n1 = events_since(10**9)
    await A.send(json.dumps({"type": "input.release_all"}))
    await asyncio.sleep(0.3)
    evs, _ = events_since(n1)
    R.check(evs == [], "没有需要补的就不记")

    # 惯性相位
    await send(A, 26, type="input.pointer", ev="scroll", dx=0, dy=3, phase="mb")
    await asyncio.sleep(0.2)
    rc, ks = ctl({"cmd": "keystate"})
    R.check(ks["devices"].get(devA, {}).get("scroll") == "momentum", "惯性中 scroll=momentum", ks)
    # 断开 → 补发 me；租约释放并通知 B
    _, n2 = events_since(10**9)
    await A.close()
    lb, _ = await recv_until(B, "lease")
    R.check(lb == {"type": "lease", "held": False, "by_other": False}, "持有者断开 → 租约释放并通知", lb)
    await asyncio.sleep(0.2)
    evs, _ = events_since(n2)
    R.check([strip(e) for e in evs] == [{"device": devA, "kind": "scroll", "dx": 0, "dy": 0, "phase": "me", "release": True}],
            "断开补发惯性收尾 me", evs)

    # B 拿租约，lease.release 释放
    await send(B, 10, type="input.pointer", ev="move", dx=1, dy=1)
    lb, _ = await recv_until(B, "lease")
    R.check(lb["held"] is True, "B 取得租约")
    await B.send(json.dumps({"type": "lease.release"}))
    lb, _ = await recv_until(B, "lease")
    R.check(lb == {"type": "lease", "held": False, "by_other": False}, "lease.release 释放")

    # 空闲 5 秒释放；按住鼠标键时不释放
    await send(B, 11, type="input.pointer", ev="button", button="left", down=True)
    await recv_until(B, "lease")
    await asyncio.sleep(6)
    rc, st = ctl({"cmd": "status"})
    R.check(st["lease"] == devB, "按住鼠标键时空闲不释放租约", st)
    await send(B, 12, type="input.pointer", ev="button", button="left", down=False)
    t0 = time.monotonic()
    lb, _ = await recv_until(B, "lease", timeout=8)
    dt = time.monotonic() - t0
    R.check(lb["held"] is False and 4.5 < dt < 6.5, "无指针消息 5 秒后释放", dt)

    # 校验：too_long、forbidden（缺权限无法直接构造，跳过）、字段类型错 → 4000
    await send(B, 13, type="input.text", s="x" * 2001)
    e, _ = await recv_until(B, "error")
    R.check(e["code"] == "too_long" and e["ref_seq"] == 13, "text > 2000 → too_long", e)
    await send(B, 14, type="input.text", s="字" * 2000)
    await asyncio.sleep(0.2)
    await send(B, 15, type="input.pointer", ev="move", dx="1", dy=0)
    code, msgs = await expect_close(B)
    R.check(code == 4000, "dx 为字符串 → 4000", (code, msgs))
    rc, ks = ctl({"cmd": "keystate"})
    R.check(ks["devices"] == {}, "B 断开后无残留状态")

    # shortcut 在第 4 步测；quit 时补发
    C, _ = await auth(devB, tokB)
    await send(C, 1, type="input.key", code=55, down=True)
    await send(C, 2, type="input.pointer", ev="button", button="left", down=True)
    await asyncio.sleep(0.3)
    rc, ks = ctl({"cmd": "keystate"})
    R.check(ks["devices"].get(devB, {}).get("keys") == [55], "C 按住 cmd")
    rc, r = ctl({"cmd": "quit"})
    code, msgs = await expect_close(C, timeout=5)
    R.check(rc == 0, "ctl quit ok")
    log = subprocess.run(["ssh", SSH, f"cat {DATA_DIR}/pocketdeck.log"], capture_output=True, text=True).stdout
    R.check("release: " + devB + " sent 2 release event(s) (quit)" in log, "quit 补发 2 条并记日志")


def main():
    R = Results("step3")
    start_instance(fresh=True)
    asyncio.run(main_async(R))
    sys.exit(0 if R.summary() else 1)


if __name__ == "__main__":
    import subprocess
    main()
