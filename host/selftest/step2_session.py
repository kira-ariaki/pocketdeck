#!/usr/bin/env python3
"""第 2 步自测：hello、配对、设备库、鉴权、Origin、限流、控制口、局域网开关。"""
import asyncio, json, sys, subprocess, time
from pdlib import *


async def main_async(R):
    # --- 控制口 status
    rc, st = ctl({"cmd": "status"})
    R.check(rc == 0 and st["ok"] and st["port"] == PORT and st["lan"] is True and st["injector"] == "record"
            and st["devices"] == 0 and st["connections"] == 0 and st["lease"] is None and st["pending_pair"] is False,
            "status 字段", st)
    rc, r = ctl({"cmd": "nope"})
    R.check(rc == 1 and r["ok"] is False, "未知命令 → 退出码 1", (rc, r))
    rc, _ = subprocess.run(["ssh", SSH, f"PD_DATA_DIR=/tmp/pd-nonexist {BIN} ctl '{{\"cmd\":\"status\"}}'"],
                           capture_output=True).returncode, None
    R.check(rc == 2, "连不上控制口 → 退出码 2", rc)
    p = subprocess.run(["ssh", SSH, f"stat -f %Lp {DATA_DIR}/control.sock"], capture_output=True, text=True)
    R.check(p.stdout.strip() == "600", "control.sock 权限 0600", p.stdout)

    # --- 首条不是 hello → 4000
    ws = await connect()
    await ws.send(json.dumps({"type": "ping", "ts": 1}))
    code, msgs = await expect_close(ws)
    R.check(code == 4000 and msgs and msgs[-1]["type"] == "error", "首条非 hello → error + 4000", (code, msgs))

    # --- hello 超时 5s → 4000
    ws = await connect()
    t0 = time.monotonic()
    code, msgs = await expect_close(ws, timeout=8)
    R.check(code == 4000 and 4.5 < time.monotonic() - t0 < 7, "5 秒内没有 hello → 4000", (code, time.monotonic() - t0))

    # --- 版本
    ws = await connect()
    await ws.send(hello(proto=2))
    code, msgs = await expect_close(ws)
    R.check(code == 4001 and msgs[0]["code"] == "proto_unsupported" and msgs[0].get("supported") == [1],
            "proto 2 → proto_unsupported + supported:[1] + 4001", (code, msgs))

    # --- 字段类型错
    ws = await connect()
    await ws.send(json.dumps({"type": "hello", "proto": "1"}))
    code, msgs = await expect_close(ws)
    R.check(code == 4000, "proto 为字符串 → 4000", (code, msgs))
    ws = await connect()
    await ws.send(json.dumps({"type": "hello", "proto": 1, "token": 5, "device_id": "d_x"}))
    code, msgs = await expect_close(ws)
    R.check(code == 4000, "token 为数字 → 4000", (code, msgs))

    # --- need_pair
    ws = await connect()
    await ws.send(hello())
    code, msgs = await expect_close(ws)
    R.check(code == 4003 and msgs[0]["code"] == "need_pair", "无 token 无 pair_code → need_pair 4003", (code, msgs))

    # --- 配对码格式、一次性
    rc, r = ctl({"cmd": "pair.new"})
    url = r["url"]
    code_str = url.split("#pair=")[1]
    R.check(url.startswith(f"https://{MAC}:{PORT}/#pair=") and len(code_str) == 26 and code_str == code_str.lower()
            and "=" not in code_str and isinstance(r["expires"], int), "pair.new url 格式与 26 位小写 base32", r)
    rc, st = ctl({"cmd": "status"})
    # 新码作废旧码
    rc, r2 = ctl({"cmd": "pair.new"})
    code2 = r2["url"].split("#pair=")[1]
    ws = await connect()
    await ws.send(hello(pair_code=code_str))
    code, msgs = await expect_close(ws)
    R.check(code == 4003 and msgs[0]["code"] == "pair_code_invalid", "旧码被新码作废 → pair_code_invalid", (code, msgs))

    # 拒绝流程
    ws = await connect()
    await ws.send(hello(pair_code=code2, name="拒绝我"))
    m = await recv_json(ws)
    R.check(m == {"type": "pair.pending"}, "配对码 hello → pair.pending", m)
    rc, st = ctl({"cmd": "status"})
    R.check(st["pending_pair"] is True, "status.pending_pair = true")
    # 同一个码再用 → 无效（码在 hello 时即作废）
    ws2 = await connect()
    await ws2.send(hello(pair_code=code2))
    c2, m2 = await expect_close(ws2)
    R.check(c2 == 4003 and m2[0]["code"] == "pair_code_invalid", "配对码只能用一次", (c2, m2))
    rc, r = ctl({"cmd": "pair.deny"})
    R.check(rc == 0, "ctl pair.deny ok", r)
    code, msgs = await expect_close(ws)
    R.check(code == 4003 and msgs[0]["code"] == "pair_denied", "拒绝 → pair_denied 4003", (code, msgs))
    rc, r = ctl({"cmd": "pair.approve"})
    R.check(rc == 1 and r["error"] == "no_pending", "没有待确认时 approve → ok:false", r)

    # 允许流程
    ws, dev, tok, seen = await pair_new_device("我的 iPhone")
    okmsg = [m for m in seen if m["type"] == "pair.ok"][0]
    wel = [m for m in seen if m["type"] == "welcome"][0]
    R.check(dev.startswith("d_") and len(dev) == 14, "device_id = d_ + 12 位", dev)
    R.check(len(tok) == 43 and all(c.isalnum() or c in "-_" for c in tok), "令牌 32 字节 base64url（43 字符）", tok)
    R.check(okmsg["scopes"] == ["input", "shortcut", "launch", "system"], "默认权限", okmsg)
    R.check(wel["device_id"] == dev and wel["scopes"] == okmsg["scopes"] and wel["host"]["version"] == "0.1.0"
            and isinstance(wel["host"]["ax"], bool) and wel["host"]["lan"] is True
            and wel["host"]["os"].startswith("macOS ") and wel["lease"] == {"held": False, "by_other": False},
            "welcome 字段", wel)
    await ws.send(json.dumps({"type": "ping", "ts": 42}))
    m, _ = await recv_until(ws, "pong")
    R.check(m["ts"] == 42, "鉴权后 ping/pong")
    rc, st = ctl({"cmd": "status"})
    R.check(st["devices"] == 1 and st["connections"] == 1, "status devices=1 connections=1", st)
    rc, dl = ctl({"cmd": "devices"})
    R.check(dl["devices"][0]["device_id"] == dev and dl["devices"][0]["name"] == "我的 iPhone"
            and "token_sha256" not in dl["devices"][0] and "token" not in json.dumps(dl), "devices 不含令牌", dl)
    # 设备库文件
    p = subprocess.run(["ssh", SSH, f"stat -f %Lp {DATA_DIR}/devices.json; cat {DATA_DIR}/devices.json"], capture_output=True, text=True)
    perm, body = p.stdout.split("\n", 1)
    import hashlib
    db = json.loads(body)
    R.check(perm == "600", "devices.json 0600", perm)
    R.check(db[0]["token_sha256"] == hashlib.sha256(tok.encode()).hexdigest() and tok not in body
            and set(db[0].keys()) == {"device_id", "name", "token_sha256", "scopes", "created", "last_seen"},
            "devices.json 只存令牌 SHA-256，字段齐", db)
    await ws.close()

    # 令牌鉴权
    ws, wel = await auth(dev, tok)
    R.check(wel["device_id"] == dev, "令牌 hello → welcome")
    await ws.close()
    # 错误令牌
    ws = await connect()
    await ws.send(hello(device_id=dev, token=tok[:-1] + ("A" if tok[-1] != "A" else "B")))
    code, msgs = await expect_close(ws)
    R.check(code == 4003 and msgs[0]["code"] == "auth_failed", "错误令牌 → auth_failed 4003", (code, msgs))
    ws = await connect()
    await ws.send(hello(device_id="d_nonexistent0", token=tok))
    code, msgs = await expect_close(ws)
    R.check(code == 4003 and msgs[0]["code"] == "auth_failed", "设备不存在 → auth_failed 4003", (code, msgs))

    # Origin
    import websockets
    try:
        ws = await connect(origin=f"https://evil.example:{PORT}")
        R.check(False, "坏 Origin 403")
    except websockets.InvalidStatus as e:
        R.check(e.response.status_code == 403, "Origin 非本机 → 403")
    try:
        ws = await connect(origin=f"https://{MAC}:{PORT + 1}")
        R.check(False, "Origin 端口不符 403")
    except websockets.InvalidStatus as e:
        R.check(e.response.status_code == 403, "Origin 与 Host 不等 → 403")
    try:
        ws = await connect(origin=f"http://{MAC}:{PORT}")
        R.check(False, "http Origin 403")
    except websockets.InvalidStatus as e:
        R.check(e.response.status_code == 403, "http:// Origin → 403")
    ws, _ = await auth(dev, tok, origin=f"https://{MAC}:{PORT}")
    R.check(True, "正确 Origin 可鉴权")
    await ws.close()

    # 消息限流：一次发 700 条 ping，应收到 600 个 pong + 1 个 rate_limited
    ws, _ = await auth(dev, tok)
    for i in range(700):
        await ws.send(json.dumps({"type": "ping", "ts": i}))
    pongs, rl = 0, 0
    try:
        while True:
            m = await recv_json(ws, 2)
            if m["type"] == "pong":
                pongs += 1
            elif m.get("code") == "rate_limited":
                rl += 1
    except asyncio.TimeoutError:
        pass
    R.check(600 <= pongs < 700 and rl == 1, "1 秒 700 条 → ≤600+ pong、1 条 rate_limited", (pongs, rl))
    # 滑动窗口：再过 1.1 秒应可继续
    await asyncio.sleep(1.1)
    await ws.send(json.dumps({"type": "ping", "ts": 9999}))
    m, _ = await recv_until(ws, "pong")
    R.check(m["ts"] == 9999, "窗口滑过后恢复")
    await ws.close()

    # 撤销：在线连接立即被关 revoked 4003
    ws, _ = await auth(dev, tok)
    rc, r = ctl({"cmd": "revoke", "device_id": dev})
    code, msgs = await expect_close(ws)
    R.check(rc == 0 and code == 4003 and any(m.get("code") == "revoked" for m in msgs), "撤销 → revoked 4003", (rc, code, msgs))
    ws = await connect()
    await ws.send(hello(device_id=dev, token=tok))
    code, msgs = await expect_close(ws)
    R.check(code == 4003 and msgs[0]["code"] == "auth_failed", "撤销后令牌失效", msgs)
    rc, r = ctl({"cmd": "revoke", "device_id": dev})
    R.check(rc == 1, "撤销不存在的设备 → ok:false")

    # 局域网关闭：远端连接收到 host.status lan:false，然后 1001 关闭；8469 停止；8470 只绑回环
    ws, dev2, tok2, _ = await pair_new_device("lan-test")
    rc, r = ctl({"cmd": "lan", "on": False})
    code, msgs = await expect_close(ws)
    hs = [m for m in msgs if m.get("type") == "host.status"]
    R.check(rc == 0 and r["lan"] is False and code == 1001 and hs and hs[0]["lan"] is False and msgs[-1] is hs[-1],
            "lan off → host.status lan:false + 1001", (r, code, msgs))
    await asyncio.sleep(0.5)
    try:
        w = await connect()
        await w.close()
        R.check(False, "lan off 后远端连不上 8470")
    except (OSError, asyncio.TimeoutError) as e:
        R.check(True, "lan off 后远端连不上 8470")
    p = subprocess.run(["curl", "-s", "-m", "3", f"http://{MAC}:{CERT_PORT}/"], capture_output=True)
    R.check(p.returncode != 0, "lan off 后 8469 不可达", p.returncode)
    p = subprocess.run(["ssh", SSH, f"curl -s -m 5 --cacert {DATA_DIR}/tls/ca.crt https://localhost:{PORT}/"], capture_output=True, text=True)
    R.check("pd test" in p.stdout, "lan off 后本机回环仍可访问", p.stdout)
    rc, st = ctl({"cmd": "status"})
    R.check(st["lan"] is False, "status.lan=false")
    rc, r = ctl({"cmd": "lan", "on": True})
    await asyncio.sleep(0.5)
    ws, _ = await auth(dev2, tok2)
    R.check(True, "lan on 后恢复 0.0.0.0")
    await ws.close()
    p = subprocess.run(["curl", "-s", "-m", "3", f"http://{MAC}:{CERT_PORT}/"], capture_output=True)
    R.check(p.returncode == 0, "lan on 后 8469 恢复")

    # 鉴权失败限流：10 次失败后同 IP 的 hello 一律 rate_limited
    for i in range(10):
        ws = await connect()
        await ws.send(hello(device_id=dev2, token="bad" + str(i)))
        await expect_close(ws)
    ws = await connect()
    await ws.send(hello(device_id=dev2, token=tok2))
    code, msgs = await expect_close(ws)
    R.check(code == 4003 and msgs[0]["code"] == "rate_limited", "10 次失败后正确令牌也 rate_limited 4003", (code, msgs))


