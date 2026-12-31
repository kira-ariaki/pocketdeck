"""protocol §13：mon.subscribe、volume.set，以及老客户端不受影响。
结构体按 thor-control/docs/telemetry.md 的偏移表在这里手工拼，不用 Host 的代码。"""
import base64
import struct
import time

import pytest

from conftest import DATA, ctl, events_since, fetch_ca, mark, pair, ssh, start_host, stop_host

FILE = f"{DATA}-tele.bin"
BITS = ("THERMAL_SAMPLES THERMAL_LEVEL THERMAL_FLOOR CPU_LOAD LOAD_LEVEL LOAD_TEMP GPU_STAGE GPU_OPP GPU_BW GPU_CLOCK GPU_DCVS GPU_BUSY "
        "GPU_BUSY_SAMPLES GPU_HW_BUSY GPU_RESTARTS FAN_STATE FAN_MODE FAN_FLAGS FAN_DUTY FAN_RPM FAN_LEVEL FAN_FAILSAFE FAN_START "
        "GUARD_STATE GUARD_FIRED GUARD_FAN GUARD_HOT GUARD_MAX TOP_SWAPS TOP_FPS TOP_INTERVALS TOP_P50 TOP_P90 TOP_P99 TOP_MAX "
        "SECOND_STATE SECOND_SWAPS SECOND_COPIES SECOND_FPS SECOND_WINDOW SECOND_INTERVALS SECOND_P50 SECOND_P90 SECOND_MAX "
        "SECOND_RETIRE_AVG SECOND_RETIRE_MAX BOTTOM_BLIT_FPS BAT_LEVEL BAT_VOLTAGE BAT_CURRENT BAT_TEMP BAT_STATUS BAT_CHARGING BAT_AGE "
        "USB_ONLINE USB_VOLTAGE USB_CURRENT BAT_POWER USB_POWER SYS_POWER_EST SYS_POWER_BASIS").split()
# 偏移 → (格式, 值)
FIELDS = {152: ("<3I", (1555200, 1920000, 2476800)), 164: ("<3I", (2016000, 2803200, 2956800)), 252: ("<I", (1,)), 280: ("<I", (475000,)),
          288: ("<I", (425,)), 312: ("<2I", (51, 4000)), 340: ("<I", (0,)), 356: ("<2I", (590, 117)), 364: ("<4I", (16700, 17900, 30000, 33400)),
          392: ("<5I", (10, 240, 38, 52, 96)), 424: ("<I", (64,)), 432: ("<I", (0,)), 440: ("<2I", (0, 1)),
          640: ("<6i", (61000, 62000, 70500, 58000, 55250, 48000)), 732: ("<3i", (3912, -1610, 3125)), 760: ("<i", (6300,))}


def telemetry(clear=(), version=1, magic=0x544C4554):
    b = bytearray(768)
    valid = sum(1 << i for i, n in enumerate(BITS) if n not in clear)
    struct.pack_into("<4I3Q3I", b, 0, magic, version, 768, 1, 100000, valid, 0, 0x3F, 0, 0xFFFFFF)
    for off, (fmt, v) in FIELDS.items():
        struct.pack_into(fmt, b, off, *v)
    return bytes(b)


def put(raw):
    if raw is None:
        ssh(f"rm -f {FILE}")
    else:
        ssh(f"echo {base64.b64encode(raw).decode()} | base64 -D > {FILE}.t && mv {FILE}.t {FILE}")


@pytest.fixture(scope="module", autouse=True)
def mon_host():
    stop_host()
    put(None)
    start_host({"PD_TELEMETRY_FILE": FILE})
    fetch_ca()
    yield
    put(None)
    stop_host()
    start_host()
    fetch_ca()


@pytest.fixture
def dev():
    c, d, t, _, _ = pair()
    yield c, d, t
    c.close()


def fresh(c, secs=0.0):
    """跳过已经在路上的，拿 secs 秒之后的下一条"""
    c.drain(secs)
    return c.recv_type("mon", timeout=3)


def test_plain_mac_has_null_not_zero(dev):
    c, _, _ = dev
    c.send(type="mon.subscribe", on=True)
    m = c.recv_type("mon", timeout=3)
    assert set(m) == {"type", "platform", "telemetry", "ts", "cpu", "cores", "clocks", "mem", "net", "thermal", "throttle", "temps", "gpu",
                      "fan", "pace", "battery", "power", "volume", "pending", "missing"}
    assert m["telemetry"] == "absent" and m["platform"] == "mac" and m["missing"] == [] and m["pending"] == []
    for k in ("clocks", "throttle", "temps", "gpu", "fan", "power"):
        assert m[k] is None, k
    assert m["pace"] == {"top": None, "bottom": None}
    assert 0 <= m["cpu"] <= 1 and len(m["cores"]) > 1 and m["thermal"] in (0, 1, 2, 3)
    assert 0 < m["mem"]["used"] <= m["mem"]["total"] and m["mem"]["compressed"] >= 0


