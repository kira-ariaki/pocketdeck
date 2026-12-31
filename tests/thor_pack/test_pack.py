"""Thor 包：在一台 Mac 的登录会话里用 launchd 真起一遍。

用包里的两份 plist，只换标签、程序路径，再加测试用的数据目录、端口、record 注入器。
测试标签、端口 28630、/tmp/pd-pack-test；不碰正式实例（8470）。
PD_MAC：ssh 主机别名。PD_PACK：那台 Mac 上 thor/build/pack 的绝对路径。PD_CERT：签名证书的 SHA-1（thor/pack/signing.sh 的 init 会打印）。
"""
import json
import os
import plistlib
import re
import shlex
import subprocess
import time

import pytest

MAC = os.environ["PD_MAC"]
PACK = os.environ["PD_PACK"]
ROOT = f"{PACK}/PocketDeck"
WORK = "/tmp/pd-pack-test"
DATA = f"{WORK}/data"
PORT = 28630
LABEL = {"host": "me.ariaki.pocketdeck.packtest.host", "shell": "me.ariaki.pocketdeck.packtest.thor"}
PLIST = {"host": "me.ariaki.pocketdeck.host.plist", "shell": "me.ariaki.pocketdeck.thor.plist"}
INSTALLED = "/Library/PocketDeck/"
IDENT = {"PocketDeck": "me.ariaki.pocketdeck", "PocketDeckThor": "me.ariaki.pocketdeck.thor"}
CERT = os.environ["PD_CERT"].lower()


def ssh(cmd, check=True, stdin=None):
    r = subprocess.run(["ssh", "-o", "BatchMode=yes", MAC, f"bash -c {shlex.quote(cmd)}"], capture_output=True, text=True, timeout=90, input=stdin)
    if check and r.returncode:
        raise RuntimeError(f"rc={r.returncode}: {cmd}\n{r.stdout}\n{r.stderr}")
    return r


UID = ssh("id -u").stdout.strip()


def shipped(which):
    return plistlib.loads(ssh(f"cat {PACK}/LaunchAgents/{PLIST[which]}").stdout.encode())


def install(which, **env):
    p = shipped(which)
    p["Label"] = LABEL[which]
    p["ProgramArguments"] = [a.replace(INSTALLED, ROOT + "/") for a in p["ProgramArguments"]]
    p.pop("AssociatedBundleIdentifiers", None)
    e = p.setdefault("EnvironmentVariables", {})
    e.update({"PD_DATA_DIR": DATA, "PD_PORT": str(PORT), "PD_CERT_PORT": str(PORT - 1), "PD_INJECTOR": "record", "PD_NO_UI": "1"}, **env)
    ssh(f"mkdir -p {WORK}; cat > {WORK}/{which}.plist", stdin=plistlib.dumps(p).decode())


def load(which):
    ssh(f"launchctl bootstrap gui/{UID} {WORK}/{which}.plist")


def unload(which):
    ssh(f"launchctl bootout gui/{UID}/{LABEL[which]} 2>/dev/null; "
        f"for i in $(seq 50); do launchctl print gui/{UID}/{LABEL[which]} >/dev/null 2>&1 || break; sleep 0.2; done", check=False)


def pid(which):
    m = re.search(r"^\tpid = (\d+)", ssh(f"launchctl print gui/{UID}/{LABEL[which]}", check=False).stdout, re.M)
    return int(m.group(1)) if m else None


def status():
    r = ssh(f"PD_DATA_DIR={DATA} {ROOT}/PocketDeck.app/Contents/MacOS/PocketDeck ctl '{{\"cmd\":\"status\"}}'", check=False)
    return json.loads(r.stdout) if r.stdout.startswith("{") else {}


def health(root=ROOT):
    return ssh(f"PD_DATA_DIR={DATA} PD_HEALTH_ROOT={root} PD_HEALTH_LABELS='{LABEL['host']} {LABEL['shell']}' sh {ROOT}/health.sh", check=False)


def until(f, secs, what):
    end = time.time() + secs
    while time.time() < end:
        v = f()
        if v:
            return v
        time.sleep(0.5)
    raise AssertionError(f"等 {secs} 秒没等到：{what}\n{health().stdout}")


