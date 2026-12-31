"""PocketDeck 协议一致性测试的夹具。

只依据 docs/protocol.md 写，不 import Host 的任何代码。在任意一台机器上跑，Host 跑在一台 Mac 上（ssh 免密）：
本夹具通过 ssh 在 Mac 上起一个独立实例（独立数据目录、独立端口、record 注入器、无界面），
测完 ctl quit。

环境变量：
  PD_BIN        Mac 上 PocketDeck 可执行文件的绝对路径（必填）
  PD_MAC        ssh 主机别名（必填）
  PD_HOST       Mac 的局域网 IP（必填）
  PD_TEST_PORT  WSS 端口（默认 28470），证书端口为它减 1
"""
import json
import os
import shlex
import socket
import ssl
import subprocess
import time
import urllib.parse

import pytest
from websockets.exceptions import ConnectionClosed, InvalidStatus
from websockets.sync.client import connect

MAC = os.environ["PD_MAC"]
HOST = os.environ["PD_HOST"]
PORT = int(os.environ.get("PD_TEST_PORT", "28470"))
CERT_PORT = PORT - 1
BIN = os.environ["PD_BIN"]
DATA = f"/tmp/pd-conf-{PORT}"
LOG = f"/tmp/pd-conf-{PORT}.out"
HERE = os.path.dirname(os.path.abspath(__file__))
CA_LOCAL = os.path.join(HERE, ".ca.crt")

# 测试里缩短的时限（protocol §11.0）
PAIR_CODE_SEC = 4
PAIR_CONFIRM_SEC = 4
LEASE_IDLE_SEC = 2
DEDUP_SEC = 5
IDLE_SEC = 4

ENV = {
    "PD_DATA_DIR": DATA,
    "PD_PORT": str(PORT),
    "PD_CERT_PORT": str(CERT_PORT),
    "PD_INJECTOR": "record",
    "PD_NO_UI": "1",
    "PD_LAN": "1",
    "PD_PAIR_CODE_SEC": str(PAIR_CODE_SEC),
    "PD_PAIR_CONFIRM_SEC": str(PAIR_CONFIRM_SEC),
    "PD_LEASE_IDLE_SEC": str(LEASE_IDLE_SEC),
    "PD_DEDUP_SEC": str(DEDUP_SEC),
    "PD_IDLE_SEC": str(IDLE_SEC),
}


SSH_OPTS = ["-o", "ControlMaster=auto", "-o", "ControlPath=~/.ssh/cm-pdconf-%r@%h-%p",
            "-o", "ControlPersist=300", "-o", "BatchMode=yes"]


def ssh(cmd, timeout=30, check=True):
    r = subprocess.run(["ssh", *SSH_OPTS, MAC, f"bash -c {shlex.quote(cmd)}"],  # Mac 上没有 timeout 命令，由本地 subprocess 超时兜底
                       capture_output=True, text=True, timeout=timeout + 10)
    if check and r.returncode != 0:
        raise RuntimeError(f"ssh failed rc={r.returncode}: {cmd}\n{r.stdout}\n{r.stderr}")
    return r


def ctl(obj, expect_ok=True):
    envs = f"PD_DATA_DIR={shlex.quote(DATA)}"
    r = ssh(f"{envs} {shlex.quote(BIN)} ctl {shlex.quote(json.dumps(obj))}", check=False)
    line = r.stdout.strip().splitlines()[-1] if r.stdout.strip() else ""
    try:
        out = json.loads(line)
    except Exception:
        raise AssertionError(f"ctl {obj} 输出不是 JSON: rc={r.returncode} out={r.stdout!r} err={r.stderr!r}")
    if expect_ok:
        assert out.get("ok") is True, f"ctl {obj} -> {out}"
        assert r.returncode == 0, f"ctl ok 但退出码 {r.returncode}"
    return out


def start_host(extra_env=None, wipe=True):
    env = dict(ENV, **(extra_env or {}))
    envs = " ".join(f"{k}={shlex.quote(v)}" for k, v in env.items())
    pre = f"rm -rf {DATA}; mkdir -p {DATA}; " if wipe else ""
    ssh(f"{pre}nohup env {envs} {shlex.quote(BIN)} > {LOG} 2>&1 < /dev/null & echo started")
    deadline = time.time() + 30
    last = None
    while time.time() < deadline:
        try:
            st = ctl({"cmd": "status"}, expect_ok=False)
            if st.get("ok"):
                return st
            last = st
        except AssertionError as e:
            last = e
        time.sleep(0.5)
    log = ssh(f"tail -40 {LOG}", check=False).stdout
    raise RuntimeError(f"Host 没起来: {last}\n{log}")


def stop_host():
    try:
        ctl({"cmd": "quit"}, expect_ok=False)
    except Exception:
        pass
    time.sleep(1)
    # env 启动的进程命令行里没有环境变量，按端口找残留实例
    ssh(f"for p in $(lsof -tiTCP:{PORT} -sTCP:LISTEN); do kill $p; done; true", check=False)


def fetch_ca():
    r = ssh(f"cat {DATA}/tls/ca.crt")
    with open(CA_LOCAL, "w") as f:
        f.write(r.stdout)


def ssl_ctx():
    ctx = ssl.create_default_context(cafile=CA_LOCAL)
    return ctx


@pytest.fixture(scope="session", autouse=True)
def host():
    stop_host()
    st = start_host()
    fetch_ca()
    yield st
    stop_host()


