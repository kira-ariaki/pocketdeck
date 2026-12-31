"""protocol §3 握手、§4 配对与鉴权、§11 控制口里与设备相关的命令。"""
import hashlib
import json
import re
import time


from conftest import (DATA, LOG, PAIR_CODE_SEC, PAIR_CONFIRM_SEC, Client, ctl, hello, login, pair,
                      pair_code_from_url, ssh)


def test_pair_new_url_shape(host):
    out = ctl({"cmd": "pair.new"})
    url = out["url"]
    from conftest import PORT
    assert url.startswith("https://") and f":{PORT}/#pair=" in url, url
    assert "?" not in url.split("#")[0], "配对码不能出现在查询串"
    code = pair_code_from_url(url)
    assert re.fullmatch(r"[a-z2-7]{26}", code), code
    assert "expires" in out
    # 配对码只能出现在 url 片段和 app_url 里（§11 pair.new），返回的其他字段都不应含配对码
    rest = {k: v for k, v in out.items() if k not in ("url", "app_url")}
    assert code not in json.dumps(rest)


def test_full_pair_flow_and_welcome(host):
    c, dev, tok, welcome, snap = pair(name="甲 iPhone")
    assert dev.startswith("d_") and len(dev) == 14, dev
    assert re.fullmatch(r"[A-Za-z0-9_-]{43}", tok), "令牌应为 32 字节 base64url 无填充"
    assert welcome["device_id"] == dev
    assert set(welcome["scopes"]) == {"input", "shortcut", "launch", "system"}
    h = welcome["host"]
    for k in ("name", "os", "version", "ax", "lan"):
        assert k in h, k
    assert h["lan"] is True
    assert welcome["lease"] == {"held": False, "by_other": False}
    assert snap["type"] == "panel.snapshot" and isinstance(snap["rev"], int)
    c.close()
    # 设备库：只存哈希，权限 0600
    r = ssh(f"stat -f '%Lp' {DATA}/devices.json; cat {DATA}/devices.json")
    lines = r.stdout.splitlines()
    assert lines[0].strip() == "600"
    db = json.loads("\n".join(lines[1:]))
    rec = [d for d in db if d["device_id"] == dev][0]
    assert rec["token_sha256"] == hashlib.sha256(tok.encode()).hexdigest()
    assert rec["name"] == "甲 iPhone"
    assert tok not in r.stdout
    # 令牌重新登录
    c2, w2, s2 = login(dev, tok)
    assert w2["device_id"] == dev
    c2.close()


def test_pair_code_single_use(host):
    url = ctl({"cmd": "pair.new"})["url"]
    code = pair_code_from_url(url)
    c = Client()
    hello(c, pair_code=code)
    assert c.recv()["type"] == "pair.pending"
    ctl({"cmd": "pair.deny"})
    code1, msgs = c.expect_close()
    assert code1 == 4003 and msgs[-1]["code"] == "pair_denied"
    c2 = Client()
    hello(c2, pair_code=code)
    code2, msgs2 = c2.expect_close()
    assert code2 == 4003 and msgs2[-1]["code"] == "pair_code_invalid"


def test_new_code_invalidates_old(host):
    old = pair_code_from_url(ctl({"cmd": "pair.new"})["url"])
    new = pair_code_from_url(ctl({"cmd": "pair.new"})["url"])
    assert old != new
    c = Client()
    hello(c, pair_code=old)
    code, msgs = c.expect_close()
    assert code == 4003 and msgs[-1]["code"] == "pair_code_invalid"
    # 新码仍可用
    c2 = Client()
    hello(c2, pair_code=new)
    assert c2.recv()["type"] == "pair.pending"
    ctl({"cmd": "pair.deny"})
    c2.expect_close()


