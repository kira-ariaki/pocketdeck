#!/usr/bin/env python3
"""第 1 步自测：TLS 证书校验、首页、安全头、目录穿越、证书安装服务、WebSocket 升级与帧。

前提：Mac 上已起测试实例（见 selftest/README.md）。
"""
import asyncio, socket, ssl, subprocess, sys, urllib.request, urllib.error, os, struct
import websockets
from pdlib import *


def https_get(path, headers=None):
    req = urllib.request.Request(f"https://{MAC}:{PORT}{path}", headers=headers or {})
    try:
        with urllib.request.urlopen(req, context=ssl_ctx(), timeout=10) as r:
            return r.status, dict(r.headers), r.read()
    except urllib.error.HTTPError as e:
        return e.code, dict(e.headers), e.read()


def raw_tls(req_bytes, wait=10):
    s = socket.create_connection((MAC, PORT), timeout=10)
    t = ssl_ctx().wrap_socket(s, server_hostname=MAC)
    t.settimeout(wait if not req_bytes.startswith(b"GET /ws") else 2)
    t.sendall(req_bytes)
    out = b""
    try:
        while True:
            d = t.recv(65536)
            if not d:
                break
            out += d
    except (socket.timeout, ssl.SSLError):
        pass
    t.close()
    return out


async def ws_tests(R):
    import json
    uri = f"wss://{MAC}:{PORT}/ws"
    # 先配对一台设备，帧测试在已鉴权连接上做（hello 之前只认 hello）
    ws0, dev, tok, _ = await pair_new_device("frames")
    await ws0.close()

    async def authed():
        ws, _ = await auth(dev, tok)
        # 读掉 welcome 之后的快照
        await recv_until(ws, "panel.snapshot")
        return ws

    ws = await authed()
    R.check(True, "wss 连上 /ws（CA 校验通过）")
    await ws.send('{"type":"ping","ts":123}')
    m, _ = await recv_until(ws, "pong")
    R.check(m.get("ts") == 123 and isinstance(m.get("host_ts"), int), "ping→pong 原样带 ts", m)
    # 控制帧 ping
    pong_waiter = await ws.ping(b"abc")
    lat = await asyncio.wait_for(pong_waiter, 5)
    R.check(lat is not None, "WebSocket ping 控制帧得到 pong")
    # 分片消息（websockets 发可迭代对象 = 分片），中间插一个控制帧 ping 也不打断
    await ws.send(['{"type":"pi', 'ng","ts":', '7}'])
    m, _ = await recv_until(ws, "pong")
    R.check(m.get("ts") == 7, "分片文本帧拼接正确", m)
    # 正常关闭：客户端发 close 1000，服务端回 1000
    await ws.close(1000)
    R.check(ws.close_code == 1000, "close 帧回同一关闭码", ws.close_code)
    # 超长消息 → 1009（握手前也适用）
    async with websockets.connect(uri, ssl=ssl_ctx(), max_size=None) as ws:
        await ws.send("x" * (64 * 1024 + 1))
        try:
            await asyncio.wait_for(ws.recv(), 5)
            R.check(False, "超 64 KiB 被关闭")
        except websockets.ConnectionClosed as e:
            R.check(e.rcvd is not None and e.rcvd.code == 1009, "超 64 KiB 关闭码 1009", e.rcvd)
    # 分片后合计超长 → 1009
    ws = await authed()
    await ws.send(["a" * 40000, "b" * 40000])
    try:
        while True:
            await asyncio.wait_for(ws.recv(), 5)
    except websockets.ConnectionClosed as e:
        R.check(e.rcvd is not None and e.rcvd.code == 1009, "分片合计超 64 KiB → 1009", e.rcvd)
    # 恰好 64 KiB 不关闭（内容不是 JSON → 4000，说明帧层放行了）
    ws = await authed()
    await ws.send("y" * (64 * 1024))
    try:
        while True:
            await asyncio.wait_for(ws.recv(), 5)
    except websockets.ConnectionClosed as e:
        R.check(e.rcvd is not None and e.rcvd.code == 4000, "恰好 64 KiB 帧层放行（内容非法 → 4000）", e.rcvd)
    # 二进制帧 → 1003
    async with websockets.connect(uri, ssl=ssl_ctx(), max_size=None) as ws:
        await ws.send(b"\x00\x01")
        try:
            await asyncio.wait_for(ws.recv(), 5)
            R.check(False, "二进制帧被拒")
        except websockets.ConnectionClosed as e:
            R.check(e.rcvd is not None and e.rcvd.code == 1003, "二进制帧关闭码 1003", e.rcvd)
    # Origin 校验
    try:
        async with websockets.connect(uri, ssl=ssl_ctx(), origin="https://evil.example") as ws:
            R.check(False, "坏 Origin 被 403")
    except websockets.InvalidStatus as e:
        R.check(e.response.status_code == 403, "坏 Origin → 403", e.response.status_code)
    async with websockets.connect(uri, ssl=ssl_ctx(), origin=f"https://{MAC}:{PORT}") as ws:
        R.check(True, "正确 Origin 可以升级")
    # Host 头不在本机名单（Origin 与 Host 一致但都不是本机名）
    out = raw_tls(f"GET /ws HTTP/1.1\r\nHost: evil.example:{PORT}\r\nOrigin: https://evil.example:{PORT}\r\n"
                  "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
                  "Sec-WebSocket-Version: 13\r\n\r\n".encode())
    R.check(out.startswith(b"HTTP/1.1 403"), "Host 头不在本机名单 → 403", out[:30])
    out = raw_tls(f"GET /ws HTTP/1.1\r\nHost: localhost:{PORT}\r\nOrigin: https://localhost:{PORT}\r\n"
                  "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
                  "Sec-WebSocket-Version: 13\r\n\r\n".encode())
    R.check(out.startswith(b"HTTP/1.1 101"), "Host=localhost 且 Origin 对应 → 101", out[:30])
    import socket as _s
    lhn = subprocess.run(["ssh", SSH, "scutil --get LocalHostName"], capture_output=True, text=True).stdout.strip()
    out = raw_tls(f"GET /ws HTTP/1.1\r\nHost: {lhn}.local:{PORT}\r\nOrigin: https://{lhn}.local:{PORT}\r\n"
                  "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
                  "Sec-WebSocket-Version: 13\r\n\r\n".encode())
    R.check(out.startswith(b"HTTP/1.1 101"), "Host=<LocalHostName>.local → 101", out[:30])