def linked():
    return status().get("local_connected")


@pytest.fixture
def clean():
    for w in LABEL:
        unload(w)
    ssh(f"rm -rf {WORK}")
    for w in LABEL:
        install(w)
    yield
    for w in LABEL:
        unload(w)
    ssh(f"rm -rf {WORK}")


def test_package_contents():
    """清单对得上；路径长度在内核的范围内；没有密钥、令牌；plist 指向包里真有的文件"""
    out = ssh(f"cd {PACK} && shasum -a 256 -c --quiet SHA256SUMS && find . -type f | sort && find . -type l").stdout.split()
    files = [f[2:] for f in out if f != "./SHA256SUMS"]
    listed = [l.split("  ", 1)[1] for l in ssh(f"cat {PACK}/SHA256SUMS").stdout.splitlines()]
    assert sorted(files) == sorted(listed)
    for f in files:
        assert 17 <= len("/Library/" + f) < 160, f
        assert not re.search(r"\.(p12|key|pem|crt|pass|sock)$|devices\.json|settings\.json", f), f
    assert ssh(f"grep -rlaE 'BEGIN [A-Z ]*PRIVATE KEY|token_sha256\" *:' {PACK}", check=False).stdout == ""
    for w in PLIST:
        p = shipped(w)
        exe = p["ProgramArguments"][0]
        assert exe.startswith(INSTALLED) and exe.replace("/Library/", "", 1) in files
        assert p["RunAtLoad"] is True and p["KeepAlive"] == {"SuccessfulExit": False} and p["ThrottleInterval"] >= 5
        assert p["LimitLoadToSessionType"] == "Aqua"
    assert shipped("host")["EnvironmentVariables"] == {"PD_LAN": "0", "PD_NO_RTC": "1", "PD_PAD": "1", "PD_AYN_KEY": "1"}


def test_binaries():
    """签名有效、固定证书、4K 页；只链系统库；最低系统版本不高于 27.3；没有编译机的路径"""
    for n in ["PocketDeck", "PocketDeckThor"]:
        app, b = f"{ROOT}/{n}.app", f"{ROOT}/{n}.app/Contents/MacOS/{n}"
        ssh(f"codesign --verify --strict {app}")
        d = ssh(f"codesign -dvvvv {app} 2>&1").stdout
        assert "Page size=4096" in d, d
        assert "Signature=adhoc" not in d and "TeamIdentifier=not set" in d, d
        dr = ssh(f"codesign -d -r- {app} 2>/dev/null").stdout
        assert f'designated => identifier "{IDENT[n]}" and certificate leaf = H"{CERT}"' in dr, dr
        libs = [l.split()[0] for l in ssh(f"otool -L {b}").stdout.splitlines()[1:]]
        assert libs and all(l.startswith(("/usr/lib/", "/System/Library/Frameworks/")) for l in libs), libs
        load_cmds = ssh(f"otool -l {b}").stdout
        assert float(re.search(r"minos (\d+\.\d+)", load_cmds).group(1)) <= 27.3
        assert not re.search(r"path /(Applications|var|Users|private)", load_cmds)
        assert ssh(f"lipo -archs {b}").stdout.strip() == "arm64"


@pytest.mark.parametrize("order", [("host", "shell"), ("shell", "host")])
def test_start_order(clean, order):
    load(order[0])
    time.sleep(5)
    if order[0] == "shell":
        assert pid("shell"), "Host 不在时壳要等着，不能退出"
    load(order[1])
    until(linked, 25, "壳连上 Host")
    st = status()
    assert (st["lan"], st["injector"], st["devices"], st["connections"]) == (False, "record", 1, 1), st
    assert ssh(f"stat -f %Lp {DATA} {DATA}/tls {DATA}/control.sock {DATA}/thor-state.json").stdout.split() == ["700", "700", "600", "600"]
    listen = ssh(f"lsof -nP -a -p {pid('host')} -iTCP -sTCP:LISTEN | tail -n +2").stdout
    assert re.findall(r"TCP (\S+)", listen) == [f"127.0.0.1:{PORT}"], listen


