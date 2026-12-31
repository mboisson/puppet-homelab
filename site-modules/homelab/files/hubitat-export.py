#!/usr/bin/env python3
"""Export Hubitat Elevation code, rules, devices & hub metadata to Git.

Managed by Puppet (homelab::hubitat_export).

Pure Python 3 standard library implementation (zero external pip dependencies).
Reads configuration and optional Hub Login Security credentials from
--config (default: /etc/homelab/hubitat-export/config.json, 0600), exports deterministic diff-friendly files with
automatic secret redaction and volatile runtime-field stripping, commits only
when content changes, and pushes to the configured private Git repository when
the write deploy key is installed.

Usage:
  hubitat-export.py [--config PATH] [--dry-run] [--probe] [--no-push] [--hub NAME]
"""

import argparse
import fcntl
import html
import http.cookiejar
import json
import os
import pathlib
import re
import shutil
import ssl
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

DEFAULT_CONFIG_PATH = pathlib.Path("/etc/homelab/hubitat-export/config.json")
CONFIG_PATH = DEFAULT_CONFIG_PATH
DEFAULT_LOCK_FILE = pathlib.Path("/run/lock/homelab-hubitat-export.lock")
LOCK_FILE = DEFAULT_LOCK_FILE

# Case-insensitive substrings in setting/state keys whose non-empty string
# values are treated as secrets and replaced with "<REDACTED>".
SECRET_KEY_SUBSTRINGS = (
    "password",
    "passwd",
    "pwd",
    "secret",
    "token",
    "apikey",
    "api_key",
    "authorization",
    "authheader",
    "auth_header",
    "authkey",
    "auth_key",
    "cookie",
    "private_key",
    "privatekey",
    "webhook",
    "passcode",
    "bearer",
    "pushover",
    "smtp_pass",
    "smtppass",
    "clientsecret",
    "client_secret",
    "accesskey",
    "access_key",
    "signingkey",
    "signing_key",
    "encryptionkey",
    "encryption_key",
)

SECRET_KEY_EXACT = frozenset({
    "pin",
    "auth",
    "oauth",
    "latitude",
    "longitude",
    "lat",
    "lon",
    "lng",
    "zipcode",
    "postalcode",
})

# Volatile runtime keys that change frequently without meaningful config edits
# and would otherwise create noisy daily Git commits.
VOLATILE_KEYS = frozenset({
    "lastupdated",
    "lastupdate",
    "lastactivity",
    "lastactivitytime",
    "lastrun",
    "lastruntime",
    "nextrun",
    "nextruntime",
    "prevrun",
    "prevruntime",
    "scheduledjobs",
    "runtimestats",
    "uptime",
    "freememory",
    "cpuload",
    "cpu5min",
    "lqi",
    "rssi",
    "incost",
    "outcost",
    "age",
    "lasteventtime",
    "lastevent",
    "lastevtname",
    "lastevtvalue",
    "lastevtdate",
    "lastevttime",
    "lastevtdevid",
    "lastevttext",
    "prevstate",
    "exectime",
    "totaltime",
    "runcount",
    "timestamp",
    "currenttime",
    "sunrise",
    "sunset",
    "timemillis",
    "now",
    "versiontimestamp",
    "neighbortable",
    "routetable",
    "childdata",
    "currentstates",
    "state_timestamp",
    "hubtime",
    "servertime",
    "lastseen",
    "datecreated",
    "lastmodified",
})

SECRET_QUERY_PARAMS = frozenset({
    "access_token",
    "token",
    "api_key",
    "apikey",
    "key",
    "secret",
    "password",
    "passwd",
    "sig",
    "signature",
    "auth",
})

