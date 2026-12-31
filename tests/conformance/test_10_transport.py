"""protocol §1 传输、§9 证书。"""
import datetime
import socket
import ssl
import time
import urllib.request

import pytest
from cryptography import x509
from cryptography.hazmat.primitives import hashes
from cryptography.x509.oid import ExtendedKeyUsageOID

from conftest import (CA_LOCAL, CERT_PORT, HOST, PORT, Client, InvalidStatus, ssl_ctx, ssh, DATA, hello)


def raw_https(path, host_header=None):
    ctx = ssl_ctx()
    with socket.create_connection((HOST, PORT), timeout=5) as s:
        with ctx.wrap_socket(s, server_hostname=HOST) as t:
            hh = host_header or f"{HOST}:{PORT}"
            t.sendall(f"GET {path} HTTP/1.1\r\nHost: {hh}\r\nConnection: close\r\n\r\n".encode())
            buf = b""
            t.settimeout(5)
            try:
                while True:
                    d = t.recv(65536)
                    if not d:
                        break
                    buf += d
            except (socket.timeout, ssl.SSLError):
                pass
    head, _, body = buf.partition(b"\r\n\r\n")
    lines = head.decode("latin1").split("\r\n")
    status = int(lines[0].split()[1])
    headers = {}
    for ln in lines[1:]:
        k, _, v = ln.partition(":")
        headers[k.strip().lower()] = v.strip()
    return status, headers, body


def test_index_over_verified_tls(host):
    # 证书必须能被 Host 自己的根证书验证通过（不许跳过校验）
    status, headers, body = raw_https("/")
    assert status == 200
    assert b"<html" in body.lower() or b"<!doctype" in body.lower()
    csp = headers.get("content-security-policy", "")
    for part in ["default-src 'self'", "frame-ancestors 'none'", "script-src 'self'", "connect-src 'self' wss:"]:
        assert part in csp, csp
    assert headers.get("x-content-type-options") == "nosniff"
    assert headers.get("referrer-policy") == "no-referrer"
    assert "no-store" in headers.get("cache-control", "")


def test_missing_file_404(host):
    status, _, _ = raw_https("/definitely-not-here-7d1f.js")
    assert status == 404


# Host 不提供任何文件，只有 "/" 一页；这些路径都要 404
DEEP = "/.." * 24
@pytest.mark.parametrize("path,marker", [
    ("/../keycodes.json", b'"modifiers"'),
    ("/%2e%2e/keycodes.json", b'"modifiers"'),
    ("/..%2fkeycodes.json", b'"modifiers"'),
    ("/x/../../keycodes.json", b'"modifiers"'),
    ("/../../Info.plist", b"CFBundleIdentifier"),
    (DEEP + "/etc/passwd", b"root:"),
    (DEEP.replace("..", "%2e%2e") + "/etc/passwd", b"root:"),
    (DEEP + "/tmp/pd-conf-28470/tls/ca.key", b"PRIVATE KEY"),
    (DEEP + "/tmp/pd-conf-28470/devices.json", b"token_sha256"),
    ("/.hidden", b""),
])
def test_no_path_traversal(host, path, marker):
    status, _, body = raw_https(path)
    assert status == 404, (path, status, body[:80])
    if marker:
        assert marker not in body


def test_server_cert_properties(host):
    ctx = ssl_ctx()
    with socket.create_connection((HOST, PORT), timeout=5) as s:
        with ctx.wrap_socket(s, server_hostname=HOST) as t:
            der = t.getpeercert(binary_form=True)
    cert = x509.load_der_x509_certificate(der)
    san = cert.extensions.get_extension_for_class(x509.SubjectAlternativeName).value
    ips = [str(i) for i in san.get_values_for_type(x509.IPAddress)]
    dns = san.get_values_for_type(x509.DNSName)
    assert HOST in ips, ips
    assert "127.0.0.1" in ips, ips
    assert "localhost" in dns, dns
    assert any(d.endswith(".local") for d in dns), dns
    eku = cert.extensions.get_extension_for_class(x509.ExtendedKeyUsage).value
    assert ExtendedKeyUsageOID.SERVER_AUTH in list(eku)
    bc = cert.extensions.get_extension_for_class(x509.BasicConstraints).value
    assert bc.ca is False
    assert isinstance(cert.signature_hash_algorithm, hashes.SHA256)
    assert cert.public_key().key_size >= 2048
    days = (cert.not_valid_after_utc - cert.not_valid_before_utc).days
    assert days <= 397, days
    assert cert.not_valid_after_utc > datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(days=30)