def test_crash_restart(clean):
    load("host"); load("shell")
    until(linked, 25, "先连上")
    for w in ["host", "shell"]:
        old = pid(w)
        ssh(f"kill -SEGV {old}")
        until(lambda: pid(w) not in (None, old), 25, f"{w} 被重新拉起")
        until(linked, 30, f"{w} 崩溃后重新连上")
    assert status()["devices"] == 1, "本机壳只留一条记录"
    # 正常退出不拉起来（菜单里的「退出」要管用）
    ssh(f"PD_DATA_DIR={DATA} {ROOT}/PocketDeck.app/Contents/MacOS/PocketDeck ctl '{{\"cmd\":\"quit\"}}'")
    time.sleep(13)
    assert pid("host") is None


def test_health(clean):
    r = health()
    assert r.returncode == 1 and "host: job not loaded" in r.stdout and "host does not answer" in r.stdout, r.stdout
    load("shell"); load("host")
    until(linked, 25, "连上")
    time.sleep(6)                       # 壳每 5 秒写一次状态
    r = health()
    assert re.search(r"^host: running, pid \d+", r.stdout, re.M) and re.search(r"^shell: running, pid \d+", r.stdout, re.M), r.stdout
    assert "shell connected to host: yes" in r.stdout
    assert re.search(r"^accessibility: (granted|NOT granted)", r.stdout, re.M)
    assert "panel: not shown" in r.stdout and r.returncode == 1, "测试机没有下屏"
    # 换成 Thor 上该有的样子：壳只在自己的状态变化时才重写这个文件
    st = json.loads(ssh(f"cat {DATA}/thor-state.json").stdout)
    good = dict(st, panel=[340, -1080, 1240, 1080], display="UniXNU Bottom Display id=2 B", display_main=False, covers=True,
                screens=[{"id": 1, "uuid": "A", "name": "Built-in Display", "main": True, "frame": [0, 0, 1920, 1080]},
                         {"id": 2, "uuid": "B", "name": "UniXNU Bottom Display", "main": False, "frame": [340, -1080, 1240, 1080]}])
    secret = "Ab3_" * 11
    ssh(f"cat > {DATA}/thor-state.json", stdin=json.dumps(good))
    ssh(f"cat >> {DATA}/pocketdeck.log", stdin=f'2026-12-23 00:00:00.000 test failed: {secret} "某人的 iPhone"\n')
    r = health()
    assert "panel: frame [340,-1080,1240,1080] on UniXNU Bottom Display id=2 B" in r.stdout, r.stdout
    assert "display: UniXNU Bottom Display id=2 B main=false" in r.stdout
    problems = re.search(r"^result: (.*)$", r.stdout, re.M).group(1)
    ax = status()["ax"]
    assert problems == ("OK" if ax else "PROBLEM: accessibility not granted"), r.stdout
    assert r.returncode == (0 if ax else 1)
    # 全好的样子：测试机上没有辅助功能授权，用一个假的 ctl 回答顶替
    fake = f"{WORK}/fake"
    ssh(f"mkdir -p {fake}; cp -R {ROOT}/. {fake}/; cat > {fake}/PocketDeck.app/Contents/MacOS/PocketDeck",
        stdin='#!/bin/sh\necho \'{"ok":true,"ax":true,"local_connected":true,"lan":false,"injector":"post","port":8470}\'\n')
    f = health(fake)
    assert f.returncode == 0 and "accessibility: granted" in f.stdout and f.stdout.endswith("result: OK\n"), f.stdout
    # 不带秘密：令牌样的长串、引号里的设备名、库里的哈希
    assert "last error (host): 2026-12-23 00:00:00.000 test failed: [cut]" in r.stdout
    dev = json.loads(ssh(f"cat {DATA}/devices.json").stdout)[0]
    for s in [secret, "某人的", dev["token_sha256"], dev["device_id"]]:
        assert s not in r.stdout
    # 面板盖在主屏上、没盖满，都要报
    for k, v, msg in [("display_main", True, "panel is on the main display"), ("covers", False, "panel does not cover its display")]:
        ssh(f"cat > {DATA}/thor-state.json", stdin=json.dumps(dict(good, **{k: v})))
        assert msg in health().stdout
    # 壳死了，旧的状态文件不能当真
    unload("shell")
    r = health()
    assert "panel: unknown" in r.stdout and "shell not connected" in r.stdout, r.stdout

