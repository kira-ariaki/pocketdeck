"""PocketDeck Host 自测公用工具（连 Mac 上的测试实例）。"""
import asyncio, json, os, ssl, subprocess, time, urllib.request

MAC = os.environ["PD_MAC"]
PORT = int(os.environ.get("PD_PORT", "18470"))
CERT_PORT = int(os.environ.get("PD_CERT_PORT", "18469"))
DATA_DIR = os.environ.get("PD_DATA_DIR", "/tmp/pd-test")
SSH = os.environ["PD_SSH"]
BIN = os.environ["PD_BIN"]
REPO = BIN.split("/host/build/")[0]
HERE = os.path.dirname(os.path.abspath(__file__))
CA = os.environ.get("PD_CA", os.path.join(HERE, ".ca.crt"))


def fetch_ca():
    subprocess.run(["scp", "-q", f"{SSH}:{DATA_DIR}/tls/ca.crt", CA], check=True, timeout=30)
    return CA


def ssl_ctx():
    ctx = ssl.create_default_context(cafile=CA)
    return ctx


def ctl(obj, env_extra=""):
    """在 Mac 上跑 PocketDeck ctl，返回 (退出码, 解析后的 JSON 或 None)。"""
    payload = json.dumps(obj, ensure_ascii=False).replace("'", "'\\''")
    cmd = f"PD_DATA_DIR={DATA_DIR} {env_extra} {BIN} ctl '{payload}'"
    p = subprocess.run(["ssh", SSH, cmd], capture_output=True, text=True, timeout=40)
    out = p.stdout.strip()
    try:
        return p.returncode, json.loads(out) if out else None
    except json.JSONDecodeError:
        return p.returncode, {"_raw": out}


def start_instance(fresh=False, **env):
    """（重）起 Mac 上的测试实例。env 例：PD_PAIR_CODE_SEC='3'。"""
    extra = " ".join(f"{k}={v}" for k, v in env.items())
    cmd = (f"PD_DATA_DIR={DATA_DIR} PD_PORT={PORT} PD_CERT_PORT={CERT_PORT} PD_FRESH={1 if fresh else 0} "
           f"PD_BIN={BIN} bash {REPO}/host/selftest/start_mac.sh {extra}")
    p = subprocess.run(["ssh", SSH, cmd], capture_output=True, text=True, timeout=90)
    if "started" not in p.stdout:
        raise RuntimeError("instance failed to start: " + p.stdout + p.stderr)
    fetch_ca()


def stop_instance():
    ctl({"cmd": "quit"})


async def connect(origin=None, **kw):
    import websockets
    # 真实客户端至少每 2 秒 ping 一次（protocol §10），否则 Host 6 秒后按静默断线处理
    kw.setdefault("ping_interval", 2)
    return await websockets.connect(f"wss://{MAC}:{PORT}/ws", ssl=ssl_ctx(), origin=origin, max_size=None,
                                    open_timeout=10, **kw)


async def recv_json(ws, timeout=5):
    return json.loads(await asyncio.wait_for(ws.recv(), timeout))


async def recv_until(ws, typ, timeout=5):
    """读到指定 type（或 error）为止，返回 (目标消息, 中途收到的全部消息)。"""
    seen = []
    end = time.monotonic() + timeout
    while True:
        left = end - time.monotonic()
        if left <= 0:
            raise asyncio.TimeoutError(f"no {typ}; seen {[m.get('type') for m in seen]}")
        m = await recv_json(ws, left)
        seen.append(m)
        if m.get("type") == typ:
            return m, seen


async def expect_close(ws, timeout=5):
    """读到连接关闭，返回 (关闭码, 关闭前收到的消息列表)。"""
    import websockets
    msgs = []
    try:
        while True:
            msgs.append(json.loads(await asyncio.wait_for(ws.recv(), timeout)))
    except websockets.ConnectionClosed as e:
        return (e.rcvd.code if e.rcvd else None), msgs
    except asyncio.TimeoutError:
        return "timeout", msgs


def hello(**kw):
    m = {"type": "hello", "proto": 1,
         "client": {"name": kw.pop("name", "selftest"), "platform": "test", "ua": "py"},
         "screen": {"w": 390, "h": 844, "dpr": 3, "orientation": "portrait", "max_touch": 5}}
    m.update(kw)
    return json.dumps(m)


async def pair_new_device(name="selftest"):
    """走完整配对流程，返回 (ws, device_id, token, 中途消息)。"""
    rc, r = ctl({"cmd": "pair.new"})
    code = r["url"].split("#pair=")[1]
    ws = await connect()
    await ws.send(hello(pair_code=code, name=name))
    m = await recv_json(ws)
    assert m["type"] == "pair.pending", m
    rc, r = await asyncio.to_thread(ctl, {"cmd": "pair.approve"})
    ok, seen = await recv_until(ws, "pair.ok")
    welcome, seen2 = await recv_until(ws, "welcome")
    return ws, ok["device_id"], ok["token"], seen + seen2


async def auth(device_id, token, **kw):
    ws = await connect(**kw)
    await ws.send(hello(device_id=device_id, token=token))
    m, seen = await recv_until(ws, "welcome")
    return ws, m


class Results:
    def __init__(self, name):
        self.name, self.passed, self.failed = name, 0, []

    def check(self, cond, label, detail=""):
        if cond:
            self.passed += 1
            print(f"  ok   {label}")
        else:
            self.failed.append(label)
            print(f"  FAIL {label} {detail}")
        return cond

    def summary(self):
        total = self.passed + len(self.failed)
        print(f"[{self.name}] {self.passed}/{total} passed")
        for f in self.failed:
            print(f"   failed: {f}")
        return not self.failed
