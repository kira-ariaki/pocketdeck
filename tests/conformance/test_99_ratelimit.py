"""protocol §4 鉴权失败限流。会封住本机 IP 60 秒，所以单独放在最后。"""
from conftest import Client, ctl, fetch_ca, hello, pair, start_host, stop_host


def test_auth_failure_ratelimit(host):
    # 放在整套测试最后：它会让本机 IP 在 60 秒内被拒。先重启一个干净实例，清掉前面测试累计的失败次数
    stop_host()
    start_host()
    fetch_ca()
    c, dev, tok, _, _ = pair()
    c.close()
    for i in range(10):
        x = Client()
        hello(x, device_id=dev, token="wrong" + str(i))
        cc, msgs = x.expect_close()
        assert msgs[-1]["code"] == "auth_failed", (i, msgs)
    y = Client()
    hello(y, device_id=dev, token=tok)  # 即使令牌正确也拒
    cc, msgs = y.expect_close()
    assert cc == 4003 and msgs[-1]["code"] == "rate_limited", msgs
