"""protocol §18 `lang.set`: English by default, only the shell on this Mac may change it, the choice survives a restart."""
import json
import re
import time

from conftest import DATA, ctl, login, pair, ssh, start_host, stop_host

CJK = re.compile(r"[\u4e00-\u9fff]")


def lang(c, code, seq):
    c.send(type="lang.set", lang=code, seq=seq, ts=int(time.time() * 1000))


def texts(p):
    return [p["deck"]["title"]] + [i["label"] for i in p["strip"] + p["deck"]["items"]]


def saved():
    return json.loads(ssh(f"cat {DATA}/settings.json").stdout).get("language")


def test_language(host):
    r = ctl({"cmd": "pair.local", "name": "shell"})
    shell, _, snap = login(r["device_id"], r["token"])
    phone, _, _, _, _ = pair(name="phone")
    try:
        assert not CJK.search("".join(texts(snap))), "English by default"
        shell.drain()
        phone.drain()

        lang(phone, "zh-Hans", 1)
        assert not [m for m in shell.drain(1) if m["type"] == "panel.patch"], "a phone must not change the language"

        lang(shell, "xx", 1)
        assert not [m for m in shell.drain(1) if m["type"] == "panel.patch"], "unknown language"

        lang(shell, "zh-Hans", 2)
        assert CJK.search("".join(texts(shell.recv_type("panel.patch")["set"])))
        assert CJK.search("".join(texts(phone.recv_type("panel.patch")["set"]))), "every client gets the new labels"
        assert saved() == "zh-Hans"
    finally:
        shell.close()
        phone.close()

    stop_host()
    start_host(wipe=False)
    shell, _, snap = login(r["device_id"], r["token"])
    try:
        assert CJK.search("".join(texts(snap))), "kept over a restart"
        shell.drain()
        lang(shell, "en", 1)
        assert not CJK.search("".join(texts(shell.recv_type("panel.patch")["set"])))
        assert saved() == "en"
    finally:
        shell.close()
