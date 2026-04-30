#!/usr/bin/env python3
"""
Security assessment: target network context (public vs private DNS IPs),
ports (incl. DB and object-store ports), TLS probes,
HTTP checks, DNS TXT/CNAME/MX hints (dig), cloud storage URL discovery
(S3, GCS, Azure Blob, DO Spaces, Wasabi, B2, MinIO-compatible),
anonymous probes including S3 ?acl / list-type=2, GCS list, Azure comp=list,
lightweight DB checks (Redis PING, MySQL handshake, Postgres SSLRequest,
HTTP APIs on 9200/5984/7474/9000), response fingerprinting (DB errors, stack
traces), CORS and rate-limit / CDN signals, and light GET probes for common
attacker entry paths (swagger, actuator, .env, graphql, etc.), plus unprotected
sensitive routes (including `/`, `/admin`, `/api/*`, `/metrics`, …) using status
and auth-related response headers.

Outputs structured findings and CSV (columns include CWE and CVE where known;
CVE is populated from Nuclei JSON when present; use --nuclei-tags cve for CVE-tagged templates.
Non-Nuclei rows intentionally leave CVE blank (CWE-only heuristics). Use only on systems you are authorized to test.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import csv
import ipaddress
import json
import re
import warnings
import shutil
import socket
import ssl
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass, field
from datetime import datetime, timezone
from typing import Iterable

# (port, label, risk note)
COMMON_PORTS: list[tuple[int, str, str]] = [
    (21, "FTP", "Cleartext or weak auth; often unnecessary on public internet"),
    (22, "SSH", "Ensure key-only auth, no weak ciphers; brute-force target if exposed"),
    (23, "Telnet", "Cleartext — should not be exposed"),
    (25, "SMTP", "Mail relay / spam risk if misconfigured"),
    (53, "DNS", "Open resolver abuse risk"),
    (80, "HTTP", "Cleartext web — prefer HTTPS with redirect"),
    (110, "POP3", "Often cleartext email"),
    (143, "IMAP", "Email access — prefer TLS"),
    (443, "HTTPS", "Expected for public web"),
    (445, "SMB", "High risk if exposed to internet"),
    (1433, "MSSQL", "Database — must not be public without strict controls"),
    (3306, "MySQL/MariaDB", "Database — must not be public without strict controls"),
    (5432, "PostgreSQL", "Database — must not be public without strict controls"),
    (6379, "Redis", "Often no auth by default — dangerous if public"),
    (27017, "MongoDB", "Must require auth and network isolation"),
    (3389, "RDP", "Brute-force target — use VPN or bastion"),
    (5900, "VNC", "Often weak — avoid public exposure"),
    (8080, "HTTP-alt", "Common dev/proxy port — check for auth and TLS"),
    (8443, "HTTPS-alt", "Common alternate HTTPS"),
    (9200, "Elasticsearch", "Often unauthenticated historically — verify auth"),
    (11211, "Memcached", "Should never be reachable from untrusted networks"),
    (9000, "S3-compatible API (often MinIO)", "Object storage API — must not be public without auth/IAM"),
    (9001, "MinIO Console", "Admin UI — must not be internet-exposed"),
    (4333, "CockroachDB", "SQL database — restrict to private networks"),
    (7474, "Neo4j HTTP", "Graph DB browser/API — restrict network access"),
    (5984, "CouchDB", "HTTP API — enforce auth and network controls"),
]

SECURITY_HEADERS: list[tuple[str, str, str]] = [
    ("Strict-Transport-Security", "CWE-319", "Enforce HTTPS to prevent downgrade and MITM."),
    ("X-Frame-Options", "CWE-1021", "Mitigate clickjacking (prefer CSP frame-ancestors)."),
    ("X-Content-Type-Options", "CWE-79", "Reduce MIME confusion / content sniffing risk."),
    ("Content-Security-Policy", "CWE-79", "Primary defense-in-depth for XSS and injection sinks."),
    ("Referrer-Policy", "CWE-200", "Limit sensitive URL leakage via Referer."),
    ("Permissions-Policy", "CWE-693", "Disable risky browser features by default."),
]

WEAK_CIPHER_SUBSTR = (
    "NULL",
    "EXPORT",
    "RC4",
    "DES-CBC",
    "3DES",
    "MD5",
    "anon",
    "ADH",
    "AECDH",
)

SEVERITY_ORDER = {"critical": 0, "high": 1, "medium": 2, "low": 3, "info": 4}


def _now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _finding(
    fid: str,
    severity: str,
    category: str,
    title: str,
    description: str,
    evidence: str,
    remediation: str,
    cwe: str,
    target: str,
    references: str = "",
    cve: str = "",
) -> dict:
    return {
        "finding_id": fid,
        "severity": severity,
        "category": category,
        "title": title,
        "description": description,
        "evidence": evidence,
        "remediation": remediation,
        "cwe": cwe,
        "cve": (cve or "").strip(),
        "target": target,
        "references": references,
        "detected_at": _now_iso(),
    }


_CVE_ID_RE = re.compile(r"\bCVE-\d{4}-\d{4,10}\b", re.IGNORECASE)


def extract_cves_from_text(text: str) -> list[str]:
    out: list[str] = []
    seen: set[str] = set()
    for m in _CVE_ID_RE.finditer(text or ""):
        v = m.group(0).upper()
        if v not in seen:
            seen.add(v)
            out.append(v)
    return out[:30]


def extract_cves_from_nuclei_obj(obj: dict, raw_json_line: str | None = None) -> str:
    """
    Pull CVE IDs from Nuclei JSONL. Walks all nested strings (metadata varies by nuclei version);
    also scans the raw line in case fields are truncated or non-standard.
    """
    found: list[str] = []
    seen: set[str] = set()

    def push_str(s: str) -> None:
        for v in extract_cves_from_text(s):
            if v not in seen:
                seen.add(v)
                found.append(v)

    nodes = 0
    max_nodes = 1000

    def walk(x: object) -> None:
        nonlocal nodes
        if nodes > max_nodes:
            return
        nodes += 1
        if isinstance(x, str):
            push_str(x)
        elif isinstance(x, dict):
            for v in x.values():
                walk(v)
        elif isinstance(x, list):
            for v in x[:150]:
                walk(v)

    walk(obj)
    if raw_json_line:
        push_str(raw_json_line)
    return ", ".join(found[:25])


def nuclei_cwe_string(obj: dict) -> str:
    """First CWE from Nuclei classification, else generic."""
    info = obj.get("info") or {}
    for clf in (info.get("classification"), obj.get("classification")):
        if not isinstance(clf, dict):
            continue
        raw = clf.get("cwe-id") or clf.get("cwe_id") or clf.get("CWE-ID")
        if isinstance(raw, list) and raw:
            return str(raw[0]) if raw[0] else "CWE-693"
        if isinstance(raw, str) and raw.strip():
            return raw.strip()
    return "CWE-693"


@dataclass
class ScanResult:
    host: str
    tls_port: int
    resolved_ips: list[str] = field(default_factory=list)
    open_ports: list[dict] = field(default_factory=list)
    dns: dict = field(default_factory=dict)
    db_probes: list[dict] = field(default_factory=list)
    web: dict = field(default_factory=dict)
    tls: dict = field(default_factory=dict)
    tls_deprecated: list[dict] = field(default_factory=list)
    findings: list[dict] = field(default_factory=list)
    info: list[str] = field(default_factory=list)
    nuclei_raw: list[str] = field(default_factory=list)
    network: dict = field(default_factory=dict)


def parse_target(target: str) -> tuple[str, str | None, int]:
    t = target.strip()
    if not re.match(r"^[a-zA-Z][a-zA-Z0-9+.-]*://", t):
        t = "https://" + t
    parsed = urllib.parse.urlparse(t)
    host = parsed.hostname
    if not host:
        raise ValueError(f"Could not parse host from: {target!r}")
    scheme = (parsed.scheme or "https").lower()
    netloc = parsed.netloc
    if not netloc and host:
        netloc = host + (f":{parsed.port}" if parsed.port else "")
    base = f"{scheme}://{netloc.split('@')[-1]}"
    if parsed.port and parsed.port not in (80, 443):
        pass  # netloc already includes port
    tls_port = parsed.port or 443
    return host, base, tls_port


def resolve_host(host: str) -> list[str]:
    try:
        infos = socket.getaddrinfo(host, None, type=socket.SOCK_STREAM)
    except socket.gaierror as e:
        raise SystemExit(f"DNS resolution failed for {host!r}: {e}") from e
    ips: list[str] = []
    for fam, _, _, _, sockaddr in infos:
        if fam == socket.AF_INET:
            ips.append(sockaddr[0])
        elif fam == socket.AF_INET6:
            ips.append(sockaddr[0])
    seen: set[str] = set()
    out: list[str] = []
    for ip in ips:
        if ip not in seen:
            seen.add(ip)
            out.append(ip)
    return out


def _classify_ip(ip: str) -> str:
    try:
        addr = ipaddress.ip_address(ip)
    except ValueError:
        return "invalid"
    if addr.is_loopback:
        return "loopback"
    if addr.is_link_local:
        return "link_local"
    if addr.is_private:
        return "private"
    if addr.is_global:
        return "public_internet"
    if addr.is_reserved or addr.is_multicast:
        return "non_public_special"
    return "other"


def _scanner_local_ipv4() -> str | None:
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.settimeout(2.0)
        s.connect(("1.1.1.1", 80))
        lip = s.getsockname()[0]
        s.close()
        return lip
    except OSError:
        return None


def analyze_target_network(resolved_ips: list[str], host: str, target: str) -> tuple[dict, list[dict]]:
    """
    Classify whether DNS points to public vs private space (from DNS data only).
    Adds scanner egress hint (local IPv4 used for outbound) — not your public WAN IP.
    """
    details: dict = {
        "hostname": host,
        "resolved": [],
        "scanner_local_ipv4": _scanner_local_ipv4(),
        "summary": "unknown",
    }
    findings: list[dict] = []
    labels: list[str] = []
    for ip in resolved_ips:
        lab = _classify_ip(ip)
        labels.append(lab)
        details["resolved"].append({"ip": ip, "class": lab})

    has_public = any(x == "public_internet" for x in labels)
    has_private = any(x in ("private", "loopback", "link_local") for x in labels)
    if has_public and has_private:
        details["summary"] = "mixed_public_and_private"
        findings.append(
            _finding(
                "NET-TARGET-MIXED-IPS",
                "medium",
                "network_context",
                "Hostname resolves to both public and private/special IPs",
                "Split-horizon DNS, CDN + origin, or VPN split can cause different clients to see different paths.",
                ", ".join(resolved_ips),
                "Document which networks should reach DB/storage; enforce least exposure on public side.",
                "CWE-200",
                target,
            )
        )
    elif has_public:
        details["summary"] = "public_internet_routable"
        findings.append(
            _finding(
                "NET-TARGET-PUBLIC-IP",
                "info",
                "network_context",
                "Hostname resolves to public Internet–routable address(es)",
                "Services bound on 0.0.0.0 with those IPs in DNS may be reachable from the global Internet unless firewalled.",
                ", ".join(resolved_ips),
                "Restrict DB and object storage to private subnets, security groups, and authenticated access only.",
                "CWE-693",
                target,
            )
        )
    elif has_private or labels:
        details["summary"] = "non_public_addresses_only"
        findings.append(
            _finding(
                "NET-TARGET-NON-PUBLIC-IP",
                "info",
                "network_context",
                "Hostname resolves only to non–globally-routable addresses",
                "Often internal/VPN/localhost; still verify who can route to these IPs (site-to-site, Zero Trust).",
                ", ".join(resolved_ips),
                "Ensure production DBs are not accidentally published on public DNS with NAT.",
                "CWE-200",
                target,
            )
        )

    lip = details.get("scanner_local_ipv4")
    if lip and _classify_ip(lip) in ("private", "loopback", "link_local"):
        findings.append(
            _finding(
                "NET-SCANNER-PRIVATE-LAN",
                "info",
                "network_context",
                "This scan appears to run from a private/LAN source IP",
                "Port reachability and latency differ from an attacker on the raw public Internet; re-test from a bastion or external monitor when needed.",
                f"scanner_local_ipv4={lip}",
                "Use external uptime/security monitors for authoritative public-reachability of DB ports.",
                "CWE-200",
                target,
            )
        )

    return details, findings


def _probe_one_port(host: str, port: int, label: str, note: str, timeout: float) -> dict | None:
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.settimeout(timeout)
    try:
        try:
            ip = socket.getaddrinfo(host, port, socket.AF_INET, socket.SOCK_STREAM)[0][4][0]
        except IndexError:
            ip = host
        if s.connect_ex((ip, port)) == 0:
            return {"port": port, "service": label, "note": note, "checked_ip": ip}
    except OSError:
        pass
    finally:
        s.close()
    return None


def scan_ports(host: str, ports: Iterable[int], timeout: float, workers: int = 32) -> list[dict]:
    jobs = [(p, lbl, n) for p, lbl, n in COMMON_PORTS if p in ports]
    open_list: list[dict] = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as ex:
        futs = [ex.submit(_probe_one_port, host, p, lbl, n, timeout) for p, lbl, n in jobs]
        for fut in concurrent.futures.as_completed(futs):
            row = fut.result()
            if row:
                open_list.append(row)
    open_list.sort(key=lambda x: x["port"])
    return open_list


def check_tls(host: str, port: int, timeout: float) -> dict:
    out: dict = {"host": host, "port": port, "ok": False}
    ctx = ssl.create_default_context()
    try:
        with socket.create_connection((host, port), timeout=timeout) as sock:
            with ctx.wrap_socket(sock, server_hostname=host) as ssock:
                out["ok"] = True
                cert = ssock.getpeercert()
                out["version"] = ssock.version()
                cipher = ssock.cipher()
                if cipher:
                    out["cipher"] = cipher[0]
                    out["cipher_bits"] = cipher[2]
                    for frag in WEAK_CIPHER_SUBSTR:
                        if frag.lower() in cipher[0].lower():
                            out["weak_cipher"] = True
                            out["weak_cipher_detail"] = cipher[0]
                            break
                if cert:
                    not_after = cert.get("notAfter")
                    if not_after:
                        exp = ssl.cert_time_to_seconds(not_after)
                        out["cert_expires"] = datetime.fromtimestamp(exp, tz=timezone.utc).isoformat()
                        days = (exp - datetime.now(timezone.utc).timestamp()) / 86400
                        out["cert_days_remaining"] = round(days, 1)
                        if days < 0:
                            out["cert_problem"] = "EXPIRED"
                        elif days < 14:
                            out["cert_problem"] = "expires_soon"
                    subj = cert.get("subject")
                    if subj:
                        out["subject"] = dict(x[0] for x in subj)
                    san = cert.get("subjectAltName")
                    if san:
                        out["san"] = [x[1] for x in san if x[0].lower() == "dns"]
    except ssl.SSLError as e:
        out["error"] = f"SSL error: {e}"
    except OSError as e:
        out["error"] = f"Connection error: {e}"
    return out


def probe_deprecated_tls(host: str, port: int, timeout: float) -> list[dict]:
    """Detect if server negotiates deprecated TLS 1.0 / 1.1 (client-enforced range)."""
    rows: list[dict] = []
    probes: list[tuple] = []
    if hasattr(ssl, "TLSVersion"):
        probes.append((ssl.TLSVersion.TLSv1, ssl.TLSVersion.TLSv1, "TLSv1.0"))
        probes.append((ssl.TLSVersion.TLSv1_1, ssl.TLSVersion.TLSv1_1, "TLSv1.1"))
    for min_v, max_v, label in probes:
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        ctx.check_hostname = True
        ctx.verify_mode = ssl.CERT_REQUIRED
        ctx.load_default_certs()
        try:
            with warnings.catch_warnings():
                warnings.simplefilter("ignore", category=DeprecationWarning)
                ctx.minimum_version = min_v
                ctx.maximum_version = max_v
        except (ValueError, AttributeError):
            continue
        row: dict = {"protocol": label, "accepted": False}
        try:
            with socket.create_connection((host, port), timeout=timeout) as sock:
                with ctx.wrap_socket(sock, server_hostname=host) as ssock:
                    row["accepted"] = True
                    row["negotiated"] = ssock.version()
                    c = ssock.cipher()
                    if c:
                        row["cipher"] = c[0]
        except (ssl.SSLError, OSError, ValueError):
            pass
        rows.append(row)
    return rows


def grab_ssh_banner(host: str, timeout: float) -> str | None:
    try:
        ip = socket.getaddrinfo(host, 22, socket.AF_INET, socket.SOCK_STREAM)[0][4][0]
    except (IndexError, OSError):
        ip = host
    try:
        with socket.create_connection((ip, 22), timeout=timeout) as s:
            s.settimeout(timeout)
            data = s.recv(256)
            if data:
                return data.decode("utf-8", errors="replace").strip()
    except OSError:
        return None
    return None


def fetch_url(
    url: str,
    timeout: float,
    method: str = "GET",
    follow_redirects: int = 5,
    max_body: int = 4096,
) -> dict:
    result: dict = {
        "url": url,
        "final_url": None,
        "status": None,
        "headers": {},
        "error": None,
        "body_snippet": None,
        "body_for_scan": None,
    }
    current = url
    for _ in range(follow_redirects):
        req = urllib.request.Request(
            current,
            method=method,
            headers={"User-Agent": "SecurityAssessment/1.1 (+internal)"},
        )
        try:
            with urllib.request.urlopen(req, timeout=timeout, context=ssl.create_default_context()) as resp:
                result["status"] = resp.status
                result["final_url"] = resp.geturl()
                result["headers"] = {k.lower(): v for k, v in resp.headers.items()}
                if method.upper() != "HEAD" and max_body > 0:
                    try:
                        raw = resp.read(max_body + 1)
                        text = raw[:max_body].decode("utf-8", errors="replace")
                        result["body_for_scan"] = text
                        result["body_snippet"] = text[:512]
                    except Exception:
                        pass
                return result
        except urllib.error.HTTPError as e:
            result["status"] = e.code
            result["final_url"] = e.geturl()
            result["headers"] = {k.lower(): v for k, v in e.headers.items()} if e.headers else {}
            if method.upper() != "HEAD" and max_body > 0:
                try:
                    raw = (e.read(max_body + 1) or b"")
                    text = raw[:max_body].decode("utf-8", errors="replace")
                    result["body_for_scan"] = text
                    result["body_snippet"] = text[:512]
                except Exception:
                    pass
            if e.code in (301, 302, 303, 307, 308) and e.headers:
                loc = e.headers.get("Location")
                if loc:
                    current = urllib.parse.urljoin(current, loc)
                    continue
            return result
        except urllib.error.URLError as e:
            result["error"] = str(e.reason) if hasattr(e, "reason") else str(e)
            return result
    result["error"] = "too_many_redirects"
    return result


def fetch_url_head(url: str, timeout: float, follow_redirects: int = 3) -> dict:
    return fetch_url(url, timeout, "HEAD", follow_redirects, max_body=0)


def _dig_short(qtype: str, name: str, timeout: float) -> list[str]:
    exe = shutil.which("dig")
    if not exe:
        return []
    try:
        proc = subprocess.run(
            [exe, "+short", qtype, name],
            capture_output=True,
            text=True,
            timeout=max(1.0, timeout),
            check=False,
        )
        lines = [ln.strip().strip('"') for ln in (proc.stdout or "").splitlines() if ln.strip()]
        return lines[:40]
    except (subprocess.TimeoutExpired, OSError):
        return []


def dns_recon(host: str, timeout: float, target: str) -> tuple[dict, list[dict]]:
    """TXT / CNAME / MX via dig when available; flag cloud/storage hints in DNS."""
    details: dict = {"txt": [], "cname": [], "mx": [], "checked_names": [], "dig_available": bool(shutil.which("dig"))}
    findings: list[dict] = []
    names = [host]
    if not host.lower().startswith("www."):
        names.append(f"www.{host}")

    for n in names:
        details["checked_names"].append(n)
        details["txt"].extend([(n, x) for x in _dig_short("TXT", n, timeout)])
        for c in _dig_short("CNAME", n, timeout):
            details["cname"].append((n, c))
        details["mx"].extend([(n, x) for x in _dig_short("MX", n, timeout)])

    blob: str = " ".join(
        [f"{a} {b}" for a, b in details["txt"]]
        + [f"{a} {b}" for a, b in details["cname"]]
        + [f"{a} {b}" for a, b in details["mx"]]
    ).lower()

    hints: list[tuple[str, str, str]] = []
    if "amazonaws.com" in blob or ".s3." in blob or "s3.amazonaws.com" in blob:
        hints.append(
            ("dns_aws", "medium", "DNS references AWS (S3/CloudFront/ELB/etc.) — verify buckets are not public")
        )
    if "cloudfront.net" in blob:
        hints.append(("dns_cloudfront", "low", "DNS references CloudFront distribution"))
    if "googleapis.com" in blob or "googleusercontent.com" in blob or "gcp" in blob:
        hints.append(("dns_google_cloud", "medium", "DNS references Google Cloud / GCS — verify bucket/object IAM"))
    if "blob.core.windows.net" in blob or "azure" in blob:
        hints.append(("dns_azure", "medium", "DNS references Azure storage or services — verify SAS and public access"))
    if "digitaloceanspaces.com" in blob:
        hints.append(("dns_do_spaces", "medium", "DNS references DigitalOcean Spaces — verify bucket ACL"))
    if "fastly" in blob or "akamai" in blob:
        hints.append(("dns_cdn", "info", "DNS references major CDN edge (review origin access)"))

    seen_h: set[str] = set()
    for hid, sev, title in hints:
        if hid in seen_h:
            continue
        seen_h.add(hid)
        findings.append(
            _finding(
                f"DNS-{hid.upper()}",
                sev,
                "dns_reconnaissance",
                title,
                "TXT/CNAME/MX records can disclose infrastructure used for object storage and APIs.",
                blob[:1500],
                "Keep DNS minimal; use split-horizon where appropriate; audit linked cloud resources.",
                "CWE-200",
                target,
            )
        )

    if not details["dig_available"]:
        findings.append(
            _finding(
                "DNS-TOOL-MISSING",
                "info",
                "dns_reconnaissance",
                "dig not found — TXT/CNAME/MX checks skipped",
                "Install BIND dig (brew install bind) for DNS record inspection.",
                host,
                "Install `dig` to enable DNS-based cloud/storage hints.",
                "CWE-200",
                target,
            )
        )
    return details, findings


def _tcp_ip(host: str, port: int, timeout: float) -> str:
    try:
        return socket.getaddrinfo(host, port, socket.AF_INET, socket.SOCK_STREAM)[0][4][0]
    except (IndexError, OSError):
        return host


def probe_redis(ip: str, port: int, timeout: float) -> dict:
    out: dict = {"port": port, "service": "redis", "result": None, "detail": ""}
    try:
        with socket.create_connection((ip, port), timeout=timeout) as s:
            s.settimeout(timeout)
            s.sendall(b"PING\r\n")
            data = s.recv(256)
            if data.startswith(b"+PONG"):
                out["result"] = "unauthenticated_ping"
                out["detail"] = "PING returned +PONG (no AUTH required)"
            elif b"-NOAUTH" in data or b"NOAUTH" in data or b"AUTH" in data.upper():
                out["result"] = "auth_required"
                out["detail"] = data.decode("utf-8", errors="replace")[:200]
            else:
                out["result"] = "unexpected"
                out["detail"] = data.decode("utf-8", errors="replace")[:200]
    except OSError as e:
        out["result"] = "error"
        out["detail"] = str(e)
    return out


def probe_mysql_banner(ip: str, port: int, timeout: float) -> dict:
    out: dict = {"port": port, "service": "mysql", "result": None, "detail": ""}
    try:
        with socket.create_connection((ip, port), timeout=timeout) as s:
            s.settimeout(timeout)
            data = s.recv(4096)
            if len(data) >= 5 and data[4] == 0x0A:
                ver_end = data[5:260].find(b"\x00")
                ver = data[5 : 5 + (ver_end if ver_end > 0 else 80)]
                out["result"] = "handshake_exposed"
                out["detail"] = ver.decode("utf-8", errors="replace")[:120]
            elif data:
                out["result"] = "data_received"
                out["detail"] = data[:120].decode("utf-8", errors="replace")
            else:
                out["result"] = "empty"
    except OSError as e:
        out["result"] = "error"
        out["detail"] = str(e)
    return out


def probe_postgres_ssl(ip: str, port: int, timeout: float) -> dict:
    """Send SSLRequest; 'S' means server speaks TLS on this port (Postgres listening)."""
    out: dict = {"port": port, "service": "postgresql", "result": None, "detail": ""}
    try:
        with socket.create_connection((ip, port), timeout=timeout) as s:
            s.settimeout(timeout)
            s.sendall(b"\x00\x00\x00\x08\x04\xd2\x16/")
            r = s.recv(1)
            if r == b"S":
                out["result"] = "ssl_supported"
                out["detail"] = "PostgreSQL responded to SSLRequest (service reachable)"
            elif r == b"N":
                out["result"] = "no_ssl_negotiation"
                out["detail"] = "PostgreSQL declined SSLRequest (still likely Postgres)"
            elif r:
                out["result"] = "unexpected"
                out["detail"] = r.hex()
    except OSError as e:
        out["result"] = "error"
        out["detail"] = str(e)
    return out


def probe_database_services(host: str, open_ports: list[dict], timeout: float, target: str) -> tuple[list[dict], list[dict]]:
    """Lightweight checks when DB/object HTTP ports are open (authorized testing only)."""
    rows: list[dict] = []
    findings: list[dict] = []
    by_port = {r["port"]: r.get("checked_ip", host) for r in open_ports}

    if 6379 in by_port:
        row = probe_redis(by_port[6379], 6379, timeout)
        row["host"] = host
        rows.append(row)
        if row.get("result") == "unauthenticated_ping":
            findings.append(
                _finding(
                    "DB-REDIS-NO-AUTH",
                    "critical",
                    "database_exposure",
                    "Redis accepts PING without authentication",
                    "Unauthenticated Redis allows data read/write and often RCE via module/config.",
                    f"{host}:6379 -> {row.get('detail', '')}",
                    "Enable requirepass / ACL; bind to private interfaces; disable dangerous commands.",
                    "CWE-306",
                    target,
                    "https://redis.io/docs/management/security/",
                )
            )

    if 3306 in by_port:
        row = probe_mysql_banner(by_port[3306], 3306, timeout)
        row["host"] = host
        rows.append(row)
        if row.get("result") == "handshake_exposed":
            findings.append(
                _finding(
                    "DB-MYSQL-REACHABLE",
                    "high",
                    "database_exposure",
                    "MySQL handshake/version readable from network",
                    "Service is reachable; combine with auth testing in a controlled environment.",
                    f"{host}:3306 version={row.get('detail', '')}",
                    "Firewall; require TLS; strong auth; no public exposure.",
                    "CWE-200",
                    target,
                )
            )

    if 5432 in by_port:
        row = probe_postgres_ssl(by_port[5432], 5432, timeout)
        row["host"] = host
        rows.append(row)
        if row.get("result") in ("ssl_supported", "no_ssl_negotiation"):
            findings.append(
                _finding(
                    "DB-POSTGRES-REACHABLE",
                    "high",
                    "database_exposure",
                    "PostgreSQL protocol responded on TCP 5432",
                    "Database port reachable from scanner network — verify firewall and auth.",
                    f"{host}:5432 {row.get('detail', '')}",
                    "Restrict to VPC; certificate auth or SCRAM; pg_hba.conf hardened.",
                    "CWE-693",
                    target,
                )
            )

    http_db_ports: dict[int, tuple[str, str, str]] = {
        9200: ("Elasticsearch", "/", "cluster_uuid"),
        5984: ("CouchDB", "/", '"couchdb"'),
        7474: ("Neo4j", "/", "neo4j"),
        9000: ("MinIO/S3-API", "/minio/health/live", "ok"),
    }
    for port, (label, path, marker) in http_db_ports.items():
        if port not in by_port:
            continue
        for scheme in ("http", "https"):
            url = f"{scheme}://{host}:{port}{path}"
            r = fetch_url(url, min(timeout, 5.0), "GET", follow_redirects=2, max_body=8192)
            body = (r.get("body_for_scan") or "") + (r.get("body_snippet") or "")
            st = r.get("status")
            if st == 200 and (not marker or marker.lower() in body.lower()):
                rows.append(
                    {
                        "host": host,
                        "port": port,
                        "service": label,
                        "url": url,
                        "status": st,
                        "exposed": True,
                    }
                )
                sev = "critical" if port == 9200 else "high"
                title = f"{label} HTTP interface responded (from this network)"
                if port == 9000:
                    sev = "medium"
                    title = "MinIO/S3-compatible health or API reachable on 9000"
                findings.append(
                    _finding(
                        f"DB-HTTP-{port}",
                        sev,
                        "database_exposure",
                        title,
                        "Unauthenticated cluster or admin API is a common data breach vector.",
                        f"{url} status={st}",
                        "Enable security/authentication; bind to private network; use reverse proxy with auth.",
                        "CWE-306",
                        target,
                    )
                )
                break
        else:
            rows.append({"host": host, "port": port, "service": label, "exposed": False})

    return rows, findings


# --- Cloud storage & secret leak heuristics (responses from YOUR endpoint only) ---

_URL_IN_TEXT = re.compile(
    r"(?:https?://|s3://)(?:[a-zA-Z0-9\-._~%!$&'()*+,;=:@/?#\[\]]{3,2048})",
    re.IGNORECASE,
)

_AWS_KEY = re.compile(r"\b(AKIA[0-9A-Z]{16})\b")

_CONN_STRINGS: list[tuple[str, re.Pattern[str], str]] = [
    ("postgres", re.compile(r"postgres(?:ql)?://[^\s'\"<>]{8,500}", re.I), "Postgres connection URI in page"),
    ("mysql", re.compile(r"mysql://[^\s'\"<>]{8,500}", re.I), "MySQL connection URI in page"),
    ("redis", re.compile(r"redis://[^\s'\"<>]{8,500}", re.I), "Redis URI in page"),
    ("mongodb", re.compile(r"mongodb(?:\+srv)?://[^\s'\"<>]{8,500}", re.I), "MongoDB URI in page"),
]

# JDBC / ADO / env-style DB endpoints (often leaked in config, JS, or error pages)
_DB_URL_PATTERNS: list[tuple[str, str, re.Pattern[str], str]] = [
    ("LEAK-DBURL-JDBC-MYSQL", "mysql", re.compile(r"jdbc:mysql://[^\s'\"<>]{6,500}", re.I), "JDBC MySQL URL in response"),
    ("LEAK-DBURL-JDBC-MARIADB", "mysql", re.compile(r"jdbc:mariadb://[^\s'\"<>]{6,500}", re.I), "JDBC MariaDB URL in response"),
    ("LEAK-DBURL-JDBC-POSTGRES", "postgres", re.compile(r"jdbc:postgres(?:ql)?://[^\s'\"<>]{6,500}", re.I), "JDBC PostgreSQL URL in response"),
    (
        "LEAK-DBURL-JDBC-SQLSERVER",
        "sqlserver",
        re.compile(r"jdbc:sqlserver://[^\s'\"<>]{6,500}", re.I),
        "JDBC Microsoft SQL Server URL in response",
    ),
    (
        "LEAK-DBURL-JDBC-MICROSOFT",
        "sqlserver",
        re.compile(r"jdbc:microsoft:sqlserver://[^\s'\"<>]{6,500}", re.I),
        "Legacy JDBC Microsoft SQL Server URL in response",
    ),
    (
        "LEAK-DBURL-ADO-SQLSERVER",
        "sqlserver",
        re.compile(r"(?:Server|Data\s*Source)\s*=\s*tcp:[^;'\"]{4,260}", re.I),
        "ADO.NET / connection string fragment referencing SQL Server (tcp:)",
    ),
    (
        "LEAK-DBURL-ENV-DATABASE",
        "env",
        re.compile(r"(?:DATABASE_URL|PG(?:HOST|PORT|USER|PASSWORD)|MYSQL_(?:HOST|PORT|USER|PASSWORD)|"
                   r"SQLSERVER_(?:HOST|PORT|USER|PASSWORD))\s*=\s*[^\s'\"]{3,200}", re.I),
        "Environment-style DB variable assignment in response",
    ),
]


def _redact_db_url_leak(s: str) -> str:
    t = re.sub(r"(?i)(password|passwd|pwd)\s*=\s*([^;&\s'\"]{1,80})", r"\1=***", s)
    t = re.sub(r"(?i)(//)([^/@\s]+):([^/@\s]+)@", r"\1***:***@", t, count=1)
    return t[:400] + ("…" if len(t) > 400 else "")


def _normalize_url(u: str) -> str:
    try:
        p = urllib.parse.urlsplit(u.strip().rstrip(").,]>'\""))
        frag = ""
        return urllib.parse.urlunsplit((p.scheme.lower(), p.netloc.lower(), p.path, p.query, frag))
    except Exception:
        return u.strip()[:2048]


def classify_storage_url(url: str) -> str | None:
    u = url.lower()
    if u.startswith("s3://"):
        return "aws_s3"
    if "amazonaws.com" in u or ".s3." in u or "s3.amazonaws.com" in u:
        return "aws_s3"
    if "storage.googleapis.com" in u or re.search(r"[a-z0-9\-]+\.storage\.googleapis\.com", u):
        return "gcp_gcs"
    if "blob.core.windows.net" in u or "dfs.core.windows.net" in u:
        return "azure_blob"
    if "digitaloceanspaces.com" in u:
        return "digitalocean_spaces"
    if "backblazeb2.com" in u:
        return "backblaze_b2"
    if "wasabisys.com" in u:
        return "wasabi"
    if re.search(r":9000\b", u) and ("/" in u[8:] or u.endswith(":9000")):
        return "minio_s3_compat"
    return None


def _redact_credential_url(u: str) -> str:
    try:
        p = urllib.parse.urlsplit(u)
        if p.username or p.password:
            netloc = p.hostname or ""
            if p.port:
                netloc += f":{p.port}"
            return urllib.parse.urlunsplit((p.scheme, netloc, p.path[:80], "", ""))
    except Exception:
        pass
    return u[:120] + ("…" if len(u) > 120 else "")


def extract_storage_urls(text: str) -> list[tuple[str, str]]:
    if not text:
        return []
    seen: set[str] = set()
    out: list[tuple[str, str]] = []
    for m in _URL_IN_TEXT.finditer(text):
        raw = m.group(0)
        kind = classify_storage_url(raw)
        if not kind:
            continue
        norm = _normalize_url(raw)
        if norm in seen:
            continue
        seen.add(norm)
        out.append((norm, kind))
    for m in re.finditer(r"\bs3://[a-z0-9][a-z0-9\-._]{1,62}(?:/[^\s'\"<>]*)?", text, re.I):
        raw = m.group(0)
        norm = raw.split("?")[0][:2048]
        if norm in seen:
            continue
        seen.add(norm)
        out.append((norm, "aws_s3"))
    return out[:40]


def analyze_s3_acl_response(status: int | None, body: str) -> tuple[str | None, str]:
    """Anonymous GetBucketAcl-style response (S3 ?acl)."""
    if status != 200 or not body:
        return None, ""
    low = body.lower()
    if "accesscontrolpolicy" not in low:
        return None, ""
    if "allusers" in low or "http://acs.amazonaws.com/groups/global/allusers" in low:
        return "critical", "S3 bucket ACL grants AllUsers (public ACL)"
    if "authenticatedusers" in low or "http://acs.amazonaws.com/groups/global/authenticatedusers" in low:
        return "high", "S3 bucket ACL grants AuthenticatedUsers (any AWS account)"
    return "medium", "S3 GetBucketAcl returned 200 anonymously — review grants and Block Public Access"


def analyze_storage_response(status: int | None, body: str) -> tuple[str | None, str]:
    """Return (severity_if_issue, detail) for anonymous object-store responses."""
    if status is None:
        return None, ""
    b = (body or "")[:65536].lower()
    if status == 200 and '"kind"' in b and "storage#objects" in b and '"items"' in b:
        return "critical", "GCS-style object list JSON returned anonymously (verify bucket IAM)"
    if status == 200 and ("<listbucketresult" in b or "<listbucketresult " in b):
        return "critical", "XML bucket listing (ListBucketResult) returned with HTTP 200"
    if status == 200 and "<listallmybucketsresult" in b:
        return "critical", "ListAllMyBuckets-style XML returned (rare; verify)"
    if status == 200 and ("<enumerationresults" in b and ("blob.core.windows.net" in b or "<blobs>" in b)):
        return "high", "Azure container listing-style XML (verify public access)"
    if status in (401, 403):
        return "info", f"HTTP {status} — resource exists but anonymous access denied (still a leaked URL)"
    if status == 404:
        return None, ""
    # Generic 200 (e.g. public image/CDN) — not flagged without listbucket-style markers above
    if status == 200:
        return None, ""
    if status in (301, 302, 303, 307, 308):
        return "info", f"HTTP {status} redirect — verify chain does not weaken access control"
    return None, ""


def probe_storage_urls(
    urls: list[tuple[str, str]],
    timeout: float,
    max_workers: int = 8,
) -> list[dict]:
    results: list[dict] = []

    def one(item: tuple[str, str]) -> dict:
        url, provider = item
        fetch_url_str = url
        if url.startswith("s3://"):
            bucket = url[5:].split("/")[0]
            if bucket and re.match(r"^[a-z0-9][a-z0-9\-.]{1,61}$", bucket, re.I):
                fetch_url_str = f"https://{bucket}.s3.amazonaws.com/"
                provider = "aws_s3"
        row: dict = {
            "url": url,
            "fetch_url": fetch_url_str,
            "provider": provider,
            "head_status": None,
            "get_status": None,
            "note": "",
        }
        h = fetch_url_head(fetch_url_str, timeout)
        row["head_status"] = h.get("status")
        if h.get("error"):
            row["note"] = f"HEAD: {h.get('error')}"
        g = fetch_url(fetch_url_str, timeout, "GET", follow_redirects=3, max_body=65536)
        row["get_status"] = g.get("status")
        body = g.get("body_for_scan") or ""
        sev, detail = analyze_storage_response(g.get("status"), body)
        row["anonymous_risk"] = sev
        row["detail"] = detail
        if g.get("error"):
            row["note"] = (row.get("note") or "") + f"; GET: {g.get('error')}"

        if provider == "aws_s3" and fetch_url_str.startswith("http"):
            try:
                p = urllib.parse.urlparse(fetch_url_str)
                nl = (p.netloc or "").lower()
                if "amazonaws.com" in nl:
                    base = f"{p.scheme}://{p.netloc}"
                    acl_url = f"{base}/?acl"
                    g_acl = fetch_url(acl_url, timeout, "GET", follow_redirects=2, max_body=65536)
                    sev_acl, det_acl = analyze_s3_acl_response(g_acl.get("status"), g_acl.get("body_for_scan") or "")
                    row["s3_acl_probe"] = {"url": acl_url, "status": g_acl.get("status"), "risk": sev_acl, "detail": det_acl}
                    if sev_acl:
                        cur = row.get("anonymous_risk")
                        rank = {"critical": 0, "high": 1, "medium": 2, "info": 3, None: 9}
                        if rank.get(sev_acl, 9) < rank.get(cur, 9):
                            row["anonymous_risk"] = sev_acl
                            row["detail"] = det_acl
                    lst_url = f"{base}/?list-type=2&max-keys=10"
                    g_lst = fetch_url(lst_url, timeout, "GET", follow_redirects=2, max_body=65536)
                    sev_l, det_l = analyze_storage_response(g_lst.get("status"), g_lst.get("body_for_scan") or "")
                    row["s3_list_probe"] = {"url": lst_url, "status": g_lst.get("status"), "risk": sev_l, "detail": det_l}
                    if sev_l:
                        cur = row.get("anonymous_risk")
                        rank = {"critical": 0, "high": 1, "medium": 2, "info": 3, None: 9}
                        if rank.get(sev_l, 9) < rank.get(cur, 9):
                            row["anonymous_risk"] = sev_l
                            row["detail"] = det_l
            except Exception as e:
                row["s3_acl_probe"] = {"error": str(e)}

        if provider == "gcp_gcs" and fetch_url_str.startswith("http"):
            try:
                p = urllib.parse.urlparse(fetch_url_str)
                if "storage.googleapis.com" in (p.netloc or "").lower():
                    base = f"{p.scheme}://{p.netloc}{p.path.split('?')[0]}"
                    if base.endswith("/"):
                        base = base.rstrip("/")
                    list_try = f"{base}?maxResults=5&fields=items(kind,name)"
                    g2 = fetch_url(list_try, timeout, "GET", follow_redirects=2, max_body=65536)
                    sev2, det2 = analyze_storage_response(g2.get("status"), g2.get("body_for_scan") or "")
                    row["gcs_list_probe"] = {"url": list_try, "status": g2.get("status"), "risk": sev2, "detail": det2}
                    if sev2:
                        cur = row.get("anonymous_risk")
                        rank = {"critical": 0, "high": 1, "medium": 2, "info": 3, None: 9}
                        if rank.get(sev2, 9) < rank.get(cur, 9):
                            row["anonymous_risk"] = sev2
                            row["detail"] = det2
            except Exception as e:
                row["gcs_list_probe"] = {"error": str(e)}

        if provider == "azure_blob" and fetch_url_str.startswith("http"):
            try:
                p = urllib.parse.urlparse(fetch_url_str)
                if "blob.core.windows.net" in (p.netloc or "").lower():
                    parts = [x for x in p.path.split("/") if x]
                    if len(parts) >= 1:
                        container = parts[0]
                        base = f"{p.scheme}://{p.netloc}/{container}"
                        az_url = f"{base}?restype=container&comp=list&maxresults=5"
                        g3 = fetch_url(az_url, timeout, "GET", follow_redirects=2, max_body=65536)
                        sev3, det3 = analyze_storage_response(g3.get("status"), g3.get("body_for_scan") or "")
                        row["azure_list_probe"] = {"url": az_url, "status": g3.get("status"), "risk": sev3, "detail": det3}
                        if sev3:
                            cur = row.get("anonymous_risk")
                            rank = {"critical": 0, "high": 1, "medium": 2, "info": 3, None: 9}
                            if rank.get(sev3, 9) < rank.get(cur, 9):
                                row["anonymous_risk"] = sev3
                                row["detail"] = det3
            except Exception as e:
                row["azure_list_probe"] = {"error": str(e)}

        if provider in ("digitalocean_spaces", "wasabi", "backblaze_b2") and fetch_url_str.startswith("http"):
            try:
                p = urllib.parse.urlparse(fetch_url_str)
                base = f"{p.scheme}://{p.netloc}/"
                lst_url = f"{base.rstrip('/')}/?list-type=2&max-keys=10"
                g_do = fetch_url(lst_url, timeout, "GET", follow_redirects=2, max_body=65536)
                sev_do, det_do = analyze_storage_response(g_do.get("status"), g_do.get("body_for_scan") or "")
                row["s3_compat_list_probe"] = {
                    "url": lst_url,
                    "status": g_do.get("status"),
                    "risk": sev_do,
                    "detail": det_do,
                }
                if sev_do:
                    cur = row.get("anonymous_risk")
                    rank = {"critical": 0, "high": 1, "medium": 2, "info": 3, None: 9}
                    if rank.get(sev_do, 9) < rank.get(cur, 9):
                        row["anonymous_risk"] = sev_do
                        row["detail"] = det_do
            except Exception as e:
                row["s3_compat_list_probe"] = {"error": str(e)}

        return row

    if not urls:
        return results
    with concurrent.futures.ThreadPoolExecutor(max_workers=max_workers) as ex:
        futs = list(ex.map(one, urls[:24]))
    results.extend(futs)
    return results


def scan_endpoint_leaks_and_storage(
    https_block: dict,
    timeout: float,
    target: str,
    http_block: dict | None = None,
) -> tuple[list[dict], list[dict]]:
    """
    Parse HTTPS (and optional HTTP) response bodies for storage URLs and DB connection material.
    Returns (storage_probe_rows, extra_findings).
    """
    extra: list[dict] = []
    parts = [
        https_block.get("body_for_scan") or "",
        https_block.get("body_snippet") or "",
    ]
    if http_block:
        parts.append(http_block.get("body_for_scan") or "")
        parts.append(http_block.get("body_snippet") or "")
    body = "\n".join(p for p in parts if p)
    final = https_block.get("final_url") or https_block.get("url") or ""

    hit_conn: set[str] = set()
    for label, rx, title in _CONN_STRINGS:
        if label in hit_conn:
            continue
        m = rx.search(body)
        if m:
            hit = m.group(0)
            hit_conn.add(label)
            extra.append(
                _finding(
                    f"LEAK-CONN-{label.upper()}",
                    "high",
                    "credential_exposure",
                    title,
                    "Database or cache connection string may be embedded in client-visible content.",
                    _redact_credential_url(hit),
                    "Remove secrets from front-end bundles; use server-side config and secret managers.",
                    "CWE-798",
                    target,
                    "https://cwe.mitre.org/data/definitions/798.html",
                )
            )

    for m in _AWS_KEY.finditer(body):
        key = m.group(1)
        extra.append(
            _finding(
                "LEAK-AWS-ACCESS-KEY-PATTERN",
                "critical",
                "credential_exposure",
                "Possible AWS access key material in response body",
                "AKIA-prefixed keys in HTML/JS are often long-lived IAM user keys.",
                f"Matched prefix: {key[:8]}… (rotate if genuine)",
                "Rotate keys immediately; remove from client assets; prefer temporary credentials.",
                "CWE-798",
                target,
            )
        )
        break

    hit_db_family: set[str] = set(hit_conn)
    for fid, family, rx, title in _DB_URL_PATTERNS:
        if family in hit_db_family:
            continue
        m = rx.search(body)
        if m:
            hit_db_family.add(family)
            extra.append(
                _finding(
                    fid,
                    "high",
                    "database_url_exposure",
                    title,
                    "MySQL, PostgreSQL, or SQL Server connection material in client-visible content enables direct targeting.",
                    _redact_db_url_leak(m.group(0)),
                    "Remove from front-end; use secret manager; rotate credentials if ever exposed.",
                    "CWE-798",
                    target,
                )
            )

    storage_pairs = extract_storage_urls(body)
    hdrs = https_block.get("headers") or {}
    for hk in ("location", "x-amz-bucket-region", "server"):
        v = hdrs.get(hk, "")
        if isinstance(v, str):
            storage_pairs.extend(extract_storage_urls(v))

    if not storage_pairs and final:
        storage_pairs.extend(extract_storage_urls(final))

    dedup: dict[str, str] = {}
    for u, k in storage_pairs:
        dedup.setdefault(u, k)
    pairs = list(dedup.items())

    probes = probe_storage_urls(pairs, timeout) if pairs else []

    info_refs = 0
    for row in probes:
        risk = row.get("anonymous_risk")
        if risk in ("critical", "high", "medium"):
            extra.append(
                _finding(
                    f"STORAGE-OPEN-{row['provider'].upper()}",
                    risk,
                    "object_storage",
                    f"Anonymous access or ACL risk ({row['provider']})",
                    row.get("detail") or "Review response for public listing, ACL, or data exposure.",
                    row.get("url", "")[:2000],
                    "Block public ACLs; use bucket policies denying s3:GetObject/List for Principal=*; enable logging.",
                    "CWE-284",
                    target,
                    "https://docs.aws.amazon.com/AmazonS3/latest/userguide/access-control-block-public-access.html",
                )
            )
        elif risk == "info":
            if info_refs >= 8:
                continue
            info_refs += 1
            extra.append(
                _finding(
                    f"STORAGE-REF-{row['provider'].upper()}",
                    "info",
                    "object_storage",
                    f"Referenced {row['provider']} URL (auth required or denied)",
                    "Third-party object URLs in responses can still leak architecture and aid chaining.",
                    row.get("url", "")[:2000],
                    "Use pre-signed short-lived URLs; proxy downloads; avoid embedding raw bucket URLs.",
                    "CWE-200",
                    target,
                )
            )
    return probes, extra


# --- Response fingerprinting, CORS/DoS signals, common entry paths (heuristic) ---

_DB_FP: list[tuple[str, re.Pattern[str], str, str]] = [
    ("FP-DB-POSTGRES", re.compile(
        r"postgres(?:ql)?(?!\w)|\bPG::|pg_\w+Exception|relation\s+[\"']|duplicate key value|"
        r"violates foreign key|syntax error at or near",
        re.I,
    ), "postgresql", "Response text resembles PostgreSQL errors or drivers"),
    ("FP-DB-MYSQL", re.compile(
        r"\bmysql\b|mysqli?_|SQLSTATE\[\w+\]|com\.mysql\.jdbc|MariaDB server version|"
        r"Unknown column\s+['`]",
        re.I,
    ), "mysql", "Response text resembles MySQL/MariaDB errors"),
    ("FP-DB-MONGO", re.compile(
        r"mongo(?:db)?|Mongo(?:Error|Exception|ServerError)|mongoose\.|E11000 duplicate key",
        re.I,
    ), "mongodb", "Response text resembles MongoDB/driver errors"),
    ("FP-DB-MSSQL", re.compile(
        r"microsoft sql server|ODBC SQL Server|SqlException|mssql_|Incorrect syntax near",
        re.I,
    ), "mssql", "Response text resembles Microsoft SQL Server errors"),
    ("FP-DB-ORACLE", re.compile(r"ORA-\d{4,5}|oracle\.jdbc|Oracle error", re.I), "oracle", "Oracle DB error pattern"),
    ("FP-DB-SQLITE", re.compile(r"sqlite3?\.|SQLite\.Exception|no such table:", re.I), "sqlite", "SQLite error pattern"),
    ("FP-DB-REDIS", re.compile(
        r"redis\.exceptions|WRONGTYPE\s|MOVED\s+\d+|CLUSTERDOWN|NOAUTH\s",
        re.I,
    ), "redis", "Redis client/server error pattern"),
    ("FP-DB-ELASTIC", re.compile(
        r"ElasticsearchException|cluster_block_exception|root_cause.*elasticsearch",
        re.I,
    ), "elasticsearch", "Elasticsearch error pattern"),
]

_STACK_FP: list[tuple[str, re.Pattern[str], str]] = [
    ("FP-STACK-PY", re.compile(r"Traceback \(most recent call last\)", re.I), "Python stack trace"),
    ("FP-STACK-JAVA", re.compile(r"\bat\s+[\w$.]+\([\w]+\.java:\d+\)", re.I), "Java-style stack frame"),
    ("FP-STACK-SPRING", re.compile(r"Whitelabel Error Page|org\.springframework\.|ServletException", re.I), "Spring/Java web"),
    ("FP-STACK-NODE", re.compile(r"UnhandledPromiseRejection|node:internal/|Error:\s+Cannot find module", re.I), "Node.js error"),
    ("FP-STACK-PHP", re.compile(r"Fatal error:|Parse error:|<b>Warning</b>\s*:\s*", re.I), "PHP error output"),
    ("FP-STACK-DOTNET", re.compile(r"Exception of type|System\.Web\.|HttpException", re.I), ".NET / ASP.NET error"),
    ("FP-STACK-RUBY", re.compile(r"Error \(.*\.rb:\d+\)|in `.*':\s", re.I), "Ruby stack"),
    ("FP-STACK-GO", re.compile(r"goroutine \d+ \[[^\]]+\]:|panic:", re.I), "Go panic/goroutine"),
]


def _concat_web_bodies(web: dict) -> str:
    parts: list[str] = []
    for key in ("https", "http"):
        b = web.get(key) or {}
        for field in ("body_for_scan", "body_snippet"):
            t = b.get(field)
            if t:
                parts.append(t)
    return "\n".join(parts)[:400000]


def fingerprint_db_and_stack_from_responses(web: dict, target: str) -> list[dict]:
    text = _concat_web_bodies(web)
    if len(text) < 20:
        return []
    findings: list[dict] = []
    seen_engine: set[str] = set()

    for fid, rx, engine, desc in _DB_FP:
        if engine in seen_engine:
            continue
        m = rx.search(text)
        if m:
            seen_engine.add(engine)
            snip = text[max(0, m.start() - 40) : m.end() + 80].replace("\n", " ")
            findings.append(
                _finding(
                    fid,
                    "medium",
                    "response_fingerprint",
                    f"Heuristic: response may reference {engine}",
                    desc + " (verify; may be static text or third-party content).",
                    snip[:400],
                    "Disable verbose errors in production; use generic client messages; log server-side only.",
                    "CWE-209",
                    target,
                    "https://cwe.mitre.org/data/definitions/209.html",
                )
            )

    for fid, rx, desc in _STACK_FP:
        if rx.search(text):
            findings.append(
                _finding(
                    fid,
                    "high",
                    "response_fingerprint",
                    "Possible stack trace or framework error page in response",
                    desc + " — aids reconnaissance and targeted exploits.",
                    "Matched pattern in concatenated HTTP(S) bodies (snippet redacted).",
                    "Disable debug mode; custom error pages; no stack traces to clients.",
                    "CWE-497",
                    target,
                    "https://owasp.org/www-community/Improper_Error_Handling",
                )
            )
            break

    return findings


def fingerprint_cors_rate_limit_and_edge(web: dict, target: str) -> list[dict]:
    findings: list[dict] = []
    https_block = web.get("https") or {}
    hdrs = https_block.get("headers") or {}
    final = (https_block.get("final_url") or "").lower()

    acao = (hdrs.get("access-control-allow-origin") or "").strip()
    acac = (hdrs.get("access-control-allow-credentials") or "").strip().lower()
    if acao == "*" and acac == "true":
        findings.append(
            _finding(
                "API-CORS-WILDCARD-CREDS",
                "critical",
                "attack_surface",
                "CORS: Access-Control-Allow-Origin * with credentials true",
                "Misconfiguration can allow any origin to perform credentialed cross-origin reads in browsers.",
                f"URL sample: {https_block.get('final_url', '')[:500]}",
                "Never combine ACAO * with ACAC true; use explicit allowlist and dynamic origin validation.",
                "CWE-942",
                target,
                "https://portswigger.net/web-security/cors",
            )
        )
    elif acao == "*":
        findings.append(
            _finding(
                "API-CORS-ANY-ORIGIN",
                "medium",
                "attack_surface",
                "CORS: Access-Control-Allow-Origin is *",
                "Any browser origin can read non-credentialed responses; dangerous if responses include secrets or tokens in body.",
                acao[:200],
                "Replace * with an explicit allowlist of origins.",
                "CWE-942",
                target,
            )
        )

    rl_keys = [k for k in hdrs if "rate" in k.lower() or "ratelimit" in k.lower().replace("_", "")]
    if not rl_keys and not hdrs.get("retry-after"):
        findings.append(
            _finding(
                "API-NO-RATELIMIT-HEADERS",
                "low",
                "abuse_resilience",
                "Sample HTTPS response lacks common rate-limit headers",
                "Without per-IP/user throttling, brute-force, scraping, and application-layer DoS are easier.",
                https_block.get("final_url", "")[:500],
                "Add gateway/API rate limits, burst controls, and 429 with Retry-After; use WAF/CDN rules.",
                "CWE-770",
                target,
                "https://owasp.org/www-project-web-security-testing-guide/latest/4-Web_Application_Security_Testing/"
                "12-API_Testing/05-Testing_for_API_Rate_Limits",
            )
        )

    cdn_markers = (
        "cf-ray",
        "x-amz-cf-id",
        "x-akamai-transformed",
        "x-served-by",
        "fastly-client-ip",
        "x-vercel-id",
        "x-azure-ref",
        "x-cloud-trace-context",
    )
    if not any(m in hdrs for m in cdn_markers) and ("api" in final or "/api" in final):
        findings.append(
            _finding(
                "API-NO-CDN-EDGE-HEADERS",
                "low",
                "abuse_resilience",
                "No obvious CDN/WAF edge headers on sampled API URL",
                "Traffic may hit origin directly; volumetric and L7 floods can impact availability more.",
                https_block.get("final_url", "")[:500],
                "Put public APIs behind CDN/WAF; origin shielding; autoscale and connection limits.",
                "CWE-400",
                target,
            )
        )

    return findings


_EXPOSED_PATHS: list[tuple[str, str]] = [
    ("/swagger-ui.html", "swagger_ui"),
    ("/swagger-ui/index.html", "swagger_ui"),
    ("/swagger/index.html", "swagger_ui"),
    ("/api-docs", "openapi"),
    ("/v2/api-docs", "openapi"),
    ("/v3/api-docs", "openapi"),
    ("/openapi.json", "openapi"),
    ("/api/swagger.json", "openapi"),
    ("/.env", "env_file"),
    ("/actuator", "spring_actuator"),
    ("/actuator/", "spring_actuator"),
    ("/actuator/env", "spring_actuator"),
    ("/server-status", "apache_status"),
    ("/phpinfo.php", "phpinfo"),
    ("/debug/pprof/", "go_pprof"),
    ("/api/config", "config_leak"),
    ("/.git/config", "git_exposed"),
]
_PATH_TO_CAT: dict[str, str] = dict(_EXPOSED_PATHS)


def _route_probe_url(origin: str, path: str) -> str:
    b = origin.rstrip("/")
    if path in ("/", ""):
        return b + "/"
    return urllib.parse.urljoin(b + "/", path.lstrip("/"))


def _probe_path(origin: str, path: str, timeout: float) -> dict:
    url = _route_probe_url(origin, path)
    r = fetch_url(url, min(timeout, 5.0), "GET", follow_redirects=2, max_body=16384)
    body = (r.get("body_for_scan") or "") + (r.get("body_snippet") or "")
    hdrs = {k.lower(): v for k, v in (r.get("headers") or {}).items()}
    return {
        "path": path,
        "url": url,
        "status": r.get("status"),
        "error": r.get("error"),
        "category": _PATH_TO_CAT.get(path, "other"),
        "headers": hdrs,
        "body_lower": body[:12000].lower(),
    }


def probe_common_attack_paths(origin: str, timeout: float, target: str) -> tuple[list[dict], list[dict]]:
    """Light GET probes for docs, actuator, .env, etc. (authorized targets only)."""
    rows: list[dict] = []
    findings: list[dict] = []
    paths = [p for p, _ in _EXPOSED_PATHS]
    seen_entry: set[str] = set()

    def one(path: str) -> dict:
        return _probe_path(origin, path, timeout)

    with concurrent.futures.ThreadPoolExecutor(max_workers=5) as ex:
        for row in ex.map(one, paths[:18]):
            rows.append({k: v for k, v in row.items() if k not in ("body_lower", "headers")})
            st = row.get("status")
            bl = row.get("body_lower") or ""
            path = row.get("path", "")
            cat = _PATH_TO_CAT.get(path, "")

            if st != 200:
                continue

            if cat == "swagger_ui" and ("swagger" in bl or "openapi" in bl):
                if "ENTRY-SWAGGER-UI" in seen_entry:
                    continue
                seen_entry.add("ENTRY-SWAGGER-UI")
                findings.append(
                    _finding(
                        "ENTRY-SWAGGER-UI",
                        "high",
                        "attack_surface",
                        "Swagger UI or API docs may be exposed without auth",
                        "Attackers map endpoints and try default auth, mass assignment, and IDOR.",
                        row.get("url", "")[:500],
                        "Protect docs behind auth/VPN; disable in production or use separate internal registry.",
                        "CWE-200",
                        target,
                    )
                )
            elif cat == "openapi" and ("openapi" in bl or '"paths"' in bl or "swagger" in bl):
                if "ENTRY-OPENAPI-SPEC" in seen_entry:
                    continue
                seen_entry.add("ENTRY-OPENAPI-SPEC")
                findings.append(
                    _finding(
                        "ENTRY-OPENAPI-SPEC",
                        "high",
                        "attack_surface",
                        "OpenAPI/Swagger JSON may be publicly readable",
                        "Machine-readable API map returned without authentication on this probe.",
                        row.get("url", "")[:500],
                        "Require authentication for spec URLs; split public vs internal schemas.",
                        "CWE-200",
                        target,
                    )
                )
            elif cat == "spring_actuator" and ("actuator" in bl or '"_links"' in bl or "health" in bl):
                findings.append(
                    _finding(
                        "ENTRY-SPRING-ACTUATOR",
                        "high",
                        "attack_surface",
                        "Spring Boot actuator endpoint returned 200",
                        "Actuator can leak env, beans, heap dumps, or enable shutdown if misconfigured.",
                        row.get("url", "")[:500],
                        "Lock down actuator; use management.server.port on internal interface; Spring Security.",
                        "CWE-200",
                        target,
                        "https://docs.spring.io/spring-boot/docs/current/reference/html/actuator.html#actuator.endpoints.security",
                    )
                )
            elif cat == "env_file" and re.search(r"^[A-Z][A-Z0-9_]{1,40}=", bl, re.M):
                findings.append(
                    _finding(
                        "ENTRY-DOTENV-LEAK",
                        "critical",
                        "attack_surface",
                        "Possible .env or key=value secret file served as 200",
                        "Full compromise of DB, cloud keys, and third-party integrations.",
                        row.get("url", "")[:500],
                        "Remove from web root; use secret manager; block in web server.",
                        "CWE-538",
                        target,
                    )
                )
            elif cat == "apache_status" and ("server status" in bl or "apache" in bl):
                findings.append(
                    _finding(
                        "ENTRY-APACHE-SERVER-STATUS",
                        "medium",
                        "attack_surface",
                        "Apache mod_status may be exposed",
                        "Reveals vhosts, URLs, and traffic useful for targeted attacks.",
                        row.get("url", "")[:500],
                        "Disable server-status for untrusted networks or restrict by IP.",
                        "CWE-200",
                        target,
                    )
                )
            elif cat == "phpinfo" and "php version" in bl:
                findings.append(
                    _finding(
                        "ENTRY-PHPINFO",
                        "high",
                        "attack_surface",
                        "phpinfo() appears exposed",
                        "Discloses extensions, paths, and environment useful for exploit chains.",
                        row.get("url", "")[:500],
                        "Remove phpinfo from production.",
                        "CWE-200",
                        target,
                    )
                )
            elif cat == "go_pprof" and "pprof" in bl:
                findings.append(
                    _finding(
                        "ENTRY-GO-PPROF",
                        "high",
                        "attack_surface",
                        "Go pprof debug endpoint may be exposed",
                        "CPU/memory profiles can leak internals and sometimes secrets.",
                        row.get("url", "")[:500],
                        "Bind pprof to localhost or protect with auth.",
                        "CWE-489",
                        target,
                    )
                )
            elif cat == "git_exposed" and "[core]" in bl and "repositoryformatversion" in bl:
                findings.append(
                    _finding(
                        "ENTRY-GIT-CONFIG",
                        "critical",
                        "attack_surface",
                        ".git/config may be downloadable",
                        "Can lead to full source and credential history exposure.",
                        row.get("url", "")[:500],
                        "Block .git in web server; use deploy artifacts without .git.",
                        "CWE-538",
                        target,
                    )
                )

    gql_url = urllib.parse.urljoin(origin.rstrip("/") + "/", "graphql")
    gql_q = urllib.parse.urlencode({"query": "{__typename}"})
    gql_full = f"{gql_url}?{gql_q}"
    gr = fetch_url(gql_full, min(timeout, 5.0), "GET", follow_redirects=2, max_body=8192)
    gb = (gr.get("body_for_scan") or "") + (gr.get("body_snippet") or "")
    rows.append({"path": "/graphql", "url": gql_full, "status": gr.get("status"), "category": "graphql_probe"})
    if gr.get("status") == 200 and "__schema" in gb.lower():
        findings.append(
            _finding(
                "ENTRY-GRAPHQL-INTROSPECTION",
                "high",
                "attack_surface",
                "GraphQL introspection or schema data may be exposed",
                "Response contained __schema-like content on a simple query.",
                gql_full[:500],
                "Disable introspection in production; use persisted queries; auth on all fields.",
                "CWE-200",
                target,
            )
        )
    elif gr.get("status") == 200 and "data" in gb and "graphql" in gb.lower():
        findings.append(
            _finding(
                "ENTRY-GRAPHQL-REACHABLE",
                "medium",
                "attack_surface",
                "GraphQL endpoint responded 200 to a minimal query",
                "Further test introspection, batching, and auth on sensitive fields.",
                gql_full[:500],
                "Enforce auth, depth/complexity limits, and rate limits.",
                "CWE-400",
                target,
            )
        )

    return rows, findings


# Sensitive routes: GET without 401/403 and no WWW-Authenticate often means "open" (heuristic; many SPAs false-positive).
_UNPROTECTED_ROUTES: list[tuple[str, str]] = [
    ("/", "root"),
    ("/admin", "admin"),
    ("/admin/", "admin"),
    ("/api/admin", "api_admin"),
    ("/api/v1/admin", "api_admin"),
    ("/dashboard", "dashboard"),
    ("/api/internal", "internal"),
    ("/internal", "internal"),
    ("/internal/", "internal"),
    ("/api/private", "private"),
    ("/api/users", "users"),
    ("/api/v1/users", "users"),
    ("/api/me", "me"),
    ("/api/user", "me"),
    ("/api/debug", "debug"),
    ("/debug", "debug"),
    ("/metrics", "metrics"),
    ("/api/metrics", "metrics"),
    ("/prometheus", "metrics"),
    ("/status", "status"),
    ("/api/status", "status"),
    ("/api/keys", "secrets"),
    ("/api/secrets", "secrets"),
    ("/backup", "backup"),
    ("/uploads", "uploads"),
    ("/api/v1/config", "config"),
]


def probe_unprotected_routes(origin: str, timeout: float, target: str) -> tuple[list[dict], list[dict]]:
    rows: list[dict] = []
    findings: list[dict] = []

    def one(item: tuple[str, str]) -> tuple[dict, dict | None]:
        path, slug = item
        url = _route_probe_url(origin, path)
        r = fetch_url(url, min(timeout, 4.0), "GET", follow_redirects=2, max_body=24576)
        hdrs = {k.lower(): v for k, v in (r.get("headers") or {}).items()}
        st = r.get("status")
        body = (r.get("body_for_scan") or "") + (r.get("body_snippet") or "")
        bl = body.lower()
        row: dict = {
            "kind": "unprotected_route",
            "path": path,
            "slug": slug,
            "url": url,
            "status": st,
            "error": r.get("error"),
            "www_authenticate": bool(hdrs.get("www-authenticate")),
        }
        fin: dict | None = None

        if st in (401, 403) or hdrs.get("www-authenticate"):
            return row, None
        if st is None or st >= 400:
            return row, None
        if st not in (200, 301, 302, 303, 307, 308):
            return row, None

        if slug == "root":
            ct = (hdrs.get("content-type") or "").lower()
            if "application/json" in ct and any(
                x in bl for x in ('"openapi"', '"swagger"', '"paths"', '"endpoints"', '"routes"')
            ):
                fin = _finding(
                    "ROUTE-OPEN-ROOT-JSON",
                    "medium",
                    "unprotected_route",
                    "GET / returned JSON resembling API map or spec without auth challenge",
                    "Root may expose routing or OpenAPI-style data to anonymous clients.",
                    url[:500],
                    "Serve marketing HTML at / or require auth for machine-readable discovery.",
                    "CWE-200",
                    target,
                )
            return row, fin

        ct = (hdrs.get("content-type") or "").lower()
        if st in (301, 302, 303, 307, 308):
            loc = hdrs.get("location", "")[:200]
            fin = _finding(
                f"ROUTE-REDIRECT-{slug.upper()}",
                "low",
                "unprotected_route",
                f"Sensitive path {path!r} redirects ({st}) — verify login enforcement on final URL",
                f"Redirect target may still need authentication; confirm on final URL.",
                f"{url[:400]} Location={loc}",
                "Ensure redirects land on authenticated surfaces; block deep links to admin after auth.",
                "CWE-601",
                target,
            )
            return row, fin

        if st != 200:
            return row, None

        if "application/json" in ct:
            sev = "high" if slug in ("admin", "api_admin", "users", "me", "secrets", "config") else "medium"
            fin = _finding(
                f"ROUTE-OPEN-{slug.upper()}-JSON",
                sev,
                "unprotected_route",
                f"GET {path!r} returned HTTP 200 JSON without 401/WWW-Authenticate",
                "May expose data or privileged operations without session/API key (verify IDOR and roles).",
                (url + " content-type=" + ct)[:500],
                "Require authentication and authorization on all sensitive JSON routes; test with real tokens.",
                "CWE-306",
                target,
                "https://owasp.org/www-project-web-security-testing-guide/latest/4-Web_Application_Security_Testing/"
                "05-Authorization_Testing/01-Testing_Directory_Traversal_File_Include",
            )
            return row, fin

        if "text/html" in ct or not ct:
            if any(x in bl[:2500] for x in ("<form", "password", "login", "sign in", "otp", "2fa")):
                fin = _finding(
                    f"ROUTE-LOGIN-SURFACE-{slug.upper()}",
                    "info",
                    "unprotected_route",
                    f"GET {path!r} returned 200 HTML that looks like a login or auth form",
                    "Route exists and is reachable; confirm brute-force protection and MFA.",
                    url[:500],
                    "Rate-limit auth; lockout; MFA; CAPTCHA where appropriate.",
                    "CWE-307",
                    target,
                )
            else:
                fin = _finding(
                    f"ROUTE-OPEN-{slug.upper()}-HTML",
                    "medium",
                    "unprotected_route",
                    f"GET {path!r} returned HTTP 200 without 401/WWW-Authenticate (HTML or unknown type)",
                    "Could be SPA shell, mis-routed admin, or static cache — manually verify auth on API calls.",
                    url[:500],
                    "Enforce auth at gateway; avoid relying on client-side route hiding.",
                    "CWE-306",
                    target,
                )
            return row, fin

        fin = _finding(
            f"ROUTE-OPEN-{slug.upper()}",
            "medium",
            "unprotected_route",
            f"GET {path!r} returned HTTP 200 ({ct or 'unknown content-type'}) without auth challenge",
            "Non-HTML response on a sensitive path — verify intended public access.",
            url[:500],
            "Default-deny sensitive paths at the edge; require tokens.",
            "CWE-306",
            target,
        )
        return row, fin

    seen_slug: set[str] = set()
    max_route_findings = 18
    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as ex:
        for row, fin in ex.map(one, _UNPROTECTED_ROUTES[:26]):
            rows.append(row)
            if not fin or len(findings) >= max_route_findings:
                continue
            sg = row.get("slug") or ""
            if sg != "root" and sg in seen_slug:
                continue
            if sg != "root":
                seen_slug.add(sg)
            findings.append(fin)

    return rows, findings


def scan_api_fingerprint_abuse_surface(
    web: dict,
    base: str,
    target: str,
    timeout: float,
) -> tuple[list[dict], list[dict]]:
    """
    Heuristic DB/framework fingerprints from bodies, CORS/rate-limit signals,
    and light probes for common attacker entry points (swagger, actuator, .env).
    """
    all_findings = fingerprint_db_and_stack_from_responses(web, target)
    all_findings.extend(fingerprint_cors_rate_limit_and_edge(web, target))

    parsed = urllib.parse.urlparse(base)
    origin = urllib.parse.urlunparse((parsed.scheme, parsed.netloc, "", "", "", ""))
    path_rows, path_findings = probe_common_attack_paths(origin, timeout, target)
    all_findings.extend(path_findings)

    route_rows, route_findings = probe_unprotected_routes(origin, timeout, target)
    all_findings.extend(route_findings)

    combined_rows: list[dict] = [{"kind": "path_probe", **r} for r in path_rows]
    combined_rows.extend(route_rows)
    return combined_rows, all_findings


def _parse_hsts_max_age(headers: dict) -> int | None:
    h = headers.get("strict-transport-security")
    if not h:
        return None
    m = re.search(r"max-age=(\d+)", h, re.I)
    if m:
        return int(m.group(1))
    return None


def analyze_cookies(set_cookie_values: list[str], target: str) -> list[dict]:
    findings: list[dict] = []
    for raw in set_cookie_values:
        if not raw:
            continue
        first = raw.split(";")[0].strip()
        name = first.split("=", 1)[0] if "=" in first else first
        lower = raw.lower()
        if "httponly" not in lower:
            findings.append(
                _finding(
                    "WEB-COOKIE-NO-HTTPONLY",
                    "medium",
                    "session_management",
                    "Set-Cookie without HttpOnly",
                    "Session cookies readable from JavaScript increase impact of XSS.",
                    f"Cookie: {name}",
                    "Add HttpOnly on sensitive cookies.",
                    "CWE-1004",
                    target,
                    "https://owasp.org/www-community/HttpOnly",
                )
            )
        if "secure" not in lower:
            findings.append(
                _finding(
                    "WEB-COOKIE-NO-SECURE",
                    "high",
                    "session_management",
                    "Set-Cookie without Secure on HTTPS site",
                    "Cookie may be sent over cleartext HTTP if mixed content or downgrade occurs.",
                    f"Cookie: {name}",
                    "Add Secure flag for all cookies on HTTPS-only apps.",
                    "CWE-614",
                    target,
                    "https://owasp.org/www-community/SecureFlag",
                )
            )
        if "samesite" not in lower:
            findings.append(
                _finding(
                    "WEB-COOKIE-NO-SAMESITE",
                    "low",
                    "session_management",
                    "Set-Cookie without SameSite",
                    "Increases CSRF surface unless mitigated elsewhere.",
                    f"Cookie: {name}",
                    "Use SameSite=Lax or Strict where compatible; pair with CSRF tokens.",
                    "CWE-352",
                    target,
                    "https://owasp.org/www-community/SameSite",
                )
            )
    return findings


def analyze_web(base_url: str, timeout: float, https_max_body: int = 196608) -> dict:
    parsed = urllib.parse.urlparse(base_url)
    host = parsed.hostname or ""
    web: dict = {
        "base": base_url,
        "https": None,
        "http": None,
        "options_https": None,
        "trace_https": None,
        "header_gaps": [],
        "cleartext_reachable": False,
        "host": host,
    }
    https_url = urllib.parse.urlunparse(
        ("https", parsed.netloc, parsed.path or "/", parsed.params, parsed.query, parsed.fragment)
    )
    http_url = urllib.parse.urlunparse(
        ("http", parsed.netloc, parsed.path or "/", parsed.params, parsed.query, parsed.fragment)
    )

    web["https"] = fetch_url(
        https_url, timeout, "GET", follow_redirects=5, max_body=https_max_body
    )
    web["http"] = fetch_url(http_url, timeout, "GET", follow_redirects=5, max_body=4096)
    web["options_https"] = fetch_url(https_url, timeout, "OPTIONS", follow_redirects=5, max_body=0)
    web["trace_https"] = fetch_url(https_url, timeout, "TRACE", follow_redirects=5, max_body=4096)

    http_block = web["http"]
    if http_block.get("error") is None and http_block.get("status") is not None:
        web["cleartext_reachable"] = True

    hdrs = (web["https"] or {}).get("headers") or {}
    for hname, cwe, _why in SECURITY_HEADERS:
        if hname.lower() not in hdrs:
            web["header_gaps"].append(hname)

    web["set_cookie_headers"] = []
    for k, v in hdrs.items():
        if k == "set-cookie":
            # urllib may join multiple Set-Cookie with comma — split heuristically
            web["set_cookie_headers"].append(v)

    ma = _parse_hsts_max_age(hdrs)
    web["hsts_max_age"] = ma
    return web


def run_nuclei(url: str, timeout_sec: int, tags: str = "") -> tuple[list[dict], list[str]]:
    exe = shutil.which("nuclei")
    if not exe:
        return [], ["nuclei binary not found in PATH"]
    cmd = [exe, "-u", url, "-silent", "-jsonl", "-disable-update-check"]
    t = (tags or "").strip()
    if t:
        cmd.extend(["-tags", t])
    raw_lines: list[str] = []
    findings: list[dict] = []
    try:
        proc = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=timeout_sec,
            check=False,
        )
        if proc.stderr:
            raw_lines.append(proc.stderr.strip()[:2000])
        for line in (proc.stdout or "").splitlines():
            line = line.strip()
            if not line:
                continue
            raw_lines.append(line)
            try:
                obj = json.loads(line)
            except json.JSONDecodeError:
                continue
            tmpl = obj.get("template-id") or obj.get("templateID") or "nuclei"
            sev = (obj.get("info") or {}).get("severity") or obj.get("severity") or "info"
            name = (obj.get("info") or {}).get("name") or tmpl
            matched = obj.get("matched-at") or url
            cve_ids = extract_cves_from_nuclei_obj(obj, line)
            nuc_cwe = nuclei_cwe_string(obj)
            ref_extra = "https://github.com/projectdiscovery/nuclei"
            if cve_ids:
                first = cve_ids.split(",")[0].strip()
                if first.startswith("CVE-"):
                    ref_extra = f"https://nvd.nist.gov/vuln/detail/{first}"
            findings.append(
                _finding(
                    f"NUCLEI-{tmpl}",
                    str(sev).lower() if str(sev).lower() in SEVERITY_ORDER else "info",
                    "active_template",
                    str(name),
                    "Nuclei template match (verify false positives; correlate with your stack).",
                    matched[:2000],
                    "Review template output, confirm exposure, patch or reconfigure.",
                    nuc_cwe,
                    url,
                    ref_extra,
                    cve=cve_ids,
                )
            )
    except subprocess.TimeoutExpired:
        raw_lines.append(f"nuclei timed out after {timeout_sec}s")
    except OSError as e:
        raw_lines.append(f"nuclei failed: {e}")
    return findings, raw_lines


def build_findings(
    target: str,
    host: str,
    tls_port: int,
    resolved_ips: list[str],
    open_ports: list[dict],
    tls: dict,
    tls_deprecated: list[dict],
    web: dict,
    ssh_banner: str | None,
    nuclei: list[dict],
    extra_findings: list[dict] | None = None,
) -> list[dict]:
    findings: list[dict] = []
    tip = f"{host}:{tls_port}"

    findings.append(
        _finding(
            "INFO-DNS",
            "info",
            "reconnaissance",
            "DNS resolution",
            "Resolved hostnames for subsequent checks.",
            ", ".join(resolved_ips) or "(none)",
            "N/A",
            "CWE-200",
            target,
        )
    )

    for row in open_ports:
        sev = "high" if row["port"] in (445, 3389, 6379, 9200, 11211, 9000, 9001) else "medium"
        if row["port"] in (80, 443, 8080, 8443):
            sev = "info"
        findings.append(
            _finding(
                f"PORT-{row['port']}-OPEN",
                sev,
                "network_exposure",
                f"TCP port {row['port']} open ({row['service']})",
                row["note"],
                f"{row['checked_ip']}:{row['port']} tcp open",
                "Close or firewall the port; restrict by source IP/VPN; apply service-specific hardening.",
                "CWE-693",
                target,
            )
        )

    if tls.get("ok"):
        if tls.get("weak_cipher"):
            findings.append(
                _finding(
                    "TLS-WEAK-CIPHER",
                    "high",
                    "cryptography",
                    "Weak or legacy TLS cipher negotiated",
                    "Weak ciphers can enable confidentiality or integrity breaks.",
                    tls.get("weak_cipher_detail") or str(tls.get("cipher")),
                    "Disable NULL/EXPORT/RC4/3DES/anon key exchange on server; prefer TLS 1.2+ AEAD suites.",
                    "CWE-327",
                    target,
                    "https://wiki.mozilla.org/Security/Server_Side_TLS",
                )
            )
        if tls.get("cert_problem") == "EXPIRED":
            findings.append(
                _finding(
                    "TLS-CERT-EXPIRED",
                    "high",
                    "cryptography",
                    "TLS certificate expired",
                    "Clients may reject or users may be conditioned to bypass warnings.",
                    tip,
                    "Renew and deploy certificate; automate ACME rotation.",
                    "CWE-295",
                    target,
                )
            )
        elif tls.get("cert_problem") == "expires_soon":
            findings.append(
                _finding(
                    "TLS-CERT-EXPIRING",
                    "medium",
                    "cryptography",
                    "TLS certificate expiring within 14 days",
                    "Outage risk if renewal fails.",
                    tip,
                    "Renew certificate before expiry; monitor cert lifetime.",
                    "CWE-1339",
                    target,
                )
            )
    elif tls.get("error"):
        findings.append(
            _finding(
                "TLS-HANDSHAKE-FAIL",
                "medium",
                "cryptography",
                "TLS handshake or verification failed on primary HTTPS port",
                "Misconfiguration, chain issues, or incompatible TLS may break clients.",
                str(tls.get("error")),
                "Fix chain, SNI, protocols, and cipher suites; test with openssl s_client.",
                "CWE-295",
                target,
            )
        )

    for row in tls_deprecated:
        if row.get("accepted"):
            findings.append(
                _finding(
                    f"TLS-DEPRECATED-{row['protocol']}",
                    "high",
                    "cryptography",
                    f"Deprecated protocol accepted: {row['protocol']}",
                    "TLS 1.0/1.1 are obsolete and enable downgrade-style attacks in many threat models.",
                    json.dumps({**{k: row[k] for k in row if k != "accepted"}, "accepted": True}),
                    "Disable TLS 1.0/1.1; require TLS 1.2+ (prefer TLS 1.3).",
                    "CWE-327",
                    target,
                    "https://datatracker.ietf.org/doc/rfc8996/",
                )
            )

    if ssh_banner:
        findings.append(
            _finding(
                "SSH-BANNER",
                "info",
                "network_exposure",
                "SSH service banner readable",
                "Banner may disclose OS/software for targeted exploits.",
                ssh_banner[:500],
                "Use minimal banner / Match blocks; rate-limit; key-only auth; patch OpenSSH.",
                "CWE-200",
                target,
            )
        )

    if not web:
        out = findings + (extra_findings or []) + nuclei
        return out

    https_block = web.get("https") or {}
    hdrs = https_block.get("headers") or {}

    if web.get("cleartext_reachable"):
        findings.append(
            _finding(
                "HTTP-CLEARTEXT-AVAILABLE",
                "medium",
                "transport_security",
                "HTTP endpoint responds (cleartext)",
                "Traffic and cookies may be observed or modified on untrusted networks without strict downgrade controls.",
                (web.get("http") or {}).get("final_url") or "",
                "Redirect HTTP to HTTPS; enable HSTS; avoid mixed content; mark cookies Secure.",
                "CWE-319",
                target,
            )
        )

    for hname, cwe, why in SECURITY_HEADERS:
        if hname.lower() not in hdrs:
            sev = "high" if hname == "Strict-Transport-Security" else "medium"
            findings.append(
                _finding(
                    f"HDR-MISSING-{hname.upper().replace('-', '_')}",
                    sev,
                    "http_headers",
                    f"Missing security header: {hname}",
                    why,
                    https_block.get("final_url") or web.get("base", ""),
                    f"Configure {hname} on reverse proxy or application responses.",
                    cwe,
                    target,
                    "https://owasp.org/www-project-secure-headers/",
                )
            )

    ma = web.get("hsts_max_age")
    if ma is not None and ma < 10368000:
        findings.append(
            _finding(
                "HSTS-SHORT-MAXAGE",
                "low",
                "transport_security",
                "HSTS max-age shorter than ~120 days",
                "Short max-age reduces protection window after first visit.",
                f"max-age={ma}",
                "Use at least 31536000 (1 year) for stable HTTPS properties; consider preload carefully.",
                "CWE-319",
                target,
            )
        )

    for leak_hdr in ("server", "x-powered-by", "x-aspnet-version"):
        if leak_hdr in hdrs:
            findings.append(
                _finding(
                    f"INFO-DISCLOSURE-{leak_hdr.upper().replace('-', '_')}",
                    "low",
                    "information_disclosure",
                    f"Technology stack disclosure: {leak_hdr}",
                    "Helps attackers choose exploits and version-specific payloads.",
                    f"{leak_hdr}: {hdrs[leak_hdr][:500]}",
                    "Remove or genericize headers at the edge.",
                    "CWE-200",
                    target,
                )
            )

    opts = web.get("options_https") or {}
    allow = (opts.get("headers") or {}).get("allow")
    if allow and isinstance(allow, str):
        methods = {x.strip().upper() for x in allow.split(",") if x.strip()}
        risky = {"TRACE", "TRACK", "PUT", "DELETE", "PATCH"}
        dangerous = sorted(methods & risky)
        if dangerous:
            findings.append(
                _finding(
                    "HTTP-DANGEROUS-ALLOW-METHODS",
                    "medium",
                    "http_methods",
                    "Potentially dangerous HTTP methods advertised (Allow)",
                    "Unneeded methods increase attack surface especially with auth bugs.",
                    f"Allow={allow[:400]!r}; flagged={','.join(dangerous)}",
                    "Disable TRACE/TRACK; restrict PUT/DELETE/PATCH to authenticated routes only.",
                    "CWE-650",
                    target,
                )
            )

    trace = web.get("trace_https") or {}
    ts = trace.get("status")
    if ts == 200:
        findings.append(
            _finding(
                "HTTP-TRACE-ENABLED",
                "medium",
                "http_methods",
                "HTTP TRACE appears enabled",
                "Cross-site tracing (XST) can leak headers including cookies in legacy clients.",
                trace.get("final_url") or "",
                "Disable TRACE at web server / load balancer.",
                "CWE-16",
                target,
                "https://owasp.org/www-community/attacks/Cross_Site_Tracing",
            )
        )

    sc = hdrs.get("set-cookie")
    if sc:
        parts = re.split(r",\s*(?=[A-Za-z0-9_\-]+=)", sc)
        findings.extend(analyze_cookies(parts, target))
    if extra_findings:
        findings.extend(extra_findings)
    findings.extend(nuclei)
    return findings


def sort_findings(rows: list[dict]) -> list[dict]:
    return sorted(
        rows,
        key=lambda r: (SEVERITY_ORDER.get(r.get("severity", "info"), 99), r.get("finding_id", "")),
    )


def write_findings_csv(path: str, findings: list[dict]) -> None:
    fields = [
        "detected_at",
        "target",
        "severity",
        "category",
        "finding_id",
        "cwe",
        "cve",
        "title",
        "description",
        "evidence",
        "remediation",
        "references",
    ]
    with open(path, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=fields, extrasaction="ignore")
        w.writeheader()
        for row in sort_findings(findings):
            w.writerow(row)


def run_scan(
    target: str,
    timeout: float,
    skip_web: bool,
    with_nuclei: bool,
    nuclei_timeout: int,
    nuclei_tags: str = "",
) -> ScanResult:
    host, base, tls_port = parse_target(target)
    r = ScanResult(host=host, tls_port=tls_port)
    r.resolved_ips = resolve_host(host)
    r.info.append(f"Resolved {host} -> {', '.join(r.resolved_ips)}")

    port_numbers = {p for p, _, _ in COMMON_PORTS}
    r.open_ports = scan_ports(host, port_numbers, timeout)

    ssh_banner = None
    if any(x["port"] == 22 for x in r.open_ports):
        ssh_banner = grab_ssh_banner(host, timeout)

    r.tls = check_tls(host, tls_port, timeout)
    r.tls_deprecated = probe_deprecated_tls(host, tls_port, timeout)

    web: dict = {}
    nuclei_findings: list[dict] = []
    nuclei_raw: list[str] = []
    def _https_url_from_base(b: str) -> str:
        p = urllib.parse.urlparse(b)
        return urllib.parse.urlunparse(
            ("https", p.netloc, p.path or "/", p.params, p.query, p.fragment)
        )

    extra_combined: list[dict] = []
    net_detail, net_findings = analyze_target_network(r.resolved_ips, host, target)
    r.network = net_detail
    _res_rows = net_detail.get("resolved") or []
    _net_bits = ", ".join(f"{r['ip']}={r['class']}" for r in _res_rows) or "(no IPs)"
    r.info.append(f"Network (DNS): {net_detail.get('summary', 'unknown')} — {_net_bits}")
    extra_combined.extend(net_findings)

    dns_detail, dns_findings = dns_recon(host, min(timeout, 6.0), target)
    r.dns = dns_detail
    extra_combined.extend(dns_findings)

    db_rows, db_findings = probe_database_services(host, r.open_ports, timeout, target)
    r.db_probes = db_rows
    extra_combined.extend(db_findings)

    if not skip_web and base:
        r.web = analyze_web(base, timeout)
        https_block = r.web.get("https") or {}
        if https_block:
            probes, leak_findings = scan_endpoint_leaks_and_storage(
                https_block, timeout, target, http_block=r.web.get("http")
            )
            r.web["storage_probes"] = probes
            extra_combined.extend(leak_findings)
            surf_rows, surf_findings = scan_api_fingerprint_abuse_surface(r.web, base, target, timeout)
            r.web["surface_probes"] = surf_rows
            extra_combined.extend(surf_findings)
        if with_nuclei:
            nuclei_findings, nuclei_raw = run_nuclei(
                _https_url_from_base(base), nuclei_timeout, tags=nuclei_tags
            )
            r.nuclei_raw = nuclei_raw
    elif with_nuclei and base:
        nuclei_findings, nuclei_raw = run_nuclei(
            _https_url_from_base(base), nuclei_timeout, tags=nuclei_tags
        )
        r.nuclei_raw = nuclei_raw

    r.findings = build_findings(
        target=target,
        host=host,
        tls_port=tls_port,
        resolved_ips=r.resolved_ips,
        open_ports=r.open_ports,
        tls=r.tls,
        tls_deprecated=r.tls_deprecated,
        web=r.web,
        ssh_banner=ssh_banner,
        nuclei=nuclei_findings,
        extra_findings=extra_combined,
    )
    return r


def result_to_dict(r: ScanResult) -> dict:
    return {
        "host": r.host,
        "tls_port": r.tls_port,
        "resolved_ips": r.resolved_ips,
        "open_ports": r.open_ports,
        "network": r.network,
        "dns": r.dns,
        "db_probes": r.db_probes,
        "web": r.web,
        "tls": r.tls,
        "tls_deprecated": r.tls_deprecated,
        "findings": r.findings,
        "info": r.info,
        "nuclei_raw": r.nuclei_raw,
    }


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Security assessment with structured findings and CSV export."
    )
    parser.add_argument(
        "target",
        nargs="?",
        default=None,
        help="Hostname or URL, e.g. example.com or https://example.com/path",
    )
    parser.add_argument("--timeout", type=float, default=3.0, help="Per-connection timeout (default: 3)")
    parser.add_argument("--json", action="store_true", help="Print JSON including raw nuclei lines")
    parser.add_argument("--no-web", action="store_true", help="Skip HTTP(S) checks; still runs TLS on tls port")
    parser.add_argument(
        "--csv",
        metavar="FILE",
        nargs="?",
        const="__auto__",
        default=None,
        help="CSV path; omit for auto-named file; use --csv without value for auto name; --no-csv disables",
    )
    parser.add_argument("--no-csv", action="store_true", help="Do not write CSV (overrides --csv)")
    parser.add_argument(
        "--with-nuclei",
        action="store_true",
        help="Run nuclei against HTTPS URL; CVE column filled from template output (use --nuclei-tags cve for CVE-tagged templates)",
    )
    parser.add_argument(
        "--nuclei-timeout",
        type=int,
        default=120,
        help="Max seconds for nuclei subprocess (default: 120)",
    )
    parser.add_argument(
        "--nuclei-tags",
        default="",
        metavar="TAGS",
        help="Nuclei -tags value (e.g. cve or cve,kev) so templates include CVE metadata; empty runs all templates",
    )
    args = parser.parse_args()

    target = args.target or (sys.stdin.readline().strip() if not sys.stdin.isatty() else "")
    if not target:
        parser.print_help()
        print("\nError: pass a target as an argument or pipe one line on stdin.", file=sys.stderr)
        sys.exit(2)

    try:
        result = run_scan(
            target,
            args.timeout,
            skip_web=args.no_web,
            with_nuclei=args.with_nuclei,
            nuclei_timeout=args.nuclei_timeout,
            nuclei_tags=args.nuclei_tags,
        )
    except (ValueError, SystemExit) as e:
        print(str(e), file=sys.stderr)
        sys.exit(1)

    csv_path: str | None = None
    if not args.no_csv:
        if args.csv and args.csv != "__auto__":
            csv_path = args.csv
        else:
            safe = re.sub(r"[^\w\-.]+", "_", result.host)[:80]
            csv_path = f"security_findings_{safe}_{datetime.now(timezone.utc).strftime('%Y%m%d_%H%M%S')}.csv"

    if not args.no_csv and csv_path:
        write_findings_csv(csv_path, result.findings)
        print(f"Wrote CSV: {csv_path}", file=sys.stderr)

    if args.with_nuclei:
        nuc_fs = [f for f in result.findings if str(f.get("finding_id", "")).startswith("NUCLEI-")]
        if nuc_fs and not any((f.get("cve") or "").strip() for f in nuc_fs):
            print(
                "Note: Nuclei matches had no CVE in output. Try --nuclei-tags cve (or cve,kev) and "
                "update templates (nuclei -update-templates).",
                file=sys.stderr,
            )

    if args.json:
        print(json.dumps(result_to_dict(result), indent=2))
        return

    print(f"Target: {result.host} (TLS port {result.tls_port})")
    for line in result.info:
        print(f"  {line}")

    nw = result.network or {}
    print("\nFocus — network / DB URLs / public storage:")
    print(f"  DNS IP classes: {nw.get('summary', '?')}")
    for row in nw.get("resolved") or []:
        print(f"    {row.get('ip')}: {row.get('class')}")
    if nw.get("scanner_local_ipv4"):
        print(f"  Scanner local egress IPv4 (not your WAN): {nw.get('scanner_local_ipv4')}")
    db_url_hits = [
        f
        for f in result.findings
        if "LEAK-CONN-" in str(f.get("finding_id", ""))
        or "LEAK-DBURL-" in str(f.get("finding_id", ""))
        or f.get("category") == "database_url_exposure"
    ]
    if db_url_hits:
        print("  DB connection material in HTTP response(s):")
        for f in db_url_hits[:8]:
            print(f"    [{f.get('severity')}] {f.get('finding_id')}: {f.get('evidence', '')[:120]}")
    else:
        print("  DB URLs in page: (none detected in HTTPS+HTTP bodies)")
    sp = (result.web or {}).get("storage_probes") or []
    risky = [p for p in sp if p.get("anonymous_risk") in ("critical", "high", "medium")]
    if risky:
        print("  Object storage — possible public/ACL issue:")
        for p in risky[:6]:
            print(f"    {p.get('provider')} {p.get('anonymous_risk')}: {str(p.get('url', ''))[:90]}")
    elif sp:
        print("  Object storage: probed URLs; no critical/high/medium anonymous risk from probes")
    else:
        print("  Object storage: (no storage URLs found in bodies to probe)")

    if result.dns.get("checked_names"):
        print("\nDNS (dig TXT/CNAME/MX):")
        print(f"  names checked: {', '.join(result.dns['checked_names'])}")
        if result.dns.get("txt"):
            for n, t in result.dns["txt"][:6]:
                print(f"  TXT {n}: {t[:120]}")
        if result.dns.get("cname"):
            for n, c in result.dns["cname"][:6]:
                print(f"  CNAME {n}: {c[:120]}")
        if not result.dns.get("dig_available"):
            print("  (install `dig` for full TXT/CNAME/MX — e.g. brew install bind)")

    if result.db_probes:
        print("\nDatabase / API probes (open ports only):")
        for row in result.db_probes[:12]:
            print(f"  {row}")

    print("\nOpen ports (probed list):")
    if not result.open_ports:
        print("  (none from this vantage)")
    else:
        for row in result.open_ports:
            print(f"  {row['port']}/tcp  {row['service']}")

    if result.tls:
        print("\nTLS summary:")
        for k in ("ok", "version", "cipher", "cert_days_remaining", "cert_problem", "error", "weak_cipher"):
            v = result.tls.get(k)
            if v is not None:
                print(f"  {k}: {v}")

    if result.tls_deprecated:
        print("\nDeprecated TLS probes:")
        for row in result.tls_deprecated:
            print(f"  {row}")

    if result.web:
        print("\nHTTP(S):")
        for key in ("https", "http", "trace_https"):
            b = result.web.get(key)
            if b:
                print(f"  {key}: status={b.get('status')} err={b.get('error')!r}")

    if sp:
        print("\nCloud storage probes (URLs seen on your page → anonymous GET):")
        for row in sp[:12]:
            print(
                f"  {row.get('provider')}: status={row.get('get_status')} "
                f"risk={row.get('anonymous_risk')!r} {row.get('url', '')[:100]}"
            )

    surf = (result.web or {}).get("surface_probes") or []
    if surf:
        print(
            "\nAttack-surface probes (swagger, actuator, .env, graphql, …; "
            "unprotected routes incl. /, /admin, /metrics, …):"
        )
        for row in surf[:16]:
            label = row.get("path") or row.get("kind")
            print(f"  {label}: status={row.get('status')} {row.get('url', '')[:90]}")

    print("\nFindings (by severity):")
    for f in sort_findings(result.findings):
        cve_s = f" | CVE: {f['cve']}" if f.get("cve") else ""
        print(f"  [{f['severity'].upper()}] {f['finding_id']}: {f['title']}{cve_s}")

    if args.with_nuclei and result.nuclei_raw:
        print("\nNuclei stderr / notes:")
        for line in result.nuclei_raw[:5]:
            print(f"  {line[:200]}")

    print(
        "\nNote: Template scanners can false-positive. Correlate with your architecture, "
        "and only scan systems you are authorized to test."
    )


if __name__ == "__main__":
    main()
