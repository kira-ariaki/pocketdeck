"""protocol §12 Touch Bar：订阅、TBF1 二进制帧、补发最后一帧、停发、点按夹范围与权限、断开补 down:false、
客户端二进制帧 1003、慢消费者只保留最新一帧。Host 以 PD_TB_FAKE=1 启动（测试画面，不建模拟器）。"""
import io
import shlex
import socket
import time

import pytest
from PIL import Image
from websockets.sync.client import connect

from conftest import (DATA, HOST, PORT, Client, ConnectionClosed, ctl, events_since, fetch_ca, hello, login, mark,
                      pair, ssh, ssl_ctx, start_host, stop_host)

FAKE = {"PD_TB_FAKE": "1"}


@pytest.fixture(scope="module", autouse=True)
def tb_host():
    stop_host()
    start_host(FAKE)
    fetch_ca()
    yield
    # 后面的模块用普通实例
    stop_host()
    start_host()
    fetch_ca()


def recv_any(c, timeout):
    """下一条消息：("bin", bytes) 或 ("json", dict)。超时抛 TimeoutError。"""
    if c.inbox:
        return "json", c.inbox.pop(0)
    m = c.ws.recv(timeout=timeout)
    if isinstance(m, bytes):
        return "bin", m
    import json
    return "json", json.loads(m)


def next_frame(c, timeout):
    """timeout 秒内的下一个二进制帧，没有返回 None。期间的 JSON 留在 inbox_json 里。"""
    deadline = time.time() + timeout
    c.__dict__.setdefault("seen_json", [])
    while True:
        left = deadline - time.time()
        if left <= 0:
            return None
        try:
            kind, m = recv_any(c, left)
        except TimeoutError:
            return None
        if kind == "bin":
            return m
        c.seen_json.append(m)


def frames_within(c, secs):
    out = []
    end = time.time() + secs
    while True:
        f = next_frame(c, end - time.time())
        if f is None:
            return out
        out.append(f)


def sync(c):
    """发 ping 等 pong：之前 Host 发出的东西都已收到（同一连接按序）。返回期间的二进制帧。"""
    ts = int(time.time() * 1000)
    c.send(type="ping", ts=ts)
    bins = []
    deadline = time.time() + 5
    while True:
        kind, m = recv_any(c, deadline - time.time())
        if kind == "bin":
            bins.append(m)
        elif m.get("type") == "pong" and m.get("ts") == ts:
            return bins


def decode(frame):
    assert frame[:4] == b"TBF1", frame[:8]
    img = Image.open(io.BytesIO(frame[4:]))
    img.load()
    return img


def test_touchbar_subscribe_frame_format():
    c, d, _, _, _ = pair()
    try:
        t0 = time.time()
        c.send(type="touchbar.subscribe", on=True)
        f = next_frame(c, 2.0)
        assert f is not None, "订阅后 2 秒内没收到二进制帧"
        assert time.time() - t0 <= 2.0
        img = decode(f)
        assert img.size == (2170, 60)
        rgb = img.convert("RGB")
        assert rgb.getpixel((1000, 50)) == (255, 255, 255)   # 左半白
        assert rgb.getpixel((1500, 30)) == (0, 0, 0)         # 右半黑
        st = [m for m in c.seen_json if m.get("type") == "touchbar.status"]
        assert st and st[0]["state"] == "live", c.seen_json
        tb = ctl({"cmd": "touchbar"})
        assert tb["state"] == "live" and tb["subscribers"] == 1 and tb["frames"] >= 1 and tb["lit"] > 0, tb
        assert tb["last_bytes"] == len(f) - 4 or tb["frames"] > 1, tb
    finally:
        c.close()
        time.sleep(0.3)


def test_touchbar_replay_last_frame_and_unsubscribe():
    a, _, _, _, _ = pair(name="A")
    b, _, _, _, _ = pair(name="B")
    try:
        a.send(type="touchbar.subscribe", on=True)
        assert next_frame(a, 2.0) is not None
        a.send(type="touchbar.subscribe", on=False)
        sync(a)
        # A 停订后 1.5 秒内不再收到帧
        assert frames_within(a, 1.5) == [], "on:false 后还在收帧"
        # 此时没有订阅者，假画面停了；Host 手里有最后一帧。B 订阅应立刻补发，早于下一次 500 ms 出帧
        assert ctl({"cmd": "touchbar"})["subscribers"] == 0
        t0 = time.time()
        b.send(type="touchbar.subscribe", on=True)
        f = next_frame(b, 0.3)
        assert f is not None, "订阅时 Host 已有帧却没有立刻补发"
        assert time.time() - t0 < 0.3
        decode(f)
    finally:
        a.close()
        b.close()
        time.sleep(0.3)


def test_touchbar_touch_clamped_in_events():
    c, d, _, _, _ = pair()
    try:
        n = mark()
        c.send(type="touchbar.touch", x=-5, y=-3, down=True)
        c.send(type="touchbar.touch", x=9999, y=99, down=True)
        c.send(type="touchbar.touch", x=1666.0, y=30.0, down=False)
        ev = [e for e in events_since(n, d) if e["kind"] == "touchbar"]
        assert [(e["x"], e["y"], e["down"]) for e in ev] == [(0, 0, True), (2170, 60, True), (1666, 30, False)], ev
        assert not any(e.get("release") for e in ev)
        # 不受指针租约影响、不取租约
        assert ctl({"cmd": "status"})["lease"] is None
    finally:
        c.close()
        time.sleep(0.3)


def test_touchbar_touch_bad_field_closes_4000():
    c, _, _, _, _ = pair()
    c.send(type="touchbar.touch", x="a", y=1, down=True)
    code, msgs = c.expect_close()
    assert code == 4000 and msgs[-1]["code"] == "protocol", msgs