async def pair_timeouts(R):
    # 用短时限重启：配对码 3 秒、确认 3 秒
    start_instance(PD_PAIR_CODE_SEC="3", PD_PAIR_CONFIRM_SEC="3")
    rc, r = ctl({"cmd": "pair.new"})
    c = r["url"].split("#pair=")[1]
    await asyncio.sleep(3.5)
    ws = await connect()
    await ws.send(hello(pair_code=c))
    code, msgs = await expect_close(ws)
    R.check(code == 4003 and msgs[0]["code"] == "pair_code_invalid", "配对码过期 → pair_code_invalid", (code, msgs))
    rc, r = ctl({"cmd": "pair.new"})
    c = r["url"].split("#pair=")[1]
    ws = await connect()
    await ws.send(hello(pair_code=c))
    t0 = time.monotonic()
    code, msgs = await expect_close(ws, timeout=8)
    R.check(code == 4008 and msgs[0]["type"] == "pair.pending" and msgs[-1]["code"] == "pair_timeout"
            and 2.5 < time.monotonic() - t0 < 6, "确认超时 → pair_timeout 4008", (code, msgs))
    rc, st = ctl({"cmd": "status"})
    R.check(st["pending_pair"] is False, "超时后 pending_pair=false")


def main():
    R = Results("step2")
    start_instance(fresh=True)
    asyncio.run(main_async(R))
    asyncio.run(pair_timeouts(R))
    # 日志自查：令牌、配对码不进日志
    p = subprocess.run(["ssh", SSH, f"cat {DATA_DIR}/pocketdeck.log"], capture_output=True, text=True)
    logtxt = p.stdout
    import re
    R.check("approved as" in logtxt and "authenticated as" in logtxt, "日志记了成功路径")
    leaked = re.findall(r"#pair=|[a-z2-7]{26}|[A-Za-z0-9_-]{43}|[0-9a-f]{64}", logtxt)
    R.check(not leaked, "日志里没有配对码/令牌/哈希样式的串", leaked[:3])
    stop_instance()
    sys.exit(0 if R.summary() else 1)


if __name__ == "__main__":
    main()