def test_telemetry_values(dev):
    c, _, _ = dev
    put(telemetry())
    c.send(type="mon.subscribe", on=True)
    m = c.recv_type("mon", timeout=3)
    assert m["platform"] == "thor" and m["telemetry"] == "ok" and m["missing"] == []
    assert m["clocks"] == [{"mhz": 1555, "vote_mhz": 2016}, {"mhz": 1920, "vote_mhz": 2803}, {"mhz": 2477, "vote_mhz": 2957}]
    assert [t["c"] for t in m["temps"]] == [61, 62, 70.5, 58, 55.3, 48]
    assert m["gpu"] == {"busy_est": 0.425, "vote_mhz": 475}
    assert m["fan"] == {"rpm": 4000, "duty": 20, "never_started": False}
    assert m["throttle"] == 1
    t, b = m["pace"]["top"], m["pace"]["bottom"]
    assert (t["fps"], t["p50"], t["p90"], t["max"], t["window_s"], t["still"]) == (59, 16.7, 17.9, 33.4, 2, False)
    assert (b["fps"], b["p50"], b["p90"], b["max"], b["window_s"], b["still"]) == (24, 38, 52, 96, 10, False)
    assert m["battery"] == {"pct": 64, "charging": False, "external": False, "mv": 3912, "ma": -1610, "temp": 31.25}
    assert m["power"] == {"est_w": 6.3, "basis": "battery"}

    put(telemetry(clear=("FAN_RPM", "BAT_TEMP", "SYS_POWER_EST")))
    m = fresh(c, 1.5)
    assert m["fan"]["rpm"] is None and m["battery"]["temp"] is None and m["power"] is None
    assert set(m["missing"]) == {"fan_rpm", "bat_temp", "power"}
    for bad in (telemetry(version=2), telemetry(magic=1), telemetry()[:700]):
        put(bad)
        m = fresh(c, 1.5)
        assert m["telemetry"] == "refused" and m["temps"] is None and m["fan"] is None and "temps" in m["missing"]
    put(None)


def test_reads_only_while_subscribed(dev):
    c, _, _ = dev
    time.sleep(1.2)
    st = ctl({"cmd": "monitor"})
    assert st["active"] is False and st["subscribers"] == 0
    n = st["reads"]
    time.sleep(2.5)
    assert ctl({"cmd": "monitor"})["reads"] == n
    c.send(type="mon.subscribe", on=True)
    time.sleep(2.6)
    st = ctl({"cmd": "monitor"})
    assert st["active"] and st["subscribers"] == 1 and 2 <= st["reads"] - n <= 4
    c.send(type="mon.subscribe", on=False)
    c.drain(0.5)
    n = ctl({"cmd": "monitor"})["reads"]
    with pytest.raises(TimeoutError):
        c.recv_type("mon", timeout=2.5)
    assert ctl({"cmd": "monitor"})["reads"] == n
    # 不退订直接掉线也要停
    c.send(type="mon.subscribe", on=True)
    c.recv_type("mon", timeout=3)
    c.abort()
    time.sleep(1.0)
    assert ctl({"cmd": "monitor"})["active"] is False


def test_old_client_sees_nothing_new():
    """老客户端：只发 v1 的消息。别的设备在用新功能时，它收到的种类和 sys 的字段都不变，也不会引起遥测读取。"""
    old, _, _, w, snap = pair("old")
    try:
        assert set(w) == {"type", "device_id", "scopes", "host", "lease"}
        assert set(snap) == {"type", "rev", "context", "strip", "deck", "apps"}
        n = ctl({"cmd": "monitor"})["reads"]
        old.send(type="sys.subscribe", on=True)
        got = old.drain(3.0)
        assert ctl({"cmd": "monitor"})["reads"] == n
        new, _, _, _, _ = pair("new")
        try:
            new.send(type="mon.subscribe", on=True)
            new.recv_type("mon", timeout=3)
            got += old.drain(3.0)
        finally:
            new.close()
        assert {m["type"] for m in got} <= {"sys", "panel.patch", "host.status", "lease"}, got
        sys = [m for m in got if m["type"] == "sys"]
        assert sys and all(set(m) == {"type", "cpu", "mem_used", "mem_total", "battery", "temp", "ts"} for m in sys)
        old.send(type="input.text", s="x")
        assert not [m for m in old.drain(0.5) if m["type"] == "error"]
    finally:
        old.close()


def test_volume_set_recorded_and_clamped(dev):
    c, d, _ = dev
    n = mark()
    for v in (0.25, 7, -1):
        c.send(type="volume.set", level=v)
    ev = events_since(n, d)
    assert [(e["kind"], e["level"]) for e in ev] == [("volume", 0.25), ("volume", 1), ("volume", 0)]


@pytest.mark.parametrize("m", [{"type": "mon.subscribe"}, {"type": "mon.subscribe", "on": 1}, {"type": "volume.set", "level": "1"}])
def test_bad_fields_close(m):
    c, _, _, _, _ = pair()
    c.send(**m)
    code, msgs = c.expect_close()
    assert code == 4000 and any(x.get("code") == "protocol" for x in msgs)
