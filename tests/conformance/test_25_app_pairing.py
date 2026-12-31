"""protocol §4 App 配对链接与 §9 握手证书链。只依据 docs/protocol.md。

App 不装证书描述文件，只认二维码里的根证书指纹：
- `app_url` 形如 pocketdeck://pair?h=<ip:port>&c=<码>&fp=<sha256(ca.crt DER)>
- TLS 握手要把根证书放在链里发出来，App 才能按指纹找到它
"""
import hashlib
import re
import socket
import ssl
import subprocess
import urllib.parse

from conftest import CA_LOCAL, DATA, HOST, PORT, Client, ctl, hello, pair_code_from_url, ssh


def ca_der_sha256():
    pem = open(CA_LOCAL).read()
    der = ssl.PEM_cert_to_DER_cert(pem)
    return hashlib.sha256(der).hexdigest()


def parse_app_url(u):
    p = urllib.parse.urlparse(u)
    assert p.scheme == "pocketdeck" and p.netloc == "pair", u
    q = urllib.parse.parse_qs(p.query)
    return {k: v[0] for k, v in q.items()}


def test_app_url_shape_and_fingerprint(host):
    r = ctl({"cmd": "pair.new"})
    assert "app_url" in r, r
    q = parse_app_url(r["app_url"])
    assert q["h"] == f"{HOST}:{PORT}", q
    assert re.fullmatch(r"[a-z2-7]{26}", q["c"]), q
    # 两种链接里的配对码是同一个
    assert q["c"] == pair_code_from_url(r["url"])
    assert re.fullmatch(r"[0-9a-f]{64}", q["fp"]), q
    assert q["fp"] == ca_der_sha256(), "fp 应等于 tls/ca.crt DER 的 SHA-256"


def test_app_url_code_pairs(host):
    """App 链接里的码能走完配对（与网页链接是同一个码）。"""
    r = ctl({"cmd": "pair.new"})
    code = parse_app_url(r["app_url"])["c"]
    c = Client()
    hello(c, pair_code=code, name="app 链接")
    assert c.recv(timeout=5)["type"] == "pair.pending"
    ctl({"cmd": "pair.approve"})
    ok = c.recv_type("pair.ok", timeout=5, keep=True)
    assert ok["device_id"].startswith("d_")
    c.close()


def test_handshake_sends_root_in_chain(host):
    """握手证书链里要有根证书，且其 DER 的 SHA-256 等于 fp（App 只靠这个认 Host）。"""
    r = ctl({"cmd": "pair.new"})
    fp = parse_app_url(r["app_url"])["fp"]
    out = subprocess.run(
        ["openssl", "s_client", "-connect", f"{HOST}:{PORT}", "-showcerts", "-servername", HOST],
        input="", capture_output=True, text=True, timeout=15).stdout
    pems = re.findall(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", out, re.S)
    assert len(pems) >= 2, f"链里只有 {len(pems)} 张证书"
    fps = [hashlib.sha256(ssl.PEM_cert_to_DER_cert(p)).hexdigest() for p in pems]
    assert fps[0] != fp, "第一张应是服务器证书，不是根证书"
    assert fp in fps[1:], "根证书不在链里"


def test_pinned_root_validates_server(host):
    """只信 fp 对应的那张根证书（不装进系统），服务器证书应能通过校验。"""
    ctx = ssl.create_default_context(cafile=CA_LOCAL)
    ctx.check_hostname = False   # App 按 IP 连，主机名由 SAN 覆盖；这里只验链
    with socket.create_connection((HOST, PORT), timeout=5) as s:
        with ctx.wrap_socket(s, server_hostname=HOST) as t:
            assert t.version() in ("TLSv1.2", "TLSv1.3")


def test_app_url_not_logged(host):
    r = ctl({"cmd": "pair.new"})
    code = parse_app_url(r["app_url"])["c"]
    log = ssh(f"cat {DATA}/pocketdeck.log 2>/dev/null; ls {DATA}").stdout
    assert code not in log
    assert "pocketdeck://" not in log
