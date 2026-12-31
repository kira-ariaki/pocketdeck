"""protocol §11 `pair.local`：给本机壳发凭据。只依据 docs/protocol.md。"""
import re

from conftest import PORT, DATA, LOG, Client, ctl, hello, login, pair, pair_code_from_url, ssh


def local_devices():
    return [d for d in ctl({"cmd": "devices"})["devices"] if d.get("local") is True]


def test_pair_local_shape_and_login(host):
    r = ctl({"cmd": "pair.local", "name": "本机壳"})
    assert r["host"] == f"127.0.0.1:{PORT}"
    assert re.fullmatch(r"[0-9a-f]{64}", r["fp"])
    assert re.fullmatch(r"[A-Za-z0-9_-]{43}", r["token"])
    c, w, _ = login(r["device_id"], r["token"])
    assert set(w["scopes"]) == {"input", "shortcut", "launch", "system"}
    c.close()
    log = ssh(f"cat {DATA}/pocketdeck.log {LOG}").stdout
    assert r["token"] not in log


def test_pair_local_twice_keeps_one_and_others(host):
    phone, dev, _, _, _ = pair(name="本机壳")          # 同名的普通设备
    a = ctl({"cmd": "pair.local", "name": "本机壳"})
    shell, _, _ = login(a["device_id"], a["token"])
    b = ctl({"cmd": "pair.local", "name": "本机壳"})
    code, msgs = shell.expect_close()
    assert code == 4003 and msgs[-1]["code"] == "revoked"
    assert [d["device_id"] for d in local_devices()] == [b["device_id"]]
    assert dev in [d["device_id"] for d in ctl({"cmd": "devices"})["devices"]]
    phone.send(type="ping", ts=1)                      # 普通设备的连接没断
    assert phone.recv_type("pong")["ts"] == 1
    phone.close()


def test_pair_local_leaves_pending_alone(host):
    code = pair_code_from_url(ctl({"cmd": "pair.new"})["url"])
    c = Client()
    hello(c, pair_code=code, name="待批的手机")
    assert c.recv(timeout=5)["type"] == "pair.pending"
    ctl({"cmd": "pair.local", "name": "本机壳"})
    assert ctl({"cmd": "status"})["pending_pair"] is True
    ctl({"cmd": "pair.approve"})
    assert c.recv_type("pair.ok", timeout=5)["device_id"].startswith("d_")
    c.close()