class Client:
    """一个 WSS 连接，按协议收发 JSON。"""

    def __init__(self, origin="auto", headers=None):
        uri = f"wss://{HOST}:{PORT}/ws"
        if origin == "auto":
            origin = f"https://{HOST}:{PORT}"
        self.ws = connect(uri, ssl=ssl_ctx(), origin=origin, additional_headers=headers,
                          compression=None, open_timeout=10, ping_interval=None, max_size=2 ** 24)
        self.seq = 0
        self.inbox = []
        self._alive = True
        import threading

        def keepalive():
            while self._alive:
                time.sleep(1.0)
                if not self._alive:
                    break
                try:
                    self.ws.ping()
                except Exception:
                    break
        threading.Thread(target=keepalive, daemon=True).start()

    def go_silent(self):
        """停止保活且不再发任何东西：模拟手机静默掉线（没有 FIN）。"""
        self._alive = False

    def send(self, **m):
        if m.get("type", "").startswith(("input.", "action.")):
            self.seq += 1
            m.setdefault("seq", self.seq)
            m.setdefault("ts", int(time.time() * 1000))
        self.ws.send(json.dumps(m))

    def send_raw(self, s):
        self.ws.send(s)

    def recv(self, timeout=5):
        if self.inbox:
            return self.inbox.pop(0)
        return json.loads(self.ws.recv(timeout=timeout))

    def recv_type(self, typ, timeout=5, keep=False):
        """收到指定 type 为止；其余消息放回 inbox（keep=True）或丢弃。"""
        deadline = time.time() + timeout
        skipped = []
        for i, m in enumerate(list(self.inbox)):
            if m.get("type") == typ:
                self.inbox.pop(i)
                return m
        while True:
            left = deadline - time.time()
            if left <= 0:
                raise TimeoutError(f"等 {typ} 超时，期间收到 {[x.get('type') for x in skipped]}")
            m = json.loads(self.ws.recv(timeout=left))
            if m.get("type") == typ:
                if keep:
                    self.inbox.extend(skipped)
                return m
            skipped.append(m)

    def drain(self, secs=0.5):
        out = list(self.inbox)
        self.inbox.clear()
        end = time.time() + secs
        while True:
            left = end - time.time()
            if left <= 0:
                return out
            try:
                out.append(json.loads(self.ws.recv(timeout=left)))
            except TimeoutError:
                return out

    def expect_close(self, timeout=6):
        """读到连接关闭为止，返回 (关闭码, 关闭前收到的消息)。"""
        msgs = list(self.inbox)
        self.inbox.clear()
        deadline = time.time() + timeout
        try:
            while True:
                left = deadline - time.time()
                if left <= 0:
                    raise TimeoutError(f"连接没关，收到 {msgs}")
                msgs.append(json.loads(self.ws.recv(timeout=left)))
        except ConnectionClosed as e:
            code = e.rcvd.code if e.rcvd else None
            return code, msgs

    def close(self):
        self._alive = False
        try:
            self.ws.close()
        except Exception:
            pass

    def abort(self):
        """不发 close 帧直接断 TCP，模拟手机掉线。"""
        self._alive = False
        try:
            self.ws.socket.shutdown(socket.SHUT_RDWR)
        except Exception:
            pass
        try:
            self.ws.socket.close()
        except Exception:
            pass


def pair_code_from_url(url):
    frag = urllib.parse.urlparse(url).fragment
    q = urllib.parse.parse_qs(frag)
    return q["pair"][0]


def hello(c, **kw):
    m = {"type": "hello", "proto": 1,
         "client": {"name": kw.pop("name", "conformance"), "platform": "test", "ua": "pytest"},
         "screen": {"w": 390, "h": 844, "dpr": 3, "orientation": "portrait", "max_touch": 5}}
    m.update(kw)
    c.send(**m)


def pair(name="conformance"):
    """完整走一遍配对，返回 (client, device_id, token, welcome, snapshot)。"""
    url = ctl({"cmd": "pair.new"})["url"]
    code = pair_code_from_url(url)
    c = Client()
    hello(c, pair_code=code, name=name)
    assert c.recv(timeout=5)["type"] == "pair.pending"
    ctl({"cmd": "pair.approve"})
    ok = c.recv_type("pair.ok", timeout=5, keep=True)
    welcome = c.recv_type("welcome", timeout=5, keep=True)
    snap = c.recv_type("panel.snapshot", timeout=5, keep=True)
    return c, ok["device_id"], ok["token"], welcome, snap


def login(device_id, token):
    c = Client()
    hello(c, device_id=device_id, token=token)
    w = c.recv_type("welcome", timeout=5, keep=True)
    s = c.recv_type("panel.snapshot", timeout=5, keep=True)
    return c, w, s


def mark():
    return ctl({"cmd": "events"})["next"]


def events_since(n, device=None, settle=0.4):
    time.sleep(settle)
    ev = ctl({"cmd": "events", "since": n})["events"]
    if device:
        ev = [e for e in ev if e.get("device") == device]
    return ev


__all__ = ["Client", "ctl", "ssh", "hello", "pair", "login", "mark", "events_since", "start_host",
           "stop_host", "fetch_ca", "ssl_ctx", "pair_code_from_url", "HOST", "PORT", "CERT_PORT", "DATA", "CA_LOCAL",
           "LOG", "CA_LOCAL", "PAIR_CODE_SEC", "PAIR_CONFIRM_SEC", "LEASE_IDLE_SEC", "DEDUP_SEC", "IDLE_SEC",
           "InvalidStatus", "ConnectionClosed"]