def test_touchbar_release_on_disconnect():
    c, d, _, _, _ = pair()
    c.send(type="touchbar.subscribe", on=True)
    c.send(type="touchbar.touch", x=100, y=20, down=True)
    c.send(type="touchbar.touch", x=120.5, y=25, down=True)
    sync(c)
    n = mark()
    c.abort()
    time.sleep(1.0)
    ev = [e for e in events_since(n, d) if e["kind"] == "touchbar"]
    assert len(ev) == 1, ev
    assert ev[0]["down"] is False and ev[0]["release"] is True and (ev[0]["x"], ev[0]["y"]) == (120.5, 25), ev
    assert ctl({"cmd": "touchbar"})["subscribers"] == 0


def test_touchbar_no_release_when_last_was_up():
    c, d, _, _, _ = pair()
    c.send(type="touchbar.touch", x=100, y=20, down=True)
    c.send(type="touchbar.touch", x=100, y=20, down=False)
    sync(c)
    n = mark()
    c.close()
    time.sleep(0.8)
    assert [e for e in events_since(n, d) if e["kind"] == "touchbar"] == []


def test_touchbar_release_on_release_all():
    c, d, _, _, _ = pair()
    try:
        c.send(type="touchbar.touch", x=300, y=10, down=True)
        n = mark()
        c.send(type="input.release_all")
        sync(c)
        ev = [e for e in events_since(n, d) if e["kind"] == "touchbar"]
        assert len(ev) == 1 and ev[0]["down"] is False and ev[0]["release"] is True, ev
        # 已经补过，断开时不再补
        n = mark()
        c.close()
        time.sleep(0.8)
        assert [e for e in events_since(n, d) if e["kind"] == "touchbar"] == []
    finally:
        c.close()


def test_touchbar_client_binary_still_1003():
    c, _, _, _, _ = pair()
    c.ws.send(b"TBF1\x89PNG")
    code, _ = c.expect_close()
    assert code == 1003


def test_touchbar_slow_consumer_keeps_latest_only():
    c, d, tok, _, _ = pair()
    c.close()
    # 接收缓冲开到最小、websockets 自己的队列也只留 1 条：订阅后不读，Host 那边很快写不动
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4096)
    sock.settimeout(10)
    sock.connect((HOST, PORT))
    ws = connect(f"wss://{HOST}:{PORT}/ws", sock=sock, ssl=ssl_ctx(), server_hostname=HOST,
                 origin=f"https://{HOST}:{PORT}", compression=None, open_timeout=10, ping_interval=1.0,
                 ping_timeout=None, max_size=2 ** 24, max_queue=1)
    import json
    try:
        ws.send(json.dumps({"type": "hello", "proto": 1, "device_id": d, "token": tok,
                            "client": {"name": "slow", "platform": "test", "ua": "pytest"},
                            "screen": {"w": 1, "h": 1, "dpr": 1, "orientation": "portrait", "max_touch": 1}}))
        while json.loads(ws.recv(timeout=5)).get("type") != "panel.snapshot":
            pass
        before = ctl({"cmd": "touchbar"})["frames"]
        ws.send(json.dumps({"type": "touchbar.subscribe", "on": True}))
        samples = []
        # 5 秒判据之外多看 3 秒：Mac 的 TCP 发送缓冲能先吞下约 10 帧（每帧约 390 KB），背压在 4 秒左右才出现
        for _ in range(16):
            time.sleep(0.5)
            samples.append(ctl({"cmd": "touchbar"}))
        produced = samples[-1]["frames"] - before
        q = [s["queues"][0] for s in samples if s["queues"]]
        print("slow consumer:", produced, "frames produced;", [(x["pending"], x["in_flight"], x["sent"], x["replaced"]) for x in q])
        assert len(q) == 16
        assert max(x["pending"] for x in q) <= 1, q
        last = q[-1]
        # 背压确实发生了：出帧数远多于交给网络栈的帧数，多出来的被替换掉
        assert produced >= 14, produced
        assert last["in_flight"] is True and last["replaced"] >= 2, last
        assert last["sent"] + last["replaced"] + last["pending"] >= produced - 1, (last, produced)
        assert last["sent"] < produced, (last, produced)
    finally:
        try:
            ws.close_socket() if hasattr(ws, "close_socket") else ws.socket.close()
        except Exception:
            pass
        sock.close()
        time.sleep(0.5)


def test_touchbar_forbidden_without_input_scope():
    c, d, t, _, _ = pair()
    c.close()
    ctl({"cmd": "quit"}, expect_ok=False)
    time.sleep(1.5)
    py = ("import json,sys;p=sys.argv[1];db=json.load(open(p));"
          "[x.__setitem__('scopes',['shortcut']) for x in db if x['device_id']==sys.argv[2]];"
          "json.dump(db,open(p,'w'))")
    ssh(f"/usr/bin/python3 -c {shlex.quote(py)} {DATA}/devices.json {d}")
    start_host(FAKE, wipe=False)
    c, w, _ = login(d, t)
    try:
        assert w["scopes"] == ["shortcut"]
        n = mark()
        c.send(type="touchbar.touch", seq=5, ts=1, x=10, y=10, down=True)
        e = c.recv_type("error")
        assert e["code"] == "forbidden" and e["ref_seq"] == 5, e
        sync(c)
        assert [x for x in events_since(n, d) if x["kind"] == "touchbar"] == []
        # 订阅不单列权限
        c.send(type="touchbar.subscribe", on=True)
        assert next_frame(c, 2.0) is not None
    finally:
        c.close()