def test_pair_code_expires(host):
    code = pair_code_from_url(ctl({"cmd": "pair.new"})["url"])
    time.sleep(PAIR_CODE_SEC + 1.5)
    c = Client()
    hello(c, pair_code=code)
    cc, msgs = c.expect_close()
    assert cc == 4003 and msgs[-1]["code"] == "pair_code_invalid"


def test_pair_confirm_timeout_4008(host):
    code = pair_code_from_url(ctl({"cmd": "pair.new"})["url"])
    c = Client()
    hello(c, pair_code=code)
    assert c.recv()["type"] == "pair.pending"
    assert ctl({"cmd": "status"})["pending_pair"] is True
    t0 = time.time()
    cc, msgs = c.expect_close(timeout=PAIR_CONFIRM_SEC + 5)
    assert cc == 4008 and msgs[-1]["code"] == "pair_timeout"
    assert PAIR_CONFIRM_SEC - 1 <= time.time() - t0 <= PAIR_CONFIRM_SEC + 3
    assert ctl({"cmd": "status"})["pending_pair"] is False
    # 超时后再 approve 没有效果
    out = ctl({"cmd": "pair.approve"}, expect_ok=False)
    assert out.get("ok") is False


def test_bad_token_and_unknown_device(host):
    c, dev, tok, _, _ = pair()
    c.close()
    bad = tok[:-1] + ("A" if tok[-1] != "A" else "B")
    for d, t in [(dev, bad), ("d_nosuchdevice", tok), (dev, "")]:
        x = Client()
        hello(x, device_id=d, token=t)
        cc, msgs = x.expect_close()
        assert cc == 4003, (d, t, cc)
        assert msgs[-1]["code"] in ("auth_failed", "need_pair"), msgs


def test_token_not_in_log(host):
    c, dev, tok, _, _ = pair()
    c.close()
    url = ctl({"cmd": "pair.new"})["url"]
    code = pair_code_from_url(url)
    time.sleep(0.5)
    sha = hashlib.sha256(tok.encode()).hexdigest()
    r = ssh(f"cat {DATA}/pocketdeck.log {LOG} 2>/dev/null; ls -R {DATA}")
    for secret in (tok, sha, code):
        assert secret not in r.stdout, "日志或文件名里出现了令牌、令牌哈希或配对码"
    # 日志要记成功路径
    assert r.stdout.count("\n") > 3


def test_devices_and_revoke(host):
    c, dev, tok, _, _ = pair(name="将被撤销")
    devs = ctl({"cmd": "devices"})
    assert tok not in json.dumps(devs)
    lst = devs.get("devices", devs)
    assert any(d.get("device_id") == dev for d in lst)
    ctl({"cmd": "revoke", "device_id": dev})
    cc, msgs = c.expect_close(timeout=4)
    assert cc == 4003 and msgs[-1]["code"] == "revoked"
    x = Client()
    hello(x, device_id=dev, token=tok)
    cc2, msgs2 = x.expect_close()
    assert cc2 == 4003 and msgs2[-1]["code"] == "auth_failed"
    lst = ctl({"cmd": "devices"})
    assert dev not in json.dumps(lst)


def test_status_shape(host):
    st = ctl({"cmd": "status"})
    for k, t in [("ax", bool), ("lan", bool), ("port", int), ("devices", int), ("connections", int),
                 ("injector", str), ("pending_pair", bool)]:
        assert isinstance(st[k], t), (k, st.get(k))
    assert st["injector"] == "record"
    assert "lease" in st


def test_connections_count(host):
    before = ctl({"cmd": "status"})["connections"]
    c, dev, tok, _, _ = pair()
    c2, _, _ = login(dev, tok)
    time.sleep(0.3)
    assert ctl({"cmd": "status"})["connections"] == before + 2
    c.close()
    c2.close()
    time.sleep(0.8)
    assert ctl({"cmd": "status"})["connections"] == before


def test_ctl_exit_code_on_error(host):
    out = ctl({"cmd": "no-such-command"}, expect_ok=False)
    assert out["ok"] is False