def test_ca_cert_properties(host):
    ca = x509.load_pem_x509_certificate(open(CA_LOCAL, "rb").read())
    bc = ca.extensions.get_extension_for_class(x509.BasicConstraints).value
    assert bc.ca is True
    years = (ca.not_valid_after_utc - ca.not_valid_before_utc).days / 365
    assert 9 <= years <= 11


def test_cert_install_port(host):
    base = f"http://{HOST}:{CERT_PORT}"
    with urllib.request.urlopen(base + "/", timeout=5) as r:
        assert r.status == 200
        page = r.read().decode("utf-8", "replace")
    assert "Certificate Trust Settings" in page
    with urllib.request.urlopen(base + "/PocketDeck-CA.crt", timeout=5) as r:
        der = r.read()
    ca_local = x509.load_pem_x509_certificate(open(CA_LOCAL, "rb").read())
    assert x509.load_der_x509_certificate(der) == ca_local
    with urllib.request.urlopen(base + "/PocketDeck-CA.mobileconfig", timeout=5) as r:
        mc = r.read()
    assert b"com.apple.security.root" in mc
    import plistlib
    pl = plistlib.loads(mc)
    payload = pl["PayloadContent"][0]
    assert payload["PayloadType"] == "com.apple.security.root"
    assert x509.load_der_x509_certificate(payload["PayloadContent"]) == ca_local


def test_key_files_private(host):
    r = ssh(f"stat -f '%Lp %N' {DATA}/tls/ca.key {DATA}/tls/server.key")
    for ln in r.stdout.strip().splitlines():
        assert ln.split()[0] == "600", ln


@pytest.mark.parametrize("origin", ["https://evil.example", "http://{h}:{p}", "https://{h}:1", "null"])
def test_bad_origin_rejected(host, origin):
    origin = origin.format(h=HOST, p=PORT)
    with pytest.raises(InvalidStatus) as ei:
        Client(origin=origin)
    assert ei.value.response.status_code == 403


def test_no_origin_allowed(host):
    c = Client(origin=None)
    hello(c)
    m = c.recv()
    assert m["type"] == "error" and m["code"] == "need_pair"
    c.close()


def test_oversize_message_closed_1009(host):
    c = Client()
    c.send_raw("x" * (70 * 1024))
    code, _ = c.expect_close()
    assert code == 1009


def test_hello_timeout_4000(host):
    c = Client()
    t0 = time.time()
    code, msgs = c.expect_close(timeout=9)
    assert code == 4000
    assert 4 <= time.time() - t0 <= 8.5
    assert any(m.get("type") == "error" for m in msgs)


def test_first_message_not_hello_4000(host):
    c = Client()
    c.send(type="ping", ts=1)
    code, msgs = c.expect_close()
    assert code == 4000
    assert msgs and msgs[-1]["type"] == "error"


def test_proto_unsupported_4001(host):
    c = Client()
    hello(c, proto=2)
    code, msgs = c.expect_close()
    assert code == 4001
    err = [m for m in msgs if m.get("type") == "error"][0]
    assert err["code"] == "proto_unsupported"
    assert err["supported"] == [1]


def test_need_pair_4003(host):
    c = Client()
    hello(c)
    code, msgs = c.expect_close()
    assert code == 4003
    assert msgs[0]["code"] == "need_pair"