PEM_RE = re.compile(r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----.*?-----END [A-Z0-9 ]*PRIVATE KEY-----", re.S)
JWT_RE = re.compile(r"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b")
GH_TOKEN_RE = re.compile(r"\b(?:ghp|gho|ghu|ghs|ghr|github_pat)_[A-Za-z0-9_]{10,}\b")
BEARER_RE = re.compile(r"(?i)\bBearer\s+[A-Za-z0-9._~+/=-]{12,}")
URL_CREDS_RE = re.compile(r"(https?://)([^/\s:@]+):([^/\s@]+)@")
URL_RE = re.compile(r"https?://[^\s\"'<>]+")
LOGIN_HTML_RE = re.compile(r"<title>\s*Login\b|action=[\"']/login[\"']", re.I)


class HubitatAuthError(RuntimeError):
    """Raised when Hubitat Hub Login Security rejects or redirects requests."""


def slugify(text: str, max_len: int = 80) -> str:
    s = html.unescape(str(text or "")).strip().lower()
    s = re.sub(r"[^a-z0-9]+", "-", s).strip("-")
    if not s:
        s = "unnamed"
    if len(s) > max_len:
        s = s[:max_len].rstrip("-") or "unnamed"
    return s


def is_secret_key(key_name) -> bool:
    if not key_name:
        return False
    low = str(key_name).strip().lower()
    if low in SECRET_KEY_EXACT:
        return True
    return any(sub in low for sub in SECRET_KEY_SUBSTRINGS)


def is_volatile_key(key_name) -> bool:
    if not key_name:
        return False
    return str(key_name).strip().lower() in VOLATILE_KEYS


def redact_url_string(url_str: str) -> str:
    """Scrub basic-auth credentials and sensitive query params from a URL."""
    cleaned = URL_CREDS_RE.sub(r"\1<REDACTED>:<REDACTED>@", url_str)
    try:
        parsed = urllib.parse.urlsplit(cleaned)
    except Exception:
        return cleaned
    if not parsed.query:
        return cleaned
    pairs = urllib.parse.parse_qsl(parsed.query, keep_blank_values=True)
    changed = False
    new_pairs = []
    for k, v in pairs:
        if (k.lower() in SECRET_QUERY_PARAMS or is_secret_key(k)) and v:
            new_pairs.append((k, "<REDACTED>"))
            changed = True
        else:
            new_pairs.append((k, v))
    if not changed:
        return cleaned
    new_query = urllib.parse.urlencode(new_pairs, safe="<>")
    return urllib.parse.urlunsplit((parsed.scheme, parsed.netloc, parsed.path, new_query, parsed.fragment))


def redact_string(val: str) -> str:
    if not val:
        return val
    out = PEM_RE.sub("<REDACTED_PRIVATE_KEY>", val)
    out = JWT_RE.sub("<REDACTED_JWT>", out)
    out = GH_TOKEN_RE.sub("<REDACTED_TOKEN>", out)
    out = BEARER_RE.sub("Bearer <REDACTED>", out)
    out = URL_RE.sub(lambda m: redact_url_string(m.group(0)), out)
    return out


def sanitize_obj(obj, redact_secrets: bool = True, strip_volatile: bool = True, key_hint=None):
    """Recursively strip volatile runtime fields and redact secret values."""
    if isinstance(obj, dict):
        # Hubitat appSettings entries often look like {"name": "apiKey", "value": "...", "type": "password"}
        entry_name = obj.get("name") if isinstance(obj.get("name"), str) else None
        entry_type = str(obj.get("type") or "").lower()
        is_secret_entry = redact_secrets and (
            entry_type == "password" or is_secret_key(entry_name)
        )
        out = {}
        for k in sorted(obj.keys(), key=lambda x: str(x)):
            if strip_volatile and is_volatile_key(k):
                continue
            v = obj[k]
            if is_secret_entry and str(k).lower() in ("value", "val", "defaultvalue") and isinstance(v, str) and v.strip():
                out[k] = "<REDACTED>"
                continue
            if redact_secrets and is_secret_key(k):
                if isinstance(v, str) and v.strip():
                    out[k] = "<REDACTED>"
                elif isinstance(v, (int, float)) and not isinstance(v, bool) and str(k).lower() in (
                    "latitude", "longitude", "lat", "lon", "lng", "pin"
                ):
                    out[k] = "<REDACTED>"
                elif isinstance(v, dict):
                    out[k] = sanitize_obj(v, redact_secrets=redact_secrets, strip_volatile=strip_volatile, key_hint=k)
                elif isinstance(v, list):
                    out[k] = [
                        "<REDACTED>" if (isinstance(item, str) and item.strip()) else sanitize_obj(item, redact_secrets, strip_volatile, k)
                        for item in v
                    ]
                else:
                    out[k] = v
                continue
            out[k] = sanitize_obj(v, redact_secrets=redact_secrets, strip_volatile=strip_volatile, key_hint=k)
        return out

    if isinstance(obj, list):
        return [
            sanitize_obj(item, redact_secrets=redact_secrets, strip_volatile=strip_volatile, key_hint=key_hint)
            for item in obj
        ]

    if isinstance(obj, str):
        if redact_secrets:
            if is_secret_key(key_hint) and obj.strip():
                return "<REDACTED>"
            return redact_string(obj)
        return obj

    return obj


def normalize_groovy(source: str) -> str:
    text = str(source or "").replace("\r\n", "\n").replace("\r", "\n")
    return text.rstrip("\n") + "\n"


def format_json(data) -> str:
    return json.dumps(data, indent=2, sort_keys=True, ensure_ascii=False) + "\n"


def looks_like_login_page(content_type: str, body_bytes: bytes) -> bool:
    ct = (content_type or "").lower()
    head = body_bytes[:4096].decode("utf-8", errors="replace")
    if "html" in ct or head.lstrip().lower().startswith(("<!doctype", "<html")):
        if LOGIN_HTML_RE.search(head):
            return True
    return False


class HubitatClient:
    """Minimal stdlib HTTP client for a Hubitat Elevation hub."""

    def __init__(
        self,
        base_url: str,
        username=None,
        password=None,
        timeout: int = 30,
        insecure_tls: bool = False,
    ):
        self.base_url = str(base_url or "").rstrip("/")
        self.username = username
        self.password = password
        self.timeout = int(timeout or 30)
        self.insecure_tls = bool(insecure_tls)
        self.jar = http.cookiejar.CookieJar()
        handlers = [urllib.request.HTTPCookieProcessor(self.jar)]
        if self.insecure_tls:
            ctx = ssl.create_default_context()
            ctx.check_hostname = False
            ctx.verify_mode = ssl.CERT_NONE
            handlers.append(urllib.request.HTTPSHandler(context=ctx))
        self.opener = urllib.request.build_opener(*handlers)

    def login(self):
        if not (self.username and self.password):
            return
        payload = urllib.parse.urlencode({
            "username": self.username,
            "password": self.password,
            "submit": "Login",
        }).encode("utf-8")
        req = urllib.request.Request(
            f"{self.base_url}/login",
            data=payload,
            headers={
                "Content-Type": "application/x-www-form-urlencoded",
                "User-Agent": "homelab-hubitat-export/1.0",
            },
            method="POST",
        )
        with self.opener.open(req, timeout=self.timeout) as resp:
            body = resp.read(8192)
            ct = resp.headers.get("Content-Type", "")
            if looks_like_login_page(ct, body) and not list(self.jar):
                raise HubitatAuthError("Hubitat login failed (check username/password in data/secrets.eyaml)")

    def fetch(self, path: str, allow_missing: bool = False):
        url = self.base_url + path
        req = urllib.request.Request(url, headers={"User-Agent": "homelab-hubitat-export/1.0"}, method="GET")
        try:
            with self.opener.open(req, timeout=self.timeout) as resp:
                body = resp.read()
                ct = resp.headers.get("Content-Type", "")
                status = getattr(resp, "status", 200)
        except urllib.error.HTTPError as exc:
            if allow_missing and exc.code in (400, 404, 405, 500):
                return None, exc.code, ""
            if exc.code in (401, 403):
                raise HubitatAuthError(f"HTTP {exc.code} on {path} (check Hub Login Security credentials)") from exc
            raise
        if looks_like_login_page(ct, body):
            raise HubitatAuthError(
                f"Redirected to Hubitat login page on {path} "
                "(set username/password under homelab::hubitat_hubs in secrets.eyaml)"
            )
        return body, status, ct

    def get_json(self, path: str, allow_missing: bool = False):
        body, status, _ct = self.fetch(path, allow_missing=allow_missing)
        if body is None:
            return None
        text = body.decode("utf-8", errors="replace").strip()
        if not text:
            return None
        try:
            return json.loads(text)
        except ValueError:
            if allow_missing:
                return None
            raise

    def get_text(self, path: str, allow_missing: bool = False):
        body, _status, _ct = self.fetch(path, allow_missing=allow_missing)
        if body is None:
            return None
        return body.decode("utf-8", errors="replace")


def parse_code_list_html(html_text: str, kind: str) -> list:
    """Fallback HTML parser for /app/list or /driver/list."""
    # Matches links like <a href="/app/editor/12">My App</a> or /driver/editor/34
    pattern = re.compile(
        rf'href=["\']/{re.escape(kind)}/editor/(\d+)["\'][^>]*>(.*?)</a>',
        re.I | re.S,
    )
    seen = {}
    for m in pattern.finditer(html_text or ""):
        item_id = int(m.group(1))
        name = re.sub(r"<[^>]+>", "", m.group(2))
        name = html.unescape(name).strip()
        if item_id not in seen:
            seen[item_id] = {"id": item_id, "name": name or f"{kind}-{item_id}"}
    return [seen[k] for k in sorted(seen.keys())]


def parse_installed_apps_html(html_text: str) -> list:
    """Fallback HTML parser for /installedapp/list."""
    pattern = re.compile(
        r'href=["\']/installedapp/(?:configure|status)/(\d+)["\'][^>]*>(.*?)</a>',
        re.I | re.S,
    )
    seen = {}
    for m in pattern.finditer(html_text or ""):
        app_id = int(m.group(1))
        label = re.sub(r"<[^>]+>", "", m.group(2))
        label = html.unescape(label).strip()
        if app_id not in seen:
            seen[app_id] = {"id": app_id, "title": label or f"app-{app_id}", "type": "unknown"}
    return [seen[k] for k in sorted(seen.keys())]


def normalize_user_code_items(raw_data) -> list:
    """Normalize /hub2/userAppTypes or /hub2/userDeviceTypes JSON payloads."""
    items = []
    if isinstance(raw_data, dict):
        for key in ("apps", "drivers", "appTypes", "deviceTypes", "data", "items"):
            if isinstance(raw_data.get(key), list):
                raw_data = raw_data[key]
                break
    if not isinstance(raw_data, list):
        return []
    for entry in raw_data:
        if not isinstance(entry, dict):
            continue
        item_id = entry.get("id")
        if item_id is None:
            continue
        try:
            item_id_int = int(item_id)
        except (TypeError, ValueError):
            continue
        items.append({
            "id": item_id_int,
            "name": str(entry.get("name") or entry.get("title") or f"item-{item_id_int}").strip(),
            "namespace": str(entry.get("namespace") or "").strip(),
            "oauth": bool(entry.get("oauth", False)),
            "version": entry.get("version"),
        })
    items.sort(key=lambda x: x["id"])
    return items


def flatten_installed_apps(raw_data, parent_id=None) -> list:
    """Flatten hierarchical /hub2/appsList payloads into a sorted list."""
    out = []
    if isinstance(raw_data, dict):
        for key in ("apps", "data", "items"):
            if isinstance(raw_data.get(key), list):
                raw_data = raw_data[key]
                break
    if not isinstance(raw_data, list):
        return out
    for node in raw_data:
        if not isinstance(node, dict):
            continue
        # Hubitat /hub2/appsList items sometimes wrap metadata under "data"
        meta = node.get("data") if isinstance(node.get("data"), dict) else node
        raw_id = meta.get("id", node.get("id"))
        if raw_id is not None:
            try:
                app_id = int(raw_id)
                out.append({
                    "id": app_id,
                    "title": str(
                        meta.get("label") or meta.get("title") or meta.get("name") or f"app-{app_id}"
                    ).strip(),
                    "type": str(
                        meta.get("type") or meta.get("appTypeName") or meta.get("name") or "unknown"
                    ).strip(),
                    "parentAppId": meta.get("parentAppId", parent_id),
                    "disabled": bool(meta.get("disabled", False)),
                })
                cur_parent = app_id
            except (TypeError, ValueError):
                cur_parent = parent_id
        else:
            cur_parent = parent_id
        children = node.get("children") or meta.get("children") or []
        if isinstance(children, list) and children:
            out.extend(flatten_installed_apps(children, parent_id=cur_parent))
    # Deduplicate by id preserving first entry
    dedup = {}
    for item in out:
        dedup.setdefault(item["id"], item)
    return [dedup[k] for k in sorted(dedup.keys())]


def extract_code_source(body_bytes: bytes) -> str:
    """Extract Groovy source code from /app/ajax/code or /driver/ajax/code response."""
    text = body_bytes.decode("utf-8", errors="replace")
    stripped = text.lstrip()
    if stripped.startswith("{"):
        try:
            parsed = json.loads(text)
            if isinstance(parsed, dict):
                for key in ("source", "code"):
                    if isinstance(parsed.get(key), str):
                        return parsed[key]
        except ValueError:
            pass
    return text


def list_user_code(client: HubitatClient, kind: str) -> list:
    json_path = "/hub2/userAppTypes" if kind == "app" else "/hub2/userDeviceTypes"
    raw = client.get_json(json_path, allow_missing=True)
    items = normalize_user_code_items(raw)
    if items:
        return items
    html_text = client.get_text(f"/{kind}/list", allow_missing=True)
    return parse_code_list_html(html_text or "", kind)


def list_installed_apps(client: HubitatClient) -> list:
    raw = client.get_json("/hub2/appsList", allow_missing=True)
    items = flatten_installed_apps(raw)
    if items:
        return items
    html_text = client.get_text("/installedapp/list", allow_missing=True)
    return parse_installed_apps_html(html_text or "")


def fetch_devices_list(client: HubitatClient) -> list:
    for path in ("/hub2/devicesList", "/device/listJson?capability=capability.*"):
        raw = client.get_json(path, allow_missing=True)
        if raw is None:
            continue
        if isinstance(raw, dict):
            for key in ("devices", "data", "items"):
                if isinstance(raw.get(key), list):
                    raw = raw[key]
                    break
        if isinstance(raw, list):
            normalized = []
            for entry in raw:
                if not isinstance(entry, dict):
                    continue
                meta = entry.get("data") if isinstance(entry.get("data"), dict) else entry
                normalized.append(meta)
            normalized.sort(key=lambda d: (int(d["id"]) if str(d.get("id", "")).isdigit() else 0, str(d.get("name", ""))))
            return normalized
    return []


def export_hub(hub_name: str, hub_cfg: dict, cfg: dict, dest_dir: pathlib.Path) -> dict:
    """Export one Hubitat hub into dest_dir and return summary counts."""
    client = HubitatClient(
        base_url=hub_cfg["url"],
        username=hub_cfg.get("username"),
        password=hub_cfg.get("password"),
        timeout=int(hub_cfg.get("timeout_seconds") or 30),
        insecure_tls=bool(hub_cfg.get("insecure_tls", False)),
    )
    client.login()

    redact = bool(cfg.get("redact_secrets", True))
    dest_dir.mkdir(parents=True, exist_ok=True)
    counts = {
        "apps_code": 0,
        "drivers_code": 0,
        "installed_apps": 0,
        "devices": 0,
    }

    # 1. User Groovy Apps
    if cfg.get("export_apps_code", True):
        apps_dir = dest_dir / "apps-code"
        apps_dir.mkdir(parents=True, exist_ok=True)
        app_items = list_user_code(client, "app")
        index = []
        for item in app_items:
            app_id = item["id"]
            body, _st, _ct = client.fetch(f"/app/ajax/code?id={app_id}", allow_missing=True)
            if body is None:
                continue
            source = extract_code_source(body)
            filename = f"{slugify(item['name'])}__{app_id}.groovy"
            (apps_dir / filename).write_text(normalize_groovy(source), encoding="utf-8")
            index.append({
                "id": app_id,
                "name": item["name"],
                "namespace": item.get("namespace", ""),
                "oauth": bool(item.get("oauth", False)),
                "file": filename,
            })
        (apps_dir / "index.json").write_text(format_json(index), encoding="utf-8")
        counts["apps_code"] = len(index)

    # 2. User Groovy Drivers
    if cfg.get("export_drivers_code", True):
        drivers_dir = dest_dir / "drivers-code"
        drivers_dir.mkdir(parents=True, exist_ok=True)
        driver_items = list_user_code(client, "driver")
        index = []
        for item in driver_items:
            drv_id = item["id"]
            body, _st, _ct = client.fetch(f"/driver/ajax/code?id={drv_id}", allow_missing=True)
            if body is None:
                continue
            source = extract_code_source(body)
            filename = f"{slugify(item['name'])}__{drv_id}.groovy"
            (drivers_dir / filename).write_text(normalize_groovy(source), encoding="utf-8")
            index.append({
                "id": drv_id,
                "name": item["name"],
                "namespace": item.get("namespace", ""),
                "file": filename,
            })
        (drivers_dir / "index.json").write_text(format_json(index), encoding="utf-8")
        counts["drivers_code"] = len(index)

    # 3. Installed Apps & Rule Machine configurations
    if cfg.get("export_installed_apps", True):
        inst_dir = dest_dir / "installed-apps"
        inst_dir.mkdir(parents=True, exist_ok=True)
        installed = list_installed_apps(client)
        index = []
        for item in installed:
            app_id = item["id"]
            status_data = client.get_json(f"/installedapp/statusJson/{app_id}", allow_missing=True)
            if status_data is None:
                status_data = client.get_json(f"/installedapp/configure/json/{app_id}", allow_missing=True)
            app_type = item.get("type") or "unknown"
            if isinstance(status_data, dict):
                app_type = str(
                    status_data.get("appTypeName")
                    or status_data.get("type")
                    or status_data.get("name")
                    or app_type
                ).strip()
            type_slug = slugify(app_type, max_len=50)
            label_slug = slugify(item.get("title") or f"app-{app_id}", max_len=60)
            rel_path = f"{type_slug}/{label_slug}__{app_id}.json"
            out_path = inst_dir / rel_path
            out_path.parent.mkdir(parents=True, exist_ok=True)
            payload = {
                "id": app_id,
                "title": item.get("title"),
                "type": app_type,
                "parentAppId": item.get("parentAppId"),
                "disabled": bool(item.get("disabled", False)),
                "status": sanitize_obj(status_data, redact_secrets=redact, strip_volatile=True)
                if status_data is not None
                else None,
            }
            out_path.write_text(format_json(payload), encoding="utf-8")
            index.append({
                "id": app_id,
                "title": item.get("title"),
                "type": app_type,
                "parentAppId": item.get("parentAppId"),
                "disabled": bool(item.get("disabled", False)),
                "file": rel_path,
            })
        (inst_dir / "index.json").write_text(format_json(index), encoding="utf-8")
        counts["installed_apps"] = len(index)

    # 4. Device Inventory & Zigbee/Z-Wave node tables
    if cfg.get("export_devices", True):
        dev_dir = dest_dir / "devices"
        dev_dir.mkdir(parents=True, exist_ok=True)
        devices = fetch_devices_list(client)
        sanitized_devices = sanitize_obj(devices, redact_secrets=redact, strip_volatile=True)
        (dev_dir / "devices.json").write_text(format_json(sanitized_devices), encoding="utf-8")
        counts["devices"] = len(devices)

        zigbee = client.get_json("/hub/zigbeeDetails/json", allow_missing=True)
        if zigbee is not None:
            (dev_dir / "zigbee.json").write_text(
                format_json(sanitize_obj(zigbee, redact_secrets=redact, strip_volatile=True)),
                encoding="utf-8",
            )
        zwave = client.get_json("/hub/zwaveDetails/json", allow_missing=True)
        if zwave is not None:
            (dev_dir / "zwave.json").write_text(
                format_json(sanitize_obj(zwave, redact_secrets=redact, strip_volatile=True)),
                encoding="utf-8",
            )

    # 5. Hub Details, Modes & Hub Variables
    if cfg.get("export_hub_details", True):
        hub_dir = dest_dir / "hub"
        hub_dir.mkdir(parents=True, exist_ok=True)
        hub_data = client.get_json("/hub2/hubData", allow_missing=True)
        details = client.get_json("/hub/details/json", allow_missing=True)
        combined = {}
        if isinstance(details, dict):
            combined.update(details)
        if isinstance(hub_data, dict):
            combined.update(hub_data)
        if combined:
            sanitized_hub = sanitize_obj(combined, redact_secrets=redact, strip_volatile=True)
            (hub_dir / "details.json").write_text(format_json(sanitized_hub), encoding="utf-8")

    # Deterministic summary (no volatile timestamps so unchanged hubs create zero diff)
    (dest_dir / "export-summary.json").write_text(
        format_json({"hub": hub_name, "counts": counts}),
        encoding="utf-8",
    )
    return counts


def probe_hub(hub_name: str, hub_cfg: dict) -> bool:
    """Read-only endpoint probe for troubleshooting Hubitat firmware compatibility."""
    print(f"==> Probing Hubitat '{hub_name}' ({hub_cfg['url']})...")
    client = HubitatClient(
        base_url=hub_cfg["url"],
        username=hub_cfg.get("username"),
        password=hub_cfg.get("password"),
        timeout=int(hub_cfg.get("timeout_seconds") or 30),
        insecure_tls=bool(hub_cfg.get("insecure_tls", False)),
    )
    client.login()
    endpoints = [
        "/hub2/hubData",
        "/hub/details/json",
        "/hub2/userAppTypes",
        "/hub2/userDeviceTypes",
        "/hub2/appsList",
        "/hub2/devicesList",
        "/hub/zigbeeDetails/json",
        "/hub/zwaveDetails/json",
        "/app/list",
        "/driver/list",
        "/installedapp/list",
    ]
    for ep in endpoints:
        try:
            body, status, ct = client.fetch(ep, allow_missing=True)
            length = len(body) if body is not None else 0
            print(f"  {ep:28s} -> HTTP {status} ({length} bytes, {ct.split(';', 1)[0]})")
        except Exception as exc:
            print(f"  {ep:28s} -> ERROR: {exc}")
    apps = list_user_code(client, "app")
    drivers = list_user_code(client, "driver")
    installed = list_installed_apps(client)
    devices = fetch_devices_list(client)
    print(
        f"  Parsed summary: {len(apps)} user app(s), {len(drivers)} user driver(s), "
        f"{len(installed)} installed app(s), {len(devices)} device(s)"
    )
    return True


def build_git_env(deploy_key_path: str, known_hosts_file: str, author_name: str, author_email: str) -> dict:
    env = dict(os.environ)
    env["GIT_AUTHOR_NAME"] = author_name
    env["GIT_AUTHOR_EMAIL"] = author_email
    env["GIT_COMMITTER_NAME"] = author_name
    env["GIT_COMMITTER_EMAIL"] = author_email
    if deploy_key_path and pathlib.Path(deploy_key_path).is_file():
        ssh_cmd = (
            f"ssh -i {deploy_key_path} "
            "-o IdentitiesOnly=yes "
            f"-o UserKnownHostsFile={known_hosts_file} "
            "-o StrictHostKeyChecking=yes "
            "-o BatchMode=yes"
        )
        env["GIT_SSH_COMMAND"] = ssh_cmd
    return env


def run_git(repo_dir: pathlib.Path, args: list, env: dict, check: bool = True) -> subprocess.CompletedProcess:
    git_bin = shutil.which("git") or "/usr/bin/git"
    return subprocess.run(
        [git_bin, "-C", str(repo_dir)] + args,
        env=env,
        capture_output=True,
        text=True,
        check=check,
    )


MANAGED_EXPORT_DIRS = ("apps-code", "drivers-code", "installed-apps", "devices", "hub")
MANAGED_EXPORT_FILES = ("export-summary.json",)


def ensure_git_repo_initialized(repo_dir: pathlib.Path, repo_url: str, default_branch: str, env: dict):
    """Ensure local Git repo exists and origin points to repo_url."""
    if not (repo_dir / ".git").is_dir():
        repo_dir.mkdir(parents=True, exist_ok=True)
        run_git(repo_dir, ["init", "-b", default_branch], env)
        if repo_url:
            run_git(repo_dir, ["remote", "add", "origin", repo_url], env)
    else:
        cur_url = run_git(repo_dir, ["remote", "get-url", "origin"], env, check=False).stdout.strip()
        if repo_url and cur_url != repo_url:
            if cur_url:
                run_git(repo_dir, ["remote", "set-url", "origin", repo_url], env)
            else:
                run_git(repo_dir, ["remote", "add", "origin", repo_url], env)


def checkout_branch(repo_dir: pathlib.Path, branch: str, can_push: bool, env: dict):
    """Fetch & check out a branch, creating a clean orphan branch if it does not exist yet."""
    remote_exists = False
    if can_push:
        fetch_res = run_git(repo_dir, ["fetch", "--quiet", "origin", branch], env, check=False)
        if fetch_res.returncode == 0:
            chk_remote = run_git(repo_dir, ["rev-parse", "--verify", f"refs/remotes/origin/{branch}"], env, check=False)
            remote_exists = (chk_remote.returncode == 0)

    local_exists = run_git(repo_dir, ["rev-parse", "--verify", f"refs/heads/{branch}"], env, check=False).returncode == 0
    if local_exists:
        run_git(repo_dir, ["checkout", "-q", branch], env)
        if remote_exists:
            run_git(repo_dir, ["merge", "--ff-only", f"origin/{branch}"], env)
    elif remote_exists:
        run_git(repo_dir, ["checkout", "-q", "-b", branch, f"origin/{branch}"], env)
    else:
        run_git(repo_dir, ["checkout", "-q", "--orphan", branch], env)
        run_git(repo_dir, ["rm", "-rf", "-q", "--ignore-unmatch", "."], env, check=False)
        # Clean any untracked managed export paths left over from a previous branch checkout
        for entry in list(repo_dir.iterdir()):
            if entry.name == ".git":
                continue
            if entry.is_dir():
                shutil.rmtree(entry)
            else:
                entry.unlink()


def ensure_branch_readme(repo_dir: pathlib.Path, hub_names: list, dedicated_branch: bool):
    readme = repo_dir / "README.md"
    if readme.exists():
        return
    scope = f"Hubitat hub `{hub_names[0]}`" if dedicated_branch and len(hub_names) == 1 else "Hubitat hubs"
    readme.write_text(
        f"# Hubitat Elevation Configuration Export ({scope})\n\n"
        "Automatically exported by `homelab::hubitat_export`.\n\n"
        "* `apps-code/` — Custom user Groovy app source files\n"
        "* `drivers-code/` — Custom user Groovy driver source files\n"
        "* `installed-apps/` — Rule Machine & installed app configurations (secrets redacted, volatile fields stripped)\n"
        "* `devices/` — Device inventory and Zigbee/Z-Wave node tables\n"
        "* `hub/` — Hub metadata, firmware version, modes, and variables\n",
        encoding="utf-8",
    )


def mirror_hub_dir(src_hub_dir: pathlib.Path, dst_dir: pathlib.Path, at_root: bool = False):
    """Replace exported contents in dst_dir cleanly (preserving .git and custom files at root)."""
    if not at_root:
        if dst_dir.exists():
            shutil.rmtree(dst_dir)
        shutil.copytree(src_hub_dir, dst_dir)
        return

    for dname in MANAGED_EXPORT_DIRS:
        target = dst_dir / dname
        if target.exists():
            shutil.rmtree(target)
    for fname in MANAGED_EXPORT_FILES:
        target = dst_dir / fname
        if target.exists():
            target.unlink()

    for item in src_hub_dir.iterdir():
        dest = dst_dir / item.name
        if item.is_dir():
            shutil.copytree(item, dest)
        else:
            shutil.copy2(item, dest)


def commit_and_push(
    repo_dir: pathlib.Path,
    branch: str,
    exported_hubs: dict,
    can_push: bool,
    env: dict,
) -> tuple:
    """Stage changes, commit if non-empty, and push if deploy key is configured.

    Returns (changed: bool, commit_sha: str, pushed: bool, push_note: str).
    """
    run_git(repo_dir, ["add", "-A"], env)
    status = run_git(repo_dir, ["status", "--porcelain"], env).stdout.strip()
    if not status:
        head = run_git(repo_dir, ["rev-parse", "--short", "HEAD"], env, check=False).stdout.strip()
        return False, head, False, "no changes"

    changed_files = [line[3:].strip() for line in status.splitlines() if len(line) > 3]
    hub_list = ",".join(sorted(exported_hubs.keys()))
    subject = f"hubitat-export({hub_list}): {len(changed_files)} file(s) updated"
    summary_lines = [subject, ""]
    for hname in sorted(exported_hubs.keys()):
        c = exported_hubs[hname]
        summary_lines.append(
            f"- {hname}: {c['apps_code']} apps-code, {c['drivers_code']} drivers-code, "
            f"{c['installed_apps']} installed-apps, {c['devices']} devices"
        )
    run_git(repo_dir, ["commit", "-m", "\n".join(summary_lines)], env)
    commit_sha = run_git(repo_dir, ["rev-parse", "--short", "HEAD"], env).stdout.strip()

    if not can_push:
        return True, commit_sha, False, "deploy key not installed (committed locally only)"

    push_res = run_git(repo_dir, ["push", "-u", "origin", branch], env, check=False)
    if push_res.returncode != 0:
        raise RuntimeError(f"git push ({branch}) failed: {push_res.stderr.strip() or push_res.stdout.strip()}")
    return True, commit_sha, True, f"pushed to {branch}"


def sync_exported_hubs_to_git(
    repo_dir: pathlib.Path,
    repo_url: str,
    default_branch: str,
    all_hubs_cfg: dict,
    exported_hubs: dict,
    staging_root: pathlib.Path,
    can_push: bool,
    env: dict,
) -> dict:
    """Commit & push each hub's staged export to its configured branch.

    When a branch belongs exclusively to one configured hub, files are written
    at the repository root (so `git diff hub-a..hub-b` compares hubs directly).
    When multiple hubs share a branch, each hub nests under `<hub_name>/`.
    """
    ensure_git_repo_initialized(repo_dir, repo_url, default_branch, env)

    # Count how many configured hubs target each branch to decide root vs <hub>/ layout.
    branch_owners = {}
    for hname, hcfg in sorted(all_hubs_cfg.items()):
        br = str(hcfg.get("branch") or default_branch)
        branch_owners.setdefault(br, []).append(hname)

    # Group exported hubs by target branch.
    by_branch = {}
    for hname in sorted(exported_hubs.keys()):
        br = str((all_hubs_cfg.get(hname) or {}).get("branch") or default_branch)
        by_branch.setdefault(br, []).append(hname)

    results = {}
    for br, hnames in sorted(by_branch.items()):
        dedicated = len(branch_owners.get(br, [])) == 1
        checkout_branch(repo_dir, br, can_push=can_push, env=env)
        ensure_branch_readme(repo_dir, hnames, dedicated_branch=dedicated)
        branch_counts = {}
        for hname in hnames:
            dst = repo_dir if dedicated else (repo_dir / hname)
            mirror_hub_dir(staging_root / hname, dst, at_root=dedicated)
            branch_counts[hname] = exported_hubs[hname]
        changed, sha, pushed, note = commit_and_push(repo_dir, br, branch_counts, can_push=can_push, env=env)
        results[br] = {
            "hubs": hnames,
            "changed": changed,
            "commit": sha,
            "pushed": pushed,
            "note": note,
        }
    return results


def write_status(status_path: pathlib.Path, payload: dict):
    status_path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(dir=str(status_path.parent), prefix=".status.", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(json.dumps(payload, indent=2, sort_keys=True) + "\n")
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_name, status_path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def main():
    parser = argparse.ArgumentParser(description="Export Hubitat Elevation code, rules & devices to Git.")
    parser.add_argument("--config", type=pathlib.Path, default=CONFIG_PATH, help="Path to JSON configuration file (default: %(default)s)")
    parser.add_argument("--lock-file", type=pathlib.Path, default=LOCK_FILE, help="Path to lock file (default: %(default)s)")
    parser.add_argument("--dry-run", action="store_true", help="Fetch and export to a temp dir without committing or pushing")
    parser.add_argument("--probe", action="store_true", help="Read-only probe of Hubitat endpoints and item counts")
    parser.add_argument("--no-push", action="store_true", help="Commit to local Git repo without pushing to GitHub")
    parser.add_argument("--hub", action="append", default=[], help="Export only the specified hub name (repeatable)")
    args = parser.parse_args()

    config_path = args.config.expanduser()
    if not config_path.exists():
        print(f"ERROR: Config file not found: {config_path}", file=sys.stderr)
        return 2

    cfg = json.loads(config_path.read_text(encoding="utf-8"))
    hubs = cfg.get("hubs") or {}
    if args.hub:
        hubs = {k: v for k, v in hubs.items() if k in args.hub}
    if not hubs:
        print("No enabled Hubitat hubs configured; nothing to export.")
        return 0

    if args.probe:
        failed = 0
        for hname, hcfg in sorted(hubs.items()):
            try:
                probe_hub(hname, hcfg)
            except Exception as exc:
                print(f"ERROR probing '{hname}': {exc}", file=sys.stderr)
                failed += 1
        return 1 if failed else 0

    lock_path = args.lock_file.expanduser()
    try:
        lock_path.parent.mkdir(parents=True, exist_ok=True)
        lock_fh = open(lock_path, "a+", encoding="utf-8")
    except PermissionError:
        lock_path = pathlib.Path(tempfile.gettempdir()) / "homelab-hubitat-export.lock"
        lock_fh = open(lock_path, "a+", encoding="utf-8")
    with lock_fh:
        try:
            fcntl.flock(lock_fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print("Another homelab-hubitat-export run is already in progress; exiting.")
            return 0

        status_path = pathlib.Path(cfg.get("status_file") or "/var/lib/homelab-hubitat-export/status.json")
        prev_status = {}
        if status_path.exists():
            try:
                prev_status = json.loads(status_path.read_text(encoding="utf-8"))
            except Exception:
                prev_status = {}

        now = time.time()
        exported_hubs = {}
        hub_errors = {}

        with tempfile.TemporaryDirectory(prefix="homelab-hubitat-export-") as tmp:
            tmp_root = pathlib.Path(tmp)
            for hname, hcfg in sorted(hubs.items()):
                try:
                    counts = export_hub(hname, hcfg, cfg, tmp_root / hname)
                    exported_hubs[hname] = counts
                    print(
                        f"==> Exported Hubitat '{hname}': "
                        f"{counts['apps_code']} apps-code, {counts['drivers_code']} drivers-code, "
                        f"{counts['installed_apps']} installed-apps, {counts['devices']} devices"
                    )
                except Exception as exc:
                    hub_errors[hname] = str(exc)
                    print(f"ERROR: Hubitat '{hname}' export failed: {exc}", file=sys.stderr)

            if args.dry_run:
                print("Dry-run complete (no Git commit or push performed).")
                return 1 if hub_errors else 0

            branch_results = {}
            git_error = ""

            if exported_hubs:
                repo_dir = pathlib.Path(cfg.get("repo_dir") or "/var/lib/homelab-hubitat-export/repo")
                repo_url = str(cfg.get("repo_url") or "")
                default_branch = str(cfg.get("repo_branch") or "main")
                deploy_key = str(cfg.get("deploy_key_path") or "")
                known_hosts = str(cfg.get("known_hosts_file") or "")
                author_name = str(cfg.get("git_author_name") or "Homelab Hubitat Exporter")
                author_email = str(cfg.get("git_author_email") or "homelab@localhost")
                can_push = (not args.no_push) and bool(repo_url) and bool(deploy_key) and pathlib.Path(deploy_key).is_file()
                env = build_git_env(deploy_key, known_hosts, author_name, author_email)

                try:
                    branch_results = sync_exported_hubs_to_git(
                        repo_dir=repo_dir,
                        repo_url=repo_url,
                        default_branch=default_branch,
                        all_hubs_cfg=cfg.get("hubs") or {},
                        exported_hubs=exported_hubs,
                        staging_root=tmp_root,
                        can_push=can_push,
                        env=env,
                    )
                    for br, info in sorted(branch_results.items()):
                        if info["changed"]:
                            print(f"==> Branch '{br}' commit {info['commit']}: {info['note']}")
                        else:
                            print(f"==> Branch '{br}': no Hubitat config changes detected; skipping commit.")
                except Exception as exc:
                    git_error = str(exc)
                    print(f"ERROR: Git sync failed: {exc}", file=sys.stderr)

        all_ok = (not hub_errors) and (not git_error)
        err_parts = [f"{k}: {v}" for k, v in sorted(hub_errors.items())]
        if git_error:
            err_parts.append(f"git: {git_error}")
        prev_branches = prev_status.get("branches") if isinstance(prev_status.get("branches"), dict) else {}
        merged_branches = dict(prev_branches)
        merged_branches.update(branch_results)
        status_doc = {
            "last_run_ts": now,
            "last_ok": all_ok,
            "last_success_ts": now if all_ok else float(prev_status.get("last_success_ts") or 0),
            "branches": merged_branches,
            "last_error": "; ".join(err_parts),
            "counts": exported_hubs if exported_hubs else prev_status.get("counts", {}),
        }
        write_status(status_path, status_doc)
        return 0 if all_ok else 1


if __name__ == "__main__":
    sys.exit(main())