def unmasked_frame_test(R):
    """客户端帧不带掩码 → 1002。用原始 socket 手写握手。"""
    s = socket.create_connection((MAC, PORT), timeout=10)
    t = ssl_ctx().wrap_socket(s, server_hostname=MAC)
    t.sendall(f"GET /ws HTTP/1.1\r\nHost: {MAC}:{PORT}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
              "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n".encode())
    head = b""
    while b"\r\n\r\n" not in head:
        head += t.recv(4096)
    R.check(head.startswith(b"HTTP/1.1 101") and b"s3pPLMBiTxaQ9kYGzzhZRbK+xOo=" in head, "手写握手 101 且 Accept 正确")
    payload = b'{"type":"ping"}'
    t.sendall(bytes([0x81, len(payload)]) + payload)
    data = head.split(b"\r\n\r\n", 1)[1]
    try:
        while len(data) < 4:
            d = t.recv(4096)
            if not d:
                break
            data += d
    except Exception:
        pass
    ok = len(data) >= 4 and data[0] == 0x88 and struct.unpack(">H", data[2:4])[0] == 1002
    R.check(ok, "无掩码客户端帧 → close 1002", data[:8])
    t.close()


def main():
    R = Results("step1")
    start_instance(fresh=True)
    # curl 严格校验
    p = subprocess.run(["curl", "-sS", "--cacert", CA, f"https://{MAC}:{PORT}/"], capture_output=True, text=True, timeout=20)
    R.check(p.returncode == 0 and "PocketDeck is running" in p.stdout, "curl --cacert 拿到首页", p.stderr)
    p = subprocess.run(["curl", "-sS", "--cacert", CA, f"https://localhost:{PORT}/", "--resolve", f"localhost:{PORT}:{MAC}"],
                       capture_output=True, text=True, timeout=20)
    R.check(p.returncode == 0, "SAN 含 localhost", p.stderr)
    st, h, body = https_get("/")
    R.check(st == 200, "GET / 200")
    for k, v in [("Content-Security-Policy", "default-src 'self'; connect-src 'self' wss:; img-src 'self' data:; style-src 'self'; script-src 'self'; base-uri 'none'; frame-ancestors 'none'"),
                 ("X-Content-Type-Options", "nosniff"), ("Referrer-Policy", "no-referrer"), ("Cache-Control", "no-store")]:
        R.check(h.get(k) == v, f"响应头 {k}", h.get(k))
    st, _, _ = https_get("/nope.js")
    R.check(st == 404, "不存在的文件 404")
    for bad in ["/../pd-secret.txt", "/%2e%2e/pd-secret.txt", "/..%2fpd-secret.txt", "/sub/../../pd-secret.txt", "/%2e%2e%2f%2e%2e%2ftmp%2fpd-secret.txt"]:
        out = raw_tls(f"GET {bad} HTTP/1.1\r\nHost: {MAC}\r\n\r\n".encode())
        R.check(b"secret" not in out and (out.startswith(b"HTTP/1.1 404") or out.startswith(b"HTTP/1.1 400")), f"目录穿越被挡 {bad}", out[:40])
    # 证书安装服务
    with urllib.request.urlopen(f"http://{MAC}:{CERT_PORT}/", timeout=10) as r:
        page = r.read().decode()
    R.check("Certificate Trust Settings" in page and "full trust" in page, "安装页提到 证书信任设置/完全信任")
    with urllib.request.urlopen(f"http://{MAC}:{CERT_PORT}/PocketDeck-CA.mobileconfig", timeout=10) as r:
        mc = r.read()
        R.check(b"com.apple.security.root" in mc and r.headers.get("Content-Type") == "application/x-apple-aspen-config", ".mobileconfig 含 root 载荷")
    with urllib.request.urlopen(f"http://{MAC}:{CERT_PORT}/PocketDeck-CA.crt", timeout=10) as r:
        der = r.read()
    pem = subprocess.run(["openssl", "x509", "-inform", "DER", "-outform", "PEM"], input=der, capture_output=True).stdout
    R.check(pem.strip() == open(CA, "rb").read().strip(), "DER .crt 与 ca.crt 一致")
    asyncio.run(ws_tests(R))
    unmasked_frame_test(R)
    stop_instance()
    sys.exit(0 if R.summary() else 1)


if __name__ == "__main__":
    main()
