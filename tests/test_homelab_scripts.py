"""Zero-dependency stdlib unit tests for puppet-homelab Python templates.

Loads *.py.epp templates directly (stripping Puppet EPP headers and substituting
template placeholders) so every critical parser, reconciler, and regression fix
is verified locally on macOS and in GitHub Actions CI without extra pip packages.
"""

import contextlib
import io
import json
import pathlib
import re
import sys
import tempfile
import time
import types
import unittest
from unittest import mock

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
TPL_DIR = REPO_ROOT / "site-modules" / "homelab" / "templates"


def load_epp_module(template_name: str, replacements=None, stub_yaml: bool = False):
    src = (TPL_DIR / template_name).read_text(encoding="utf-8")
    src = re.sub(r"\A<%-?[ \t]*\|.*?\|[ \t]*-?%>\n?", "", src, flags=re.S)
    for pat, val in (replacements or {}).items():
        src = src.replace(pat, str(val))
    src = re.sub(r"<%=.*?%>", "/tmp/ci-placeholder", src)

    mod_name = "homelab_test_" + re.sub(r"[^a-zA-Z0-9_]", "_", template_name)
    mod = types.ModuleType(mod_name)
    mod.__file__ = str(TPL_DIR / template_name)

    injected_yaml = False
    if stub_yaml and "yaml" not in sys.modules:
        sys.modules["yaml"] = types.ModuleType("yaml")
        injected_yaml = True
    try:
        exec(compile(src, str(TPL_DIR / template_name), "exec"), mod.__dict__)
    finally:
        if injected_yaml:
            sys.modules.pop("yaml", None)
    return mod


class TestHomeAssistantTrustedProxies(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mod = load_epp_module("ha-ensure-trusted-proxies.py.epp")

    def test_appends_include_when_no_http_block(self):
        src = "default_config:\nautomation: !include automations.yaml\n"
        out, changed = self.mod.ensure_http_config(src, ["127.0.0.1", "::1"])
        self.assertTrue(changed)
        self.assertIn("http: !include http_homelab.yaml\n", out)
        self.assertIn("!include automations.yaml", out)
        out2, changed2 = self.mod.ensure_http_config(out, ["127.0.0.1", "::1"])
        self.assertFalse(changed2)
        self.assertEqual(out, out2)

    def test_preserves_custom_http_include(self):
        src = "http: !include my_http.yaml\n"
        out, changed = self.mod.ensure_http_config(src, ["127.0.0.1"])
        self.assertFalse(changed)
        self.assertEqual(out, src)

    def test_expands_empty_inline_http_mapping(self):
        src = "http: {}\nlogger:\n  default: info\n"
        out, changed = self.mod.ensure_http_config(src, ["127.0.0.1", "::1"])
        self.assertTrue(changed)
        self.assertNotIn("http: {}", out)
        self.assertIn("http:\n", out)
        self.assertIn("  use_x_forwarded_for: true\n", out)
        self.assertIn("  trusted_proxies:\n", out)
        self.assertIn("    - 127.0.0.1\n", out)
        self.assertIn("    - ::1\n", out)
        out2, changed2 = self.mod.ensure_http_config(out, ["127.0.0.1", "::1"])
        self.assertFalse(changed2)
        self.assertEqual(out, out2)

    def test_converts_flow_list_trusted_proxies_and_preserves_secrets(self):
        src = (
            "http:\n"
            "  ssl_certificate: !secret ssl_cert\n"
            "  trusted_proxies: [127.0.0.1, 10.0.0.1]\n"
        )
        out, changed = self.mod.ensure_http_config(src, ["127.0.0.1", "::1", "172.16.0.0/12"])
        self.assertTrue(changed)
        self.assertIn("  ssl_certificate: !secret ssl_cert\n", out)
        self.assertIn("  use_x_forwarded_for: true\n", out)
        self.assertIn("    - 127.0.0.1\n", out)
        self.assertIn("    - 10.0.0.1\n", out)
        self.assertIn("    - ::1\n", out)
        self.assertIn("    - 172.16.0.0/12\n", out)
        self.assertNotIn("[127.0.0.1", out)
        out2, changed2 = self.mod.ensure_http_config(out, ["127.0.0.1", "::1", "172.16.0.0/12"])
        self.assertFalse(changed2)
        self.assertEqual(out, out2)

    def test_converts_scalar_trusted_proxies_and_handles_missing_eof_newline(self):
        src = "http:\n  server_port: 9000\n  trusted_proxies: 127.0.0.1"
        out, changed = self.mod.ensure_http_config(src, ["127.0.0.1", "::1"])
        self.assertTrue(changed)
        self.assertIn("  server_port: 9000\n", out)
        self.assertIn("  trusted_proxies:\n    - 127.0.0.1\n    - ::1\n", out)
        out2, changed2 = self.mod.ensure_http_config(out, ["127.0.0.1", "::1"])
        self.assertFalse(changed2)
        self.assertEqual(out, out2)

    def test_reconciles_ha_2026_storage_http_json(self):
        store = {
            "version": 3,
            "minor_version": 2,
            "key": "http",
            "data": {
                "stable": {"server_port": 9000, "ip_ban_enabled": True},
                "pending": None,
                "yaml_migration_done": True,
            },
        }
        updated, changed = self.mod.ensure_http_storage(
            store, ["127.0.0.1", "::1", "172.16.0.0/12"], server_port=8123
        )
        self.assertTrue(changed)
        self.assertEqual(updated["data"]["stable"]["server_port"], 8123)
        self.assertIs(updated["data"]["stable"]["use_x_forwarded_for"], True)
        self.assertEqual(
            updated["data"]["stable"]["trusted_proxies"],
            ["127.0.0.1/32", "::1/128", "172.16.0.0/12"],
        )
        updated2, changed2 = self.mod.ensure_http_storage(
            updated, ["127.0.0.1", "::1", "172.16.0.0/12"], server_port=8123
        )
        self.assertFalse(changed2)
        self.assertEqual(updated, updated2)

    def test_removes_migrated_http_yaml_block(self):
        cfg_include = (
            "default_config:\n\n"
            "# Managed by Puppet (homelab::homeassistant)\n"
            "http: !include http_homelab.yaml\n"
            "# Automations\n"
            "automation: !include automations.yaml\n"
        )
        out, changed = self.mod.remove_migrated_http_yaml(cfg_include)
        self.assertTrue(changed)
        self.assertNotIn("http:", out)
        self.assertNotIn("Managed by Puppet", out)
        self.assertIn("# Automations\nautomation: !include automations.yaml\n", out)
        out2, changed2 = self.mod.remove_migrated_http_yaml(out)
        self.assertFalse(changed2)
        self.assertEqual(out, out2)

        cfg_inline = (
            "default_config:\n"
            "http:\n"
            "  use_x_forwarded_for: true\n"
            "  trusted_proxies:\n"
            "    - 127.0.0.1\n"
            "# Keep this comment\n"
            "sensor: []\n"
        )
        out3, changed3 = self.mod.remove_migrated_http_yaml(cfg_inline)
        self.assertTrue(changed3)
        self.assertEqual(out3, "default_config:\n# Keep this comment\nsensor: []\n")


class TestAdGuardHomeReconcile(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mod = load_epp_module("adguardhome-reconcile.py.epp", stub_yaml=True)

    def _base_desired(self):
        return {
            "config_path": "/etc/adguardhome/AdGuardHome.yaml",
            "dns_port": 53,
            "web_port": 3080,
            "unbound_port": 5335,
            "admin_user": "admin",
            "admin_password_hash": "$2a$10$dummy",
            "querylog_days": 14,
            "blocklists": [{"name": "AdGuard", "url": "https://example.invalid/list.txt", "enabled": True}],
            "allowlist_domains": ["work.example.com"],
            "custom_rules": ["||ads.example^"],
            "rewrites": [
                {"domain": "home.home.arpa", "answer": "192.0.2.2"},
                {"domain": "alerts.home.arpa", "answer": "192.0.2.2"},
            ],
            "bypass_clients": [{"name": "Work Mac", "ids": ["192.0.2.50"]}],
        }

    def test_v103_rewrites_enabled_and_idempotent(self):
        desired = self._base_desired()
        first = self.mod.reconcile(None, desired)
        self.assertTrue(first["filtering"]["rewrites_enabled"])
        for rw in first["filtering"]["rewrites"]:
            self.assertTrue(rw["enabled"])
        self.assertIs(first["dns"]["anonymize_client_ip"], False)
        self.assertNotIn("anonymize_client_ip", first["querylog"])
        self.assertEqual(first["querylog"]["interval"], "14d")
        self.assertEqual(first["statistics"]["interval"], "14d")

        # Simulate AdGuard Home v1.0.3 migrating schema_version to 35 and adding extra client fields.
        migrated = json.loads(json.dumps(first))
        migrated["schema_version"] = 35
        migrated["clients"]["persistent"][0]["uid"] = "0194-test-uid"
        migrated["clients"]["persistent"][0]["upstreams_cache_enabled"] = False

        second = self.mod.reconcile(migrated, desired)
        self.assertEqual(migrated, second)
        self.assertEqual(second["clients"]["persistent"][0]["uid"], "0194-test-uid")

    def test_bypass_clients_schema_and_pruning(self):
        desired = self._base_desired()
        existing = {
            "clients": {
                "persistent": [
                    {
                        "name": "Old Removed Laptop",
                        "ids": ["192.0.2.99"],
                        "tags": ["puppet_bypass"],
                    },
                    {
                        "name": "Manual UI TV",
                        "ids": ["192.0.2.77"],
                        "tags": [],
                    },
                ]
            }
        }
        updated = self.mod.reconcile(existing, desired)
        clients = updated["clients"]["persistent"]
        names = [c["name"] for c in clients]
        self.assertIn("Work Mac", names)
        self.assertIn("Manual UI TV", names)
        self.assertNotIn("Old Removed Laptop", names)

        work = next(c for c in clients if c["name"] == "Work Mac")
        self.assertNotIn("safesearch", work)
        self.assertEqual(work["safe_search"], {"enabled": False})
        self.assertIsInstance(work["blocked_services"], dict)
        self.assertEqual(work["blocked_services"]["ids"], [])
        self.assertIn("schedule", work["blocked_services"])

    def test_user_rules_preserve_manual_ui_entries(self):
        existing = [
            "! --- BEGIN PUPPET MANAGED RULES ---",
            "@@||old.example^$important",
            "! --- END PUPPET MANAGED RULES ---",
            "@@||manual-ui.example^",
        ]
        merged = self.mod.merge_user_rules(existing, ["new.example"], [])
        self.assertIn("@@||new.example^$important", merged)
        self.assertNotIn("@@||old.example^$important", merged)
        self.assertIn("@@||manual-ui.example^", merged)


class TestLanWatch(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mod = load_epp_module("lan-watch.py.epp")

    def test_randomized_mac_detection(self):
        self.assertTrue(self.mod.is_randomized_mac("fa:11:22:33:44:55"))   # locally administered unicast
        self.assertFalse(self.mod.is_randomized_mac("dc:a6:32:11:22:33"))  # globally unique Raspberry Pi OUI
        self.assertFalse(self.mod.is_randomized_mac("03:00:00:00:00:01"))  # multicast bit set

    def test_arp_scan_parsing(self):
        sample = (
            "192.0.2.1\tdc:a6:32:aa:bb:cc\tRouter Vendor\n"
            "192.0.2.88\tfa:11:22:33:44:55\t(Unknown: locally administered)\n"
            "not-an-ip\t00:11:22:33:44:55\tJunk\n"
        )
        fake_proc = types.SimpleNamespace(returncode=0, stdout=sample, stderr="")
        with mock.patch.object(self.mod.subprocess, "run", return_value=fake_proc):
            found = self.mod.run_arp_scan("eth0")
        self.assertEqual(set(found.keys()), {"dc:a6:32:aa:bb:cc", "fa:11:22:33:44:55"})
        self.assertFalse(found["dc:a6:32:aa:bb:cc"]["randomized"])
        self.assertTrue(found["fa:11:22:33:44:55"]["randomized"])
        self.assertIn("Randomized", found["fa:11:22:33:44:55"]["vendor"])


class TestDnsReport(unittest.TestCase):
    def test_reads_rule_text_and_respects_cutoff(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            now_iso = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
            entries = [
                {
                    "T": now_iso,
                    "IP": "192.0.2.40",
                    "QH": "ads.example.com",
                    "Elapsed": 2_000_000,
                    "Result": {
                        "IsFiltered": True,
                        "Reason": 3,
                        "Rules": [{"FilterListID": 1, "Text": "||ads.example.com^"}],
                    },
                },
                {
                    "T": "2020-01-01T00:00:00Z",
                    "IP": "192.0.2.40",
                    "QH": "ancient.example.com",
                    "Elapsed": 1_000_000,
                    "Result": {"IsFiltered": True, "Reason": 3, "Rules": []},
                },
            ]
            data_sub = tmp_path / "data"
            data_sub.mkdir()
            (data_sub / "querylog.json").write_text(
                "\n".join(json.dumps(e) for e in entries) + "\n", encoding="utf-8"
            )
            desired = tmp_path / "desired.json"
            desired.write_text(json.dumps({"bypass_clients": []}), encoding="utf-8")

            mod = load_epp_module(
                "dns-report.py.epp",
                replacements={
                    "<%= $data_dir %>": str(tmp_path),
                    "<%= $desired_file %>": str(desired),
                    "<%= $period_days %>": "7",
                    "<%= $top_n %>": "10",
                },
            )
            buf = io.StringIO()
            with mock.patch.object(sys, "argv", ["homelab-dns-report", "--dry-run"]):
                with contextlib.redirect_stdout(buf):
                    rc = mod.main()
            out = buf.getvalue()
            self.assertEqual(rc, 0)
            self.assertIn("ads.example.com", out)
            self.assertIn("||ads.example.com^", out)
            self.assertNotIn("ancient.example.com", out)


class TestUpdateCheckAndSmokeTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.upd = load_epp_module("update-check.py.epp")
        cls.smoke = load_epp_module("smoke-test.py.epp")

    def test_hubitat_backup_check_skipped_when_no_restic_targets(self):
        cfg = {
            "backup_enabled": True,
            "backup_targets": [],
            "backup_hubitat_hubs": ["hub_a", "hub_b"],
        }
        self.assertEqual(self.upd.check_hubitat_backups(cfg), [])

    def test_backup_and_hubitat_status_parsing(self):
        with tempfile.TemporaryDirectory() as tmp:
            st_file = pathlib.Path(tmp) / "status.json"
            now = time.time()
            st_file.write_text(
                json.dumps(
                    {
                        "cloudflare_r2": {
                            "last_ok": True,
                            "last_success_ts": now - 60,
                            "last_drill_ok": False,
                            "last_drill_error": "corrupt db",
                        },
                        "hubitat": {
                            "hub_a": {"last_ok": True, "last_success_ts": now - 60},
                            "hub_b": {"last_ok": False, "last_error": "HTTP 502"},
                        },
                    }
                ),
                encoding="utf-8",
            )
            cfg = {
                "backup_enabled": True,
                "backup_targets": ["cloudflare_r2"],
                "backup_hubitat_hubs": ["hub_a", "hub_b"],
                "backup_status_file": str(st_file),
                "backup_max_age_hours": 36,
            }
            b_msgs = self.upd.check_backups(cfg)
            self.assertEqual(len(b_msgs), 1)
            self.assertIn("restore drill failed", b_msgs[0])

            h_msgs = self.upd.check_hubitat_backups(cfg)
            self.assertEqual(len(h_msgs), 1)
            self.assertIn("hub_b", h_msgs[0])
            self.assertIn("HTTP 502", h_msgs[0])

    def test_smart_nvme_and_sata_detection(self):
        nvme_bad = {
            "smart_status": {"passed": True},
            "nvme_smart_health_information_log": {
                "critical_warning": 0,
                "percentage_used": 45,
                "media_errors": 2,
                "available_spare": 5,
                "available_spare_threshold": 10,
            },
            "nvme_self_test_log": {
                "table": [{"self_test_result": {"value": 7, "string": "Completed: failed segment"}}]
            },
        }
        msgs = self.upd.parse_smartctl_json("/dev/nvme0", nvme_bad)
        self.assertTrue(any("2 media errors" in m for m in msgs))
        self.assertTrue(any("available_spare=5%" in m for m in msgs))
        self.assertTrue(any("self-test failed" in m for m in msgs))

        sata_bad = {
            "smart_status": {"passed": True},
            "ata_smart_attributes": {
                "table": [
                    {"name": "Current_Pending_Sector", "raw": {"value": 3}},
                    {"name": "Offline_Uncorrectable", "raw": {"value": 6}},
                    {"name": "UDMA_CRC_Error_Count", "raw": {"value": 1}},
                ]
            },
            "ata_smart_self_test_log": {
                "standard": {"table": [{"status": {"passed": False, "string": "Completed: read failure"}}]}
            },
        }
        s_msgs = self.upd.parse_smartctl_json("/dev/sdc", sata_bad)
        self.assertTrue(any("Current_Pending_Sector=3" in m for m in s_msgs))
        self.assertTrue(any("Offline_Uncorrectable=6" in m for m in s_msgs))
        self.assertTrue(any("UDMA_CRC_Error_Count=1" in m for m in s_msgs))
        self.assertTrue(any("self-test failed" in m for m in s_msgs))

    def test_kernel_storage_errors_catches_silent_smart_failures(self):
        clean_lines = [
            "Dec 24 10:00:00 host kernel: [12.34] nvme nvme0: pci function 0000:01:00.0",
            "Dec 24 10:00:01 host kernel: [13.00] EXT4-fs (nvme0n1p2): mounted filesystem",
        ]
        self.assertEqual(self.upd.parse_kernel_storage_errors(clean_lines), [])

        bad_lines = [
            "Dec 24 23:32:09 host kernel: [474596.5] sd 0:0:1:0: [sdb] tag#0 Sense Key : Aborted Command [current]",
            "Dec 24 23:32:09 host kernel: [474596.5] blk_update_request: I/O error, dev sdb, sector 0 op 0x0:(READ)",
            "Dec 24 23:32:09 host kernel: [474596.6] blk_update_request: I/O error, dev sdb, sector 24 op 0x0:(READ)",
            "Dec 24 23:38:48 host kernel: [474995.1] sd 1:0:0:0: [sdc] tag#0 Sense Key : Medium Error [current]",
            "Dec 24 23:38:48 host kernel: [474995.1] EXT4-fs error (device nvme0n1p2): ext4_find_entry: reading directory",
        ]
        res = self.upd.parse_kernel_storage_errors(bad_lines)
        self.assertTrue(res)
        self.assertIn("5 storage/filesystem I/O error(s)", res[0])
        # Deduplicates sector 0 vs sector 24 I/O error on sdb
        self.assertEqual(len(res), 5)

    def test_readonly_mounts_and_zfs_status(self):
        mounts = (
            "/dev/nvme0n1p2 / ext4 ro,relatime 0 0\n"
            "tmpfs /run tmpfs rw,nosuid 0 0\n"
        )
        ro_msgs = self.upd.parse_readonly_mounts(mounts, ["/"])
        self.assertEqual(len(ro_msgs), 1)
        self.assertIn("READ-ONLY", ro_msgs[0])
        self.assertEqual(self.upd.parse_readonly_mounts("/dev/nvme0n1p2 / ext4 rw,relatime 0 0\n", ["/"]), [])

        self.assertEqual(self.upd.parse_zpool_status_x("all pools are healthy\n"), [])
        self.assertEqual(self.upd.parse_zpool_status_x("no pools available\n"), [])
        zfs_msgs = self.upd.parse_zpool_status_x("  pool: tank5\n state: DEGRADED\n")
        self.assertEqual(len(zfs_msgs), 1)
        self.assertIn("DEGRADED", zfs_msgs[0])

    def test_rdap_domain_expiry_parsing(self):
        from datetime import datetime, timezone

        now = datetime(2026, 12, 25, 0, 0, 0, tzinfo=timezone.utc)
        payload = {
            "events": [
                {"eventAction": "registration", "eventDate": "2018-01-10T00:00:00Z"},
                {"eventAction": "expiration", "eventDate": "2027-01-10T00:00:00Z"},
            ]
        }
        exp, days = self.upd.parse_rdap_expiration(payload, now_dt=now)
        self.assertIsNotNone(exp)
        self.assertAlmostEqual(days, 16.0, places=3)
        self.assertEqual(self.upd.parse_rdap_expiration({"events": []}, now_dt=now), (None, None))

    def test_remote_access_left_on_reminder(self):
        with tempfile.TemporaryDirectory() as tmp:
            st = pathlib.Path(tmp) / "remote_access_since.json"
            t0 = 1_700_000_000.0
            # Day 0: records timestamp, does not alert yet
            self.assertIsNone(self.upd.check_remote_access_duration(True, 7, state_path=st, now_ts=t0))
            self.assertTrue(st.exists())
            # Day 5: still under threshold
            self.assertIsNone(self.upd.check_remote_access_duration(True, 7, state_path=st, now_ts=t0 + 5 * 86400))
            # Day 8: fires reminder
            msg = self.upd.check_remote_access_duration(True, 7, state_path=st, now_ts=t0 + 8 * 86400)
            self.assertIsNotNone(msg)
            self.assertIn("8.0 days", msg)
            # Turning remote_access off clears state
            self.assertIsNone(self.upd.check_remote_access_duration(False, 7, state_path=st, now_ts=t0 + 9 * 86400))
            self.assertFalse(st.exists())

    def test_parse_docker_image_ref(self):
        self.assertEqual(
            self.upd.parse_docker_image_ref("ghcr.io/koush/scrypted:latest"),
            ("ghcr.io", "koush/scrypted", "latest"),
        )
        self.assertEqual(
            self.upd.parse_docker_image_ref("bellamy/wallos:latest"),
            ("registry-1.docker.io", "bellamy/wallos", "latest"),
        )
        self.assertEqual(
            self.upd.parse_docker_image_ref("openspeedtest/latest"),
            ("registry-1.docker.io", "openspeedtest/latest", "latest"),
        )
        self.assertEqual(
            self.upd.parse_docker_image_ref("nginx"),
            ("registry-1.docker.io", "library/nginx", "latest"),
        )

    def test_check_optional_docker_containers(self):
        entries = [
            {
                "label": "Scrypted",
                "container": "scrypted",
                "image": "ghcr.io/koush/scrypted:latest",
                "compose_file": "/opt/homelab/scrypted/compose.yml",
            }
        ]
        # Matches top-level multi-arch index digest -> no finding
        with mock.patch.object(self.upd, "get_container_repo_digests", return_value={"sha256:aaaa111122223333"}), \
             mock.patch.object(self.upd, "fetch_oci_remote_digests", return_value=("sha256:aaaa111122223333", {"sha256:aaaa111122223333", "sha256:cccc444455556666"})):
            self.assertEqual(self.upd.check_optional_docker_containers(entries), [])

        # Matches child platform manifest digest -> no finding
        with mock.patch.object(self.upd, "get_container_repo_digests", return_value={"sha256:cccc444455556666"}), \
             mock.patch.object(self.upd, "fetch_oci_remote_digests", return_value=("sha256:aaaa111122223333", {"sha256:aaaa111122223333", "sha256:cccc444455556666"})):
            self.assertEqual(self.upd.check_optional_docker_containers(entries), [])

        # Mismatched digest -> reports newer image with compose update hint
        with mock.patch.object(self.upd, "get_container_repo_digests", return_value={"sha256:0000111122223333"}), \
             mock.patch.object(self.upd, "fetch_oci_remote_digests", return_value=("sha256:bbbb999988887777", {"sha256:bbbb999988887777"})):
            findings = self.upd.check_optional_docker_containers(entries)
            self.assertEqual(len(findings), 1)
            self.assertIn("Scrypted (scrypted)", findings[0])
            self.assertIn("compose -f /opt/homelab/scrypted/compose.yml pull", findings[0])

    def test_ssh_login_alert_builder(self):
        ssh_mod = load_epp_module(
            "ssh-login-alert.py.epp",
            replacements={"<%= $ignore_ips_csv %>": "192.0.2.213"},
        )
        alert = ssh_mod.build_ssh_login_alert("homelab", "admin", "192.0.2.50", "sshd", "192.0.2.50 51234 192.0.2.2 22")
        self.assertEqual(alert["labels"]["alertname"], "HomelabSshLogin")
        self.assertEqual(alert["labels"]["ssh_user"], "admin")
        self.assertEqual(alert["labels"]["source_ip"], "192.0.2.50")
        self.assertIn("192.0.2.50", alert["annotations"]["summary"])
        self.assertTrue(ssh_mod.is_ignored_ip("192.0.2.213"))
        self.assertTrue(ssh_mod.is_ignored_ip("::ffff:192.0.2.213"))
        self.assertFalse(ssh_mod.is_ignored_ip("192.0.2.50"))
        self.assertTrue(ssh_mod.is_ignored_ip("192.0.2.50", ["192.0.2.0/24"]))

    def test_smoke_docker_user_ordering_check(self):
        good_iptables = "\n".join(
            [
                "-N DOCKER-USER",
                "-A DOCKER-USER -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN",
                "-A DOCKER-USER -s 192.0.2.0/24 -j RETURN",
                "-A DOCKER-USER -o docker0 -j DROP",
                "-A DOCKER-USER -o br-+ -j DROP",
                "-A DOCKER-USER -j RETURN",
            ]
        )
        bad_iptables = "\n".join(
            [
                "-N DOCKER-USER",
                "-A DOCKER-USER -j RETURN",
                "-A DOCKER-USER -s 192.0.2.0/24 -j RETURN",
                "-A DOCKER-USER -o docker0 -j DROP",
            ]
        )
        cfg = {"firewall": {"manage_firewall": True, "lan_cidr": "192.0.2.0/24"}}

        def run_with_iptables(ipt_out):
            runner = self.smoke.SmokeRunner(use_color=False, json_mode=True, skip_external=True)
            with mock.patch.object(
                self.smoke,
                "run_cmd",
                side_effect=[(0, "Status: active", ""), (0, ipt_out, "")],
            ):
                self.smoke.check_firewall(runner, cfg)
            return {r["name"]: r["status"] for r in runner.results}

        self.assertEqual(run_with_iptables(good_iptables)["DOCKER-USER chain enforced"], "PASS")
        self.assertEqual(run_with_iptables(bad_iptables)["DOCKER-USER chain enforced"], "FAIL")

        # When trusted_vpn_cidrs is configured, DOCKER-USER must allow both LAN and VPN CIDRs.
        vpn_cfg = {
            "firewall": {
                "manage_firewall": True,
                "lan_cidr": "192.0.2.0/24",
                "trusted_vpn_cidrs": ["198.51.100.0/24"],
            }
        }
        good_vpn_iptables = good_iptables.replace(
            "-A DOCKER-USER -s 192.0.2.0/24 -j RETURN",
            "-A DOCKER-USER -s 192.0.2.0/24 -j RETURN\n-A DOCKER-USER -s 198.51.100.0/24 -j RETURN",
        )
        runner_missing = self.smoke.SmokeRunner(use_color=False, json_mode=True, skip_external=True)
        with mock.patch.object(
            self.smoke,
            "run_cmd",
            side_effect=[(0, "Status: active", ""), (0, good_iptables, "")],
        ):
            self.smoke.check_firewall(runner_missing, vpn_cfg)
        self.assertEqual(
            {r["name"]: r["status"] for r in runner_missing.results}["DOCKER-USER chain enforced"],
            "FAIL",
        )
        runner_ok = self.smoke.SmokeRunner(use_color=False, json_mode=True, skip_external=True)
        with mock.patch.object(
            self.smoke,
            "run_cmd",
            side_effect=[(0, "Status: active", ""), (0, good_vpn_iptables, "")],
        ):
            self.smoke.check_firewall(runner_ok, vpn_cfg)
        self.assertEqual(
            {r["name"]: r["status"] for r in runner_ok.results}["DOCKER-USER chain enforced"],
            "PASS",
        )

    def test_gpg_and_x509_key_expiry_parsers(self):
        from datetime import datetime, timezone

        now_ts = 1_800_000_000
        # Healthy key expiring in 90 days
        ok_colons = f"pub:-:4096:1:AAAABBBBCCCCDDDD:1583358603:{now_ts + 90 * 86400}::-:::scESC::::::23::0:\n"
        self.assertEqual(self.upd.parse_gpg_colons_expiry(ok_colons, 30, now_ts=now_ts), ([], None))

        # Expiring in 15 days -> warning
        warn_colons = f"pub:-:4096:1:AAAABBBBCCCCDDDD:1583358603:{now_ts + 15 * 86400}::-:::scESC::::::23::0:\n"
        msgs, sev = self.upd.parse_gpg_colons_expiry(warn_colons, 30, now_ts=now_ts)
        self.assertEqual(sev, "warning")
        self.assertEqual(len(msgs), 1)
        self.assertIn("15.0 days", msgs[0])

        # Already expired -> critical
        exp_colons = f"pub:e:4096:1:AAAABBBBCCCCDDDD:1583358603:{now_ts - 86400}::-:::scESC::::::23::0:\n"
        msgs2, sev2 = self.upd.parse_gpg_colons_expiry(exp_colons, 30, now_ts=now_ts)
        self.assertEqual(sev2, "critical")
        self.assertIn("EXPIRED", msgs2[0])

        # X.509 enddate checks
        now_dt = datetime(2026, 12, 25, 0, 0, 0, tzinfo=timezone.utc)
        self.assertEqual(
            self.upd.parse_x509_enddate("notAfter=Dec 10 15:39:05 2076 GMT\n", 30, now_dt=now_dt),
            (None, None),
        )
        msg_soon, sev_soon = self.upd.parse_x509_enddate("notAfter=Jan 05 00:00:00 2027 GMT\n", 30, now_dt=now_dt)
        self.assertEqual(sev_soon, "warning")
        self.assertIn("11.0 days", msg_soon)
        msg_exp, sev_exp = self.upd.parse_x509_enddate("notAfter=Dec 01 00:00:00 2026 GMT\n", 30, now_dt=now_dt)
        self.assertEqual(sev_exp, "critical")
        self.assertIn("EXPIRED", msg_exp)

    def test_smoke_listening_ports_audit(self):
        clean_ss = "\n".join(
            [
                "LISTEN 0 128 0.0.0.0:22 0.0.0.0:*",
                "LISTEN 0 4096 *:80 *:*",
                "LISTEN 0 4096 127.0.0.1:9093 0.0.0.0:*",
                "LISTEN 0 4096 [::1]:3100 [::]:*",
                "LISTEN 0 4096 0.0.0.0:45123 0.0.0.0:*",
            ]
        )
        leaked_ss = "\n".join(
            [
                "LISTEN 0 128 0.0.0.0:22 0.0.0.0:*",
                "LISTEN 0 4096 0.0.0.0:9093 0.0.0.0:*",
                "LISTEN 0 4096 0.0.0.0:7777 0.0.0.0:*",
            ]
        )
        cfg = {
            "listening_ports": {
                "expected_exposed_tcp": [22, 80],
                "loopback_only_tcp": [9093, 3100],
            }
        }
        with mock.patch.object(self.smoke.shutil, "which", return_value="/usr/bin/ss"):
            r_ok = self.smoke.SmokeRunner(use_color=False, json_mode=True, skip_external=True)
            with mock.patch.object(self.smoke, "run_cmd", return_value=(0, clean_ss, "")):
                self.smoke.check_listening_ports(r_ok, cfg)
            res_ok = {r["name"]: r["status"] for r in r_ok.results}
            self.assertEqual(res_ok["Loopback-only services isolated (2 ports)"], "PASS")
            self.assertEqual(res_ok["No unexpected non-ephemeral TCP listeners"], "PASS")

            r_bad = self.smoke.SmokeRunner(use_color=False, json_mode=True, skip_external=True)
            with mock.patch.object(self.smoke, "run_cmd", return_value=(0, leaked_ss, "")):
                self.smoke.check_listening_ports(r_bad, cfg)
            res_bad = {r["name"]: r["status"] for r in r_bad.results}
            self.assertEqual(res_bad["Loopback-only services isolated"], "FAIL")
            self.assertEqual(res_bad["Unexpected non-ephemeral TCP listeners"], "WARN")

    def test_smoke_dig_joins_multi_token_rdata(self):
        dig_out = (
            ";; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 123\n"
            ";; flags: qr rd ra ad; QUERY: 1, ANSWER: 1, AUTHORITY: 0, ADDITIONAL: 1\n\n"
            ";; ANSWER SECTION:\n"
            "host.example. 300 IN SSHFP 4 2 abcdef123456\n"
        )
        with mock.patch.object(self.smoke, "run_cmd", return_value=(0, dig_out, "")):
            rc, rcode, flags, answers, _ = self.smoke.dig_query(53, "host.example", "SSHFP", True)
        self.assertEqual(rc, 0)
        self.assertEqual(rcode, "NOERROR")
        self.assertIn("ad", flags)
        self.assertEqual(answers, [("SSHFP", "4 2 abcdef123456")])

    def test_smoke_docker_stopped_containers_check(self):
        cfg = {
            "docker_containers": ["homeassistant"],
            "expected_stopped_containers": ["scrypted"],
        }
        runner = self.smoke.SmokeRunner(use_color=False, json_mode=True, skip_external=True)
        with mock.patch.object(
            self.smoke,
            "run_cmd",
            side_effect=[(0, "running", ""), (1, "", "Error: No such object: scrypted")],
        ):
            self.smoke.check_docker(runner, cfg)
        res = {r["name"]: r["status"] for r in runner.results}
        self.assertEqual(res["container homeassistant"], "PASS")
        self.assertEqual(res["container scrypted (disabled)"], "PASS")

        runner_fail = self.smoke.SmokeRunner(use_color=False, json_mode=True, skip_external=True)
        with mock.patch.object(
            self.smoke,
            "run_cmd",
            side_effect=[(0, "running", ""), (0, "running", "")],
        ):
            self.smoke.check_docker(runner_fail, cfg)
        res_fail = {r["name"]: r["status"] for r in runner_fail.results}
        self.assertEqual(res_fail["container scrypted (disabled)"], "FAIL")

    def test_smoke_read_and_drain_reaches_eof(self):
        import io

        payload = b"a" * 100 + b"b" * 150000
        buf = io.BytesIO(payload)
        body = self.smoke._read_and_drain(buf, max_body_bytes=100, max_drain_bytes=200000)
        self.assertEqual(body, "a" * 100)
        self.assertEqual(buf.tell(), len(payload))


class TestGrafanaGitSync(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mod = load_epp_module("grafana-provision-gitsync.py.epp")

    def test_spec_matches_checks_sync_target(self):
        desired = {
            "title": "Homelab Dashboards",
            "type": "github",
            "workflows": ["write", "branch"],
            "github": {"url": "https://github.com/example/grafana-dashboards", "branch": "main", "path": "dashboards"},
            "sync": {"enabled": True, "target": "folder", "intervalSeconds": 60},
        }
        self.assertTrue(self.mod.spec_matches({"spec": desired}, desired))
        wrong_target = json.loads(json.dumps(desired))
        wrong_target["sync"]["target"] = "instance"
        self.assertFalse(self.mod.spec_matches({"spec": wrong_target}, desired))


class TestOptionalServiceProvisioners(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.hb = load_epp_module("homebox-provision.py.epp")
        cls.wl = load_epp_module("wallos-provision.py.epp")

    def test_homebox_helpers_and_readonly_db_check(self):
        self.assertEqual(
            self.hb.build_pushover_shoutrrr_url("uKey", "aToken"),
            "pushover://shoutrrr:aToken@uKey/",
        )
        self.assertEqual(self.hb.normalize_bearer("Bearer abc"), "Bearer abc")
        self.assertEqual(self.hb.normalize_bearer("abc"), "Bearer abc")

        import sqlite3
        with tempfile.TemporaryDirectory() as tmp:
            db = pathlib.Path(tmp) / "homebox.db"
            conn = sqlite3.connect(db)
            conn.execute("CREATE TABLE users (id TEXT, email TEXT, default_group_id TEXT)")
            conn.execute("CREATE TABLE groups (id TEXT, name TEXT, currency TEXT)")
            conn.execute("CREATE TABLE notifiers (id TEXT, user_id TEXT, name TEXT, url TEXT, is_active INTEGER)")
            conn.execute("INSERT INTO groups VALUES ('g1', 'Home', 'usd')")
            conn.execute("INSERT INTO users VALUES ('u1', 'me@example.com', 'g1')")
            conn.commit()
            conn.close()

            cfg = {
                "admin_email": "me@example.com",
                "admin_password": "secret",
                "currency": "CAD",
                "pushover_enabled": True,
                "pushover_user_key": "uKey",
                "pushover_api_token": "aToken",
            }
            # User exists, but currency is still usd and notifier missing -> not converged
            self.assertEqual(self.hb.check_db_converged(db, cfg), (True, False))

            # Update currency and add matching Pushover notifier -> converged
            conn = sqlite3.connect(db)
            conn.execute("UPDATE groups SET currency = 'cad' WHERE id = 'g1'")
            conn.execute(
                "INSERT INTO notifiers VALUES ('n1', 'u1', 'Homelab Pushover', 'pushover://shoutrrr:aToken@uKey/', 1)"
            )
            conn.commit()
            conn.close()
            self.assertEqual(self.hb.check_db_converged(db, cfg), (True, True))

    def test_wallos_db_sync_and_idempotency(self):
        import sqlite3
        with tempfile.TemporaryDirectory() as tmp:
            db = pathlib.Path(tmp) / "wallos.db"
            conn = sqlite3.connect(db)
            conn.execute("CREATE TABLE user (id INTEGER PRIMARY KEY, username TEXT, email TEXT, main_currency TEXT)")
            conn.execute("CREATE TABLE currencies (id INTEGER PRIMARY KEY, user_id INTEGER, code TEXT)")
            conn.execute("CREATE TABLE pushover_notifications (id INTEGER PRIMARY KEY, enabled INTEGER, user_key TEXT, token TEXT, user_id INTEGER)")
            conn.execute(
                "CREATE TABLE email_notifications (id INTEGER PRIMARY KEY, enabled INTEGER, smtp_address TEXT, "
                "smtp_port INTEGER, smtp_username TEXT, smtp_password TEXT, from_email TEXT, other_emails TEXT, encryption TEXT, user_id INTEGER)"
            )
            conn.execute("CREATE TABLE admin (id INTEGER PRIMARY KEY, registrations_open INTEGER)")
            conn.execute("INSERT INTO user VALUES (1, 'admin', 'me@example.com', '2')")
            conn.execute("INSERT INTO currencies VALUES (2, 1, 'USD'), (19, 1, 'CAD')")
            conn.execute("INSERT INTO admin VALUES (1, 1)")
            conn.commit()
            conn.close()

            cfg = {
                "admin_username": "admin",
                "admin_email": "me@example.com",
                "admin_password": "secret",
                "currency": "CAD",
                "allow_registration": False,
                "pushover_enabled": True,
                "pushover_user_key": "uKey",
                "pushover_api_token": "aTok",
                "smtp_enabled": True,
                "smtp_host": "smtp.gmail.com",
                "smtp_port": 587,
                "smtp_encryption": "tls",
                "smtp_user": "me@example.com",
                "smtp_password": "apppw",
                "mail_from": "me@example.com",
            }
            # Before apply: user exists, not converged
            self.assertEqual(self.wl.check_or_apply_db(db, cfg, apply=False), (True, False, False))
            # Apply: sets CAD, inserts Pushover + SMTP, locks registrations_open=0
            self.assertEqual(self.wl.check_or_apply_db(db, cfg, apply=True), (True, True, True))
            # Second check: fully converged, zero changes
            self.assertEqual(self.wl.check_or_apply_db(db, cfg, apply=False), (True, True, False))
            self.assertEqual(self.wl.check_or_apply_db(db, cfg, apply=True), (True, True, False))

            conn = sqlite3.connect(db)
            self.assertEqual(conn.execute("SELECT main_currency FROM user WHERE id = 1").fetchone()[0], "19")
            self.assertEqual(conn.execute("SELECT enabled, user_key, token FROM pushover_notifications").fetchone(), (1, "uKey", "aTok"))
            self.assertEqual(conn.execute("SELECT enabled, smtp_address, smtp_port, encryption FROM email_notifications").fetchone(), (1, "smtp.gmail.com", 587, "tls"))
            self.assertEqual(conn.execute("SELECT registrations_open FROM admin").fetchone()[0], 0)
            conn.close()

    def test_docker_stats_exporter_parsing_and_prometheus_output(self):
        mod = load_epp_module("docker-stats-exporter.py.epp")
        self.assertEqual(mod.parse_size_bytes("142.5MiB"), round(142.5 * 1024 * 1024))
        self.assertEqual(mod.parse_size_bytes("1GiB"), 1024**3)
        self.assertEqual(mod.parse_size_bytes("500kB"), 500_000)
        self.assertEqual(mod.parse_size_bytes("0B"), 0)
        self.assertEqual(mod.parse_mem_usage("256MiB / 1GiB"), (256 * 1024 * 1024, 1024**3))
        self.assertAlmostEqual(mod.parse_percent("1.25%"), 1.25)

        out = mod.render_prometheus([
            {"Name": "scrypted", "MemUsage": "200MiB / 1GiB", "CPUPerc": "2.50%"},
            {"Name": "homebox", "MemUsage": "40MiB / 256MiB", "CPUPerc": "0.10%"},
        ])
        self.assertIn('homelab_container_running{container="homebox"} 1', out)
        self.assertIn(f'homelab_container_memory_bytes{{container="scrypted"}} {200 * 1024 * 1024}', out)
        self.assertIn(f'homelab_container_memory_limit_bytes{{container="scrypted"}} {1024**3}', out)
        self.assertIn('homelab_container_cpu_percent{container="homebox"} 0.10', out)

        insp = mod.parse_inspect_lines("/scrypted\ttrue\t0\tfalse\n/wallos\tfalse\t4\ttrue\n")
        self.assertEqual(len(insp), 2)
        out2 = mod.render_prometheus(
            [{"Name": "scrypted", "MemUsage": "200MiB / 1GiB", "CPUPerc": "2.50%"}],
            insp,
        )
        self.assertIn('homelab_container_running{container="wallos"} 0', out2)
        self.assertIn('homelab_container_restarts_total{container="wallos"} 4', out2)
        self.assertIn('homelab_container_oom_killed{container="wallos"} 1', out2)
        self.assertIn('homelab_container_oom_killed{container="scrypted"} 0', out2)

        empty_out = mod.render_prometheus([])
        self.assertNotIn("homelab_container_running{", empty_out)

    def test_smart_stats_exporter_nvme_and_ata_rendering(self):
        mod = load_epp_module("smart-stats-exporter.py.epp")
        nvme_payload = {
            "smart_status": {"passed": True},
            "temperature": {"current": 38},
            "power_on_time": {"hours": 1240},
            "nvme_smart_health_information_log": {
                "percentage_used": 3,
                "available_spare": 100,
                "media_errors": 0,
                "critical_warning": 0,
            },
        }
        ata_payload = {
            "smart_status": {"passed": False},
            "temperature": {"current": 41},
            "ata_smart_attributes": {
                "table": [
                    {"name": "Reallocated_Sector_Ct", "raw": {"value": 2}},
                    {"name": "Current_Pending_Sector", "raw": {"value": 0}},
                ]
            },
        }
        d1 = mod.extract_device_metrics("/dev/nvme0", nvme_payload)
        d2 = mod.extract_device_metrics("/dev/sda", ata_payload)
        prom = mod.render_prometheus([d1, d2])
        self.assertIn('homelab_disk_smart_passed{device="/dev/nvme0"} 1', prom)
        self.assertIn('homelab_disk_temperature_celsius{device="/dev/nvme0"} 38.0', prom)
        self.assertIn('homelab_nvme_percentage_used{device="/dev/nvme0"} 3.0', prom)
        self.assertIn('homelab_nvme_available_spare_percent{device="/dev/nvme0"} 100.0', prom)
        self.assertIn('homelab_nvme_media_errors_total{device="/dev/nvme0"} 0', prom)
        self.assertIn('homelab_disk_smart_passed{device="/dev/sda"} 0', prom)
        self.assertIn('homelab_ata_unhealthy_sectors_total{device="/dev/sda",attribute="Reallocated_Sector_Ct"} 2', prom)


class TestRemainingScripts(unittest.TestCase):
    def test_speedtest_metrics_and_measurements(self):
        mod = load_epp_module(
            "speedtest.py.epp",
            replacements={
                "<%= $download_mb %>": "25",
                "<%= $upload_mb %>": "10",
                "<%= $latency_probes %>": "3",
            },
        )
        ok_prom = mod.format_prom(1700000000, True, 450_000_000.0, 45_000_000.0, 12.5, 1.2)
        self.assertIn("isp_speedtest_success 1", ok_prom)
        self.assertIn("isp_speedtest_download_bps 450000000.00", ok_prom)
        self.assertIn("isp_speedtest_latency_ms 12.50", ok_prom)
        self.assertIn("isp_speedtest_jitter_ms 1.20", ok_prom)

        fail_prom = mod.format_prom(1700000000, False, 0.0, 0.0, 0.0, 0.0)
        self.assertIn("isp_speedtest_success 0", fail_prom)
        self.assertNotIn("isp_speedtest_download_bps", fail_prom)

        # Warmup + 3 latency samples: 10ms, 20ms, 14ms -> median 14ms, jitter mean(|20-10|, |14-20|) = 8ms
        fake_runs = [
            types.SimpleNamespace(stdout=""),
            types.SimpleNamespace(stdout="0.020 0.010"),
            types.SimpleNamespace(stdout="0.030 0.010"),
            types.SimpleNamespace(stdout="0.024 0.010"),
        ]
        with mock.patch.object(mod.subprocess, "run", side_effect=fake_runs):
            med, jit = mod.measure_latency_ms(3)
        self.assertAlmostEqual(med, 14.0, places=3)
        self.assertAlmostEqual(jit, 8.0, places=3)

        # Download: 25,000,000 bytes in 0.5s transfer -> 400 Mbps
        dl_proc = types.SimpleNamespace(stdout="25000000 0.520 0.020")
        with mock.patch.object(mod.subprocess, "run", return_value=dl_proc):
            bps = mod.measure_download_bps(25_000_000)
        self.assertAlmostEqual(bps, 400_000_000.0, places=1)

    def test_backup_hubitat_validation_and_status(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            status_f = tmp_path / "status.json"
            mod = load_epp_module(
                "backup-hubitat.py.epp",
                replacements={"<%= $status_file %>": str(status_f)},
            )

            class FakeResp:
                def __init__(self, status, headers, body):
                    self.status = status
                    self.headers = headers
                    self._body = body

                def read(self, n=-1):
                    return self._body if n < 0 else self._body[:n]

                def __enter__(self):
                    return self

                def __exit__(self, *args):
                    return False

            # HTML login page rejected
            html_opener = mock.MagicMock()
            html_opener.open.return_value = FakeResp(
                200, {"Content-Type": "text/html"}, b"<!DOCTYPE html><html>" + b"x" * 2000
            )
            with mock.patch.object(mod, "build_opener", return_value=html_opener):
                ok, err, _ = mod.backup_hub("hub_a", {"url": "http://192.0.2.33"}, tmp_path / "out")
            self.assertFalse(ok)
            self.assertIn("HTML", err)

            # Tiny payload rejected
            tiny_opener = mock.MagicMock()
            tiny_opener.open.return_value = FakeResp(
                200, {"Content-Type": "application/octet-stream"}, b"short"
            )
            with mock.patch.object(mod, "build_opener", return_value=tiny_opener):
                ok, err, _ = mod.backup_hub("hub_a", {"url": "http://192.0.2.33"}, tmp_path / "out")
            self.assertFalse(ok)
            self.assertIn("unexpectedly small", err)

            # Valid .lzf saved & status recorded atomically
            good_bytes = b"LZF\x00" + b"\x42" * 4096
            good_opener = mock.MagicMock()
            good_opener.open.return_value = FakeResp(
                200, {"Content-Type": "application/octet-stream"}, good_bytes
            )
            with mock.patch.object(mod, "build_opener", return_value=good_opener):
                ok, err, sz = mod.backup_hub("hub_a", {"url": "http://192.0.2.33"}, tmp_path / "out")
            self.assertTrue(ok)
            self.assertEqual(err, "")
            self.assertEqual(sz, len(good_bytes))
            self.assertEqual((tmp_path / "out/hub_a/latest.lzf").read_bytes(), good_bytes)

            mod.record_hub_status("hub_a", True, "", sz)
            saved = json.loads(status_f.read_text(encoding="utf-8"))
            self.assertTrue(saved["hubitat"]["hub_a"]["last_ok"])
            self.assertEqual(saved["hubitat"]["hub_a"]["size_bytes"], sz)

    def test_smartd_alert_pushes_to_alertmanager_and_falls_back_to_smtp(self):
        mod = load_epp_module("smartd-alert.py.epp")
        with tempfile.TemporaryDirectory() as tmp:
            cfg_path = pathlib.Path(tmp) / "update-alerts.json"
            cfg_path.write_text(json.dumps({"alertmanager_url": "http://127.0.0.1:9093"}), encoding="utf-8")
            mod.CONFIG_PATH = cfg_path

            captured = []
            env = {
                "SMARTD_DEVICE": "/dev/nvme0",
                "SMARTD_FAILTYPE": "Health",
                "SMARTD_MESSAGE": "NVMe critical warning",
                "SMARTD_FULLMESSAGE": "Media errors > 0",
            }
            with mock.patch.dict(mod.os.environ, env, clear=False), \
                 mock.patch.object(sys, "argv", ["homelab-smartd-alert"]), \
                 mock.patch.object(mod, "push_alertmanager", side_effect=lambda u, a: captured.append((u, a)) or True):
                rc = mod.main()
            self.assertEqual(rc, 0)
            self.assertEqual(len(captured), 1)
            self.assertEqual(captured[0][1]["labels"]["alertname"], "HomelabSmartdAlert")
            self.assertEqual(captured[0][1]["labels"]["severity"], "critical")
            self.assertEqual(captured[0][1]["labels"]["device"], "/dev/nvme0")

            # Alertmanager failure falls back to send_email
            emailed = []
            with mock.patch.dict(mod.os.environ, env, clear=False), \
                 mock.patch.object(sys, "argv", ["homelab-smartd-alert", "--test"]), \
                 mock.patch.object(mod, "push_alertmanager", side_effect=OSError("connection refused")), \
                 mock.patch.object(mod, "send_email", side_effect=lambda c, s, b: emailed.append((s, b)) or True):
                rc2 = mod.main()
            self.assertEqual(rc2, 0)
            self.assertEqual(len(emailed), 1)
            self.assertIn("/dev/nvme0", emailed[0][0])

    def test_backup_resolve_paths_symlinks_cycles_and_broken(self):
        import io
        import os

        mod = load_epp_module("backup-resolve-paths.py.epp")
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(os.path.realpath(tmp))
            backup_dir = root / "homelab-backups" / "cloudflare_r2"
            backup_dir.mkdir(parents=True)
            (backup_dir / "regular.txt").write_text("ok", encoding="utf-8")

            # External file target (absolute symlink)
            ext_file = root / "ext-file.txt"
            ext_file.write_text("secret", encoding="utf-8")
            (backup_dir / "link-file").symlink_to(ext_file)

            # External dir target (relative symlink) with nested symlink to a third dir
            ext_dir = root / "ext-dir"
            ext_dir.mkdir()
            (ext_dir / "data.bin").write_text("data", encoding="utf-8")
            nested_target = root / "nested-target"
            nested_target.mkdir()
            (nested_target / "deep.txt").write_text("deep", encoding="utf-8")
            (ext_dir / "nested-link").symlink_to(nested_target)
            # Symlink pointing back into backup_dir (cycle!)
            (ext_dir / "cycle-back").symlink_to(backup_dir)
            (backup_dir / "link-dir").symlink_to(os.path.relpath(ext_dir, backup_dir))

            # Redundant symlink to an item already inside ext_dir
            (backup_dir / "redundant-file").symlink_to(ext_dir / "data.bin")

            # Broken/dangling symlink inside backup_dir
            (backup_dir / "broken-link").symlink_to(root / "does-not-exist")

            # Missing configured path
            missing_dir = root / "missing-dir"

            # Root path that is itself a symlink
            root_link_target = root / "real-extra"
            root_link_target.mkdir()
            (root_link_target / "x.txt").write_text("x", encoding="utf-8")
            root_link = root / "linked-extra"
            root_link.symlink_to(root_link_target)

            err_buf = io.StringIO()
            resolved = mod.resolve_extra_paths(
                [str(backup_dir), str(missing_dir), str(root_link)],
                stderr=err_buf,
            )
            self.assertIn(str(backup_dir), resolved)
            self.assertIn(str(root_link), resolved)
            self.assertIn(str(ext_file), resolved)
            self.assertIn(str(ext_dir), resolved)
            self.assertIn(str(nested_target), resolved)
            self.assertIn(str(root_link_target), resolved)
            # Redundant child file inside ext_dir should be subsumed by ext_dir
            self.assertNotIn(str(ext_dir / "data.bin"), resolved)
            # Broken symlink target & missing root path must not be emitted
            self.assertNotIn(str(root / "does-not-exist"), resolved)
            self.assertNotIn(str(missing_dir), resolved)
            # Warnings logged for broken symlink and missing directory
            warnings = err_buf.getvalue()
            self.assertIn("Broken symlink skipped", warnings)
            self.assertIn("does not exist", warnings)

    def test_grafana_provision_alerting_check_and_apply(self):
        mod = load_epp_module("grafana-provision-alerting.py.epp")
        with tempfile.TemporaryDirectory() as tmp:
            cfg_path = pathlib.Path(tmp) / "homelab-alerting.json"
            cfg_path.write_text(
                json.dumps({"port": 3000, "admin_user": "admin", "admin_password": "pw", "alertmanagers_choice": "external"}),
                encoding="utf-8",
            )
            mod.CONFIG_PATH = cfg_path

            with mock.patch.object(mod, "wait_for_grafana", return_value=True), \
                 mock.patch.object(mod, "api_request", return_value=(200, {"alertmanagersChoice": "external"})), \
                 mock.patch.object(sys, "argv", ["grafana-provision-alerting", "--check"]):
                self.assertEqual(mod.main(), 0)

            with mock.patch.object(mod, "wait_for_grafana", return_value=True), \
                 mock.patch.object(mod, "api_request", return_value=(200, {"alertmanagersChoice": "internal"})), \
                 mock.patch.object(sys, "argv", ["grafana-provision-alerting", "--check"]):
                self.assertEqual(mod.main(), 1)

            calls = []
            def fake_api(base_url, auth, method, path, payload=None):
                calls.append((method, path, payload))
                if method == "GET":
                    return (200, {"alertmanagersChoice": "internal"})
                return (202, {"message": "ok"})

            with mock.patch.object(mod, "wait_for_grafana", return_value=True), \
                 mock.patch.object(mod, "api_request", side_effect=fake_api), \
                 mock.patch.object(sys, "argv", ["grafana-provision-alerting"]):
                self.assertEqual(mod.main(), 0)
            self.assertEqual(calls[1], ("POST", "/api/v1/ngalert/admin_config", {"alertmanagersChoice": "external"}))


class TestAsusRouterIntegration(unittest.TestCase):
    def test_router_stats_parsing_prometheus_and_audit(self):
        mod = load_epp_module("router-stats.py.epp")
        now_ts = 1_800_000_000
        raw = "\n".join([
            "===NVRAM===",
            "productid=RT-BE92U",
            "firmver=3.0.0.6",
            "buildno=102",
            "extendno=40497-g1cea13e",
            "webs_state_flag=0",
            "webs_state_info=3006_102_40497",
            "wan0_ifname=vlan4094",
            "wan0_gw_ifname=vlan4094",
            "upnp_enable=0",
            "misc_http_x=0",
            "sshd_enable=2",
            "vpn_server1_state=2",
            "cfg_device_list=<RP-AX58>192.0.2.4>02:00:00:00:01:01>0<RP-AX58>192.0.2.5>02:00:00:00:01:02>0<RT-BE92U>192.0.2.1>02:00:00:00:01:03>1",
            "===UPTIME===",
            "1075618.76 3723264.88",
            "===LOAD===",
            "1.61 1.73 1.63 3/237 27571",
            "===MEM===",
            "MemTotal:         995404 kB",
            "MemFree:          145708 kB",
            "MemAvailable:     253416 kB",
            "===THERMAL===",
            "62560",
            "===NET===",
            "vlan4094: 208925488787 188094791 0 2 0 0 0 5 29915557393 70690803 0 1 0 0 0 0",
            "br0: 30043732534 77101171 0 14 0 0 0 1727647 209195609605 184557554 0 0 0 0 0 0",
            "tun21: 569855523 834871 0 0 0 0 0 0 644550655 989109 0 0 0 0 0 0",
            "===WLTEMP===",
            "wl0 65 (0x41)",
            "wl1 64 (0x40)",
            "wl2 60 (0x3c)",
            "===WLCLIENTS===",
            "wl0.1 8",
            "wl0.2 2",
            "wl1.1 5",
            "wl2.1 1",
            "===WG===",
            "wgs1\tpriv\tpub\t51820\toff",
            f"wgs1\tpeer1\tpsk\t1.2.3.4:1234\t10.6.0.2/32\t{now_ts - 30}\t1000\t2000\t0",
            f"wgs1\tpeer2\tpsk\t(none)\t10.6.0.3/32\t{now_ts - 900}\t0\t0\t0",
            "===LEASES===",
            "85918 aa:bb:cc:dd:ee:01 192.0.2.33 hubitat 01:aa",
            "56295 aa:bb:cc:dd:ee:02 192.0.2.124 * 01:bb",
            "===VSERVER===",
            "-N VSERVER",
            "===UPNP===",
        ])
        parsed = mod.parse_router_snapshot(raw, now_ts=now_ts)
        self.assertAlmostEqual(parsed["cpu_temp"], 62.56, places=2)
        self.assertEqual(parsed["wifi_clients"], {"2.4ghz": 10, "5ghz": 5, "6ghz": 1})
        self.assertEqual(parsed["ovpn_up"], 1)
        self.assertEqual(parsed["wg_up"], 1)

        # ControlMaster multiplexing uses existing socket cleanly without ControlPersist
        import socket as _sock
        cfg = {"ssh_key_path": "/tmp/key", "ssh_user": "admin", "host": "192.0.2.1"}
        cmd_no_ctrl = mod.build_ssh_cmd(cfg, "stats")
        self.assertNotIn("ControlMaster=no", cmd_no_ctrl)
        with tempfile.TemporaryDirectory() as td:
            ctrl = pathlib.Path(td) / "ssh-control.sock"
            # Non-existent socket is skipped
            self.assertNotIn(f"ControlPath={ctrl}", mod.build_ssh_cmd(cfg, "stats", control_path=ctrl))
            s = _sock.socket(_sock.AF_UNIX, _sock.SOCK_STREAM)
            try:
                s.bind(str(ctrl))
                cmd_ctrl = mod.build_ssh_cmd(cfg, "stats", control_path=ctrl)
                self.assertIn("ControlMaster=no", cmd_ctrl)
                self.assertIn(f"ControlPath={ctrl}", cmd_ctrl)
                self.assertNotIn("ControlPersist=3600", cmd_ctrl)
            finally:
                s.close()
        self.assertEqual(parsed["wg_peers_total"], 2)
        self.assertEqual(parsed["wg_peers_active"], 1)
        self.assertEqual(len(parsed["aimesh_nodes"]), 2)
        self.assertEqual(parsed["aimesh_nodes"][0]["model"], "RP-AX58")
        self.assertEqual(parsed["leases"]["aa:bb:cc:dd:ee:01"]["hostname"], "hubitat")
        self.assertEqual(parsed["leases"]["aa:bb:cc:dd:ee:02"]["hostname"], "")

        prom = mod.render_prometheus(parsed, ok=True)
        self.assertIn("homelab_router_scrape_success 1", prom)
        self.assertIn("homelab_router_cpu_temp_celsius 62.6", prom)
        self.assertIn('homelab_router_wifi_clients{band="2.4ghz"} 10', prom)
        self.assertIn('homelab_router_vpn_up{tunnel="openvpn_server1"} 1', prom)
        self.assertIn("homelab_router_aimesh_nodes_online 2", prom)
        self.assertIn('homelab_router_aimesh_node_up{model="RP-AX58",mac="02:00:00:00:01:01",ip="192.0.2.4"} 1', prom)
        self.assertIn('homelab_router_net_receive_bytes_total{interface="vlan4094",role="wan"} 208925488787', prom)

        # Clean router passes security & firmware audit with 0 findings
        clean_audit = mod.evaluate_router_audit(parsed, [])
        self.assertEqual(clean_audit["security_findings"], [])
        self.assertIsNone(clean_audit["firmware_update"])

        # Dirty router catches WAN HTTP, UPnP, unexpected VSERVER forward, and firmware update
        dirty = json.loads(json.dumps(parsed))
        dirty["nvram"]["misc_http_x"] = "1"
        dirty["nvram"]["upnp_enable"] = "1"
        dirty["nvram"]["webs_state_flag"] = "1"
        dirty["nvram"]["webs_state_info"] = "3006_102_41000"
        dirty["vserver_lines"] = [
            "-N VSERVER",
            "-A VSERVER -p tcp -m tcp --dport 9432 -j DNAT --to-destination 192.0.2.1:8443",
        ]
        dirty_audit = mod.evaluate_router_audit(dirty, [])
        self.assertEqual(len(dirty_audit["security_findings"]), 3)
        self.assertIn("RT-BE92U firmware", dirty_audit["firmware_update"])

    def test_router_backup_and_lan_watch_lease_enrichment(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            status_f = tmp_path / "status.json"
            bkp_mod = load_epp_module(
                "backup-router.py.epp",
                replacements={"<%= $status_file %>": str(status_f)},
            )
            cfg = {
                "host": "192.0.2.1",
                "ssh_port": 22,
                "ssh_user": "admin",
                "ssh_key_path": "/tmp/k",
                "use_forced_command": True,
            }
            called_cmds = []
            fake_runs = [
                types.SimpleNamespace(returncode=0, stdout=b"HDR2" + b"X" * 2048, stderr=b""),
                types.SimpleNamespace(returncode=0, stdout=b"productid=RT-BE92U\n", stderr=b""),
                types.SimpleNamespace(returncode=0, stdout=b"\x1f\x8b" + b"Y" * 512, stderr=b""),
                types.SimpleNamespace(returncode=0, stdout=b"85918 aa:bb:cc:dd:ee:01 192.0.2.33 hubitat 01:aa\n", stderr=b""),
            ]
            def fake_run(cmd, **kwargs):
                called_cmds.append(cmd[-1])
                return fake_runs[len(called_cmds) - 1]
            with mock.patch.object(bkp_mod.subprocess, "run", side_effect=fake_run):
                ok, err, total = bkp_mod.run_router_backup(cfg, tmp_path / "router")
            self.assertTrue(ok)
            self.assertEqual(called_cmds, ["backup-nvram-cfg", "backup-nvram-show", "backup-jffs", "backup-leases"])
            self.assertEqual(err, "")
            self.assertGreater(total, 2500)
            self.assertTrue((tmp_path / "router/nvram.cfg").is_file())
            self.assertTrue((tmp_path / "router/jffs.tar.gz").is_file())

            bkp_mod.record_router_status(True, "", total)
            st = json.loads(status_f.read_text(encoding="utf-8"))
            self.assertTrue(st["router"]["last_ok"])

            # Verify lan-watch enriches MAC hostnames from router leases cache
            lw_mod = load_epp_module("lan-watch.py.epp")
            leases_f = tmp_path / "dhcp_leases.json"
            leases_f.write_text(
                json.dumps({
                    "leases": {
                        "AA:BB:CC:DD:EE:01": {"ip": "192.0.2.33", "hostname": "hubitat"},
                        "aa:bb:cc:dd:ee:02": {"ip": "192.0.2.124", "hostname": "*"},
                    }
                }),
                encoding="utf-8",
            )
            hosts = lw_mod.load_router_dhcp_hostnames(str(leases_f))
            self.assertEqual(hosts, {"aa:bb:cc:dd:ee:01": "hubitat"})

    def test_adguard_stats_exporter_incremental_rotation_and_enrichment(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            data_dir = tmp_path / "adguard" / "data"
            data_dir.mkdir(parents=True)
            desired_f = tmp_path / "desired.json"
            leases_f = tmp_path / "dhcp_leases.json"
            prom_f = tmp_path / "adguard.prom"
            state_f = tmp_path / "state.json"

            desired_f.write_text(
                json.dumps({"bypass_clients": [{"name": "Work Laptop", "ids": ["192.0.2.50"]}]}),
                encoding="utf-8",
            )
            leases_f.write_text(
                json.dumps({"leases": {"aa:bb:cc:dd:ee:01": {"ip": "192.0.2.33", "hostname": "hubitat"}}}),
                encoding="utf-8",
            )

            mod = load_epp_module(
                "adguard-stats-exporter.py.epp",
                replacements={
                    "<%= $data_dir %>": str(tmp_path / "adguard"),
                    "<%= $desired_file %>": str(desired_f),
                    "<%= $textfile_path %>": str(prom_f),
                    "<%= $state_file %>": str(state_f),
                    "<%= $dhcp_leases_file %>": str(leases_f),
                    "<%= $top_n %>": "15",
                },
            )

            from datetime import datetime, timezone
            now_dt = datetime(2026, 12, 26, 15, 0, 0, tzinfo=timezone.utc)
            log_cur = data_dir / "querylog.json"
            log_rot = data_dir / "querylog.json.1"

            # Initial write: 1 old (>24h, ignored on backfill), 2 recent (1 allowed cached, 1 blocked)
            initial_lines = [
                json.dumps({"T": "2026-12-24T10:00:00.000000Z", "QH": "old.example", "QT": "A", "IP": "192.0.2.99", "Elapsed": 1000000, "Result": {"IsFiltered": False, "Reason": 0}}),
                json.dumps({"T": "2026-12-26T14:30:00.123456789Z", "QH": "api.hubitat.com", "QT": "A", "IP": "192.0.2.33", "Elapsed": 2000000, "Cached": True, "Result": {"IsFiltered": False, "Reason": 0}}),
                json.dumps({"T": "2026-12-26T14:45:00.500000Z", "QH": "ads.tracker.example.", "QT": "HTTPS", "IP": "192.0.2.33", "Elapsed": 5000000, "Cached": False, "Result": {"IsFiltered": True, "Reason": 3}}),
            ]
            log_cur.write_text("\n".join(initial_lines) + "\n", encoding="utf-8")

            st = mod.default_state()
            ok = mod.update_state_from_logs(st, data_dir, now_dt=now_dt)
            self.assertTrue(ok)
            self.assertEqual(st["queries_total"], 2)
            self.assertEqual(st["blocked_total"], 1)
            self.assertEqual(st["cached_total"], 1)
            self.assertEqual(st["qtypes"], {"A": 1, "HTTPS": 1})
            self.assertEqual(st["reasons"], {"allowed": 1, "blocklist": 1})

            # Incremental append: 1 new line + 1 partial line (must wait for newline)
            extra = json.dumps({"T": "2026-12-26T14:50:00Z", "QH": "work.example", "QT": "AAAA", "IP": "192.0.2.50", "Elapsed": 3000000, "Cached": False, "Result": {"IsFiltered": False, "Reason": 0}})
            with log_cur.open("a", encoding="utf-8") as fh:
                fh.write(extra + "\n")
                fh.write('{"T":"2026-12-26T14:51:00Z","QH":"partial')
            mod.update_state_from_logs(st, data_dir, now_dt=now_dt)
            self.assertEqual(st["queries_total"], 3)
            self.assertEqual(st["blocked_total"], 1)

            # Rotate: finish partial line in old file, rename to querylog.json.1, create fresh querylog.json
            with log_cur.open("a", encoding="utf-8") as fh:
                fh.write('.example","QT":"A","IP":"192.0.2.33","Elapsed":4000000,"Result":{"IsFiltered":true,"Reason":8}}\n')
            log_cur.rename(log_rot)
            new_entry = json.dumps({"T": "2026-12-26T14:55:00Z", "QH": "ads.tracker.example", "QT": "A", "IP": "192.0.2.33", "Elapsed": 1000000, "Result": {"IsFiltered": True, "Reason": 3}})
            log_cur.write_text(new_entry + "\n", encoding="utf-8")

            mod.update_state_from_logs(st, data_dir, now_dt=now_dt)
            self.assertEqual(st["queries_total"], 5)
            self.assertEqual(st["blocked_total"], 3)
            self.assertEqual(st["reasons"]["blocked_service"], 1)
            self.assertAlmostEqual(st["processing_seconds_sum"], 0.015, places=6)

            names = mod.load_client_names(desired_f, leases_f)
            prom = mod.render_prometheus(st, ok=True, client_names=names, top_n=15)
            self.assertIn("homelab_adguard_scrape_success 1", prom)
            self.assertIn("homelab_adguard_queries_total 5", prom)
            self.assertIn("homelab_adguard_blocked_total 3", prom)
            self.assertIn("homelab_adguard_cached_total 1", prom)
            self.assertIn('homelab_adguard_top_blocked_domains_24h{domain="ads.tracker.example"} 2', prom)
            self.assertIn('homelab_adguard_top_served_domains_24h{domain="api.hubitat.com"} 1', prom)
            self.assertIn('homelab_adguard_top_served_domains_24h{domain="work.example"} 1', prom)
            self.assertIn('homelab_adguard_top_clients_24h{client="hubitat (192.0.2.33)"} 4', prom)
            self.assertIn('homelab_adguard_top_clients_24h{client="Work Laptop (192.0.2.50)"} 1', prom)
            self.assertIn('homelab_adguard_top_blocked_clients_24h{client="hubitat (192.0.2.33)"} 3', prom)
            self.assertIn(
                'homelab_adguard_queries_by_client_reason_total{client="hubitat (192.0.2.33)",reason="allowed"} 1',
                prom,
            )
            self.assertIn(
                'homelab_adguard_queries_by_client_reason_total{client="hubitat (192.0.2.33)",reason="blocklist"} 2',
                prom,
            )
            self.assertIn(
                'homelab_adguard_queries_by_client_reason_total{client="hubitat (192.0.2.33)",reason="blocked_service"} 1',
                prom,
            )
            self.assertIn(
                'homelab_adguard_queries_by_client_reason_total{client="Work Laptop (192.0.2.50)",reason="allowed"} 1',
                prom,
            )
            self.assertIn(
                'homelab_adguard_queries_by_client_cached_total{client="hubitat (192.0.2.33)"} 1',
                prom,
            )


class TestBluetoothAndFirmwareAlerts(unittest.TestCase):
    def test_kernel_firmware_and_bt_log_parsing(self):
        mod = load_epp_module("update-check.py.epp")

        # Missing Broadcom firmware patch + unpatched ROM build 0000
        missing_boot = "\n".join([
            "2026-12-25T02:38:39-0500 htpc kernel: Bluetooth: hci0: BCM: chip id 63",
            "2026-12-25T02:38:39-0500 htpc kernel: Bluetooth: hci0: BCM20702A1 (001.002.014) build 0000",
            "2026-12-25T02:38:39-0500 htpc kernel: Bluetooth: hci0: BCM: firmware Patch file not found, tried:",
            "2026-12-25T02:38:39-0500 htpc kernel: Bluetooth: hci0: BCM: 'brcm/BCM20702A1-0a5c-21e8.hcd'",
        ])
        findings = mod.parse_kernel_firmware_and_bt_logs(missing_boot, "", check_bt=True)
        self.assertEqual(len(findings), 1)
        self.assertIn("missing firmware patch", findings[0])

        # Reloaded after installing patch: build 0000 -> Patch -> build 1764 => clean!
        patched_boot = missing_boot + "\n" + "\n".join([
            "2026-12-26T10:00:10-0500 htpc kernel: Bluetooth: hci0: BCM20702A1 (001.002.014) build 0000",
            "2026-12-26T10:00:10-0500 htpc kernel: Bluetooth: hci0: BCM20702A1 'brcm/BCM20702A1-0a5c-21e8.hcd' Patch",
            "2026-12-26T10:00:11-0500 htpc kernel: Bluetooth: hci0: BCM20702A1 (001.002.014) build 1764",
        ])
        self.assertEqual(mod.parse_kernel_firmware_and_bt_logs(patched_boot, "", check_bt=True), [])

        # Generic kernel Direct firmware load failure (e.g. NIC/Wi-Fi) is caught, regulatory.db ignored
        direct_fail_boot = "\n".join([
            "2026-12-26T10:00:01-0500 htpc kernel: cfg80211: Direct firmware load for regulatory.db failed with error -2",
            "2026-12-26T10:00:02-0500 htpc kernel: r8169 0000:02:00.0: Direct firmware load for rtl_nic/rtl8125b-2.fw failed with error -2",
        ])
        direct_findings = mod.parse_kernel_firmware_and_bt_logs(direct_fail_boot, "", check_bt=True)
        self.assertEqual(len(direct_findings), 1)
        self.assertIn("rtl_nic/rtl8125b-2.fw", direct_findings[0])

        # Recent 26h BLE transport corruption burst & HCI tx timeouts
        recent_bad = "\n".join([
            "2026-12-26T08:37:20-0500 htpc kernel: Bluetooth: Unexpected continuation frame (len 27)",
            "2026-12-26T08:37:20-0500 htpc kernel: Bluetooth: Unexpected continuation frame (len 27)",
            "2026-12-26T08:58:19-0500 htpc kernel: Bluetooth: Unexpected start frame (len 27)",
            "2026-12-26T09:00:00-0500 htpc kernel: Bluetooth: hci0: command 0x200e tx timeout",
        ])
        bt_err = mod.parse_kernel_firmware_and_bt_logs(patched_boot, recent_bad, check_bt=True)
        self.assertEqual(len(bt_err), 1)
        self.assertIn("3 unexpected L2CAP frame(s)", bt_err[0])
        self.assertIn("1 HCI tx timeout(s)", bt_err[0])
        # Disabled bluetooth suppresses BT transport alerts
        self.assertEqual(mod.parse_kernel_firmware_and_bt_logs(patched_boot, recent_bad, check_bt=False), [])

    def test_bluetooth_runtime_power_and_fwupd_and_upstream_checks(self):
        mod = load_epp_module("update-check.py.epp")
        with tempfile.TemporaryDirectory() as tmp:
            sys_root = pathlib.Path(tmp) / "sys"
            (sys_root / "module/btusb/parameters").mkdir(parents=True)
            (sys_root / "module/btusb/parameters/enable_autosuspend").write_text("Y\n", encoding="utf-8")
            dev = sys_root / "bus/usb/devices/1-1.4"
            (dev / "power").mkdir(parents=True)
            (dev / "idVendor").write_text("0a5c\n", encoding="utf-8")
            (dev / "idProduct").write_text("21e8\n", encoding="utf-8")
            (dev / "power/control").write_text("auto\n", encoding="utf-8")

            dis = sys_root / "bus/usb/devices/3-10"
            dis.mkdir(parents=True)
            (dis / "idVendor").write_text("8087\n", encoding="utf-8")
            (dis / "idProduct").write_text("0026\n", encoding="utf-8")
            (dis / "authorized").write_text("1\n", encoding="utf-8")

            cfg = {
                "bluetooth_enabled": True,
                "bluetooth_disable_autosuspend": True,
                "bluetooth_usb_devices": [{"vendor": "0a5c", "product": "21e8", "label": "Broadcom BCM20702A1"}],
                "bluetooth_disabled_adapters": [{"vendor": "8087", "product": "0026", "label": "Intel AX201"}],
            }
            bad = mod.check_bluetooth_runtime_power(cfg, sys_root=str(sys_root))
            self.assertEqual(len(bad), 3)
            self.assertIn("enable_autosuspend", bad[0])
            self.assertIn("power/control", bad[1])
            self.assertIn("authorized", bad[2])

            (sys_root / "module/btusb/parameters/enable_autosuspend").write_text("N\n", encoding="utf-8")
            (dev / "power/control").write_text("on\n", encoding="utf-8")
            (dis / "authorized").write_text("0\n", encoding="utf-8")
            self.assertEqual(mod.check_bluetooth_runtime_power(cfg, sys_root=str(sys_root)), [])

        # fwupdmgr JSON parsing
        fw_json = json.dumps({
            "Devices": [
                {
                    "Name": "Samsung SSD 990 PRO 1TB",
                    "Version": "3B2QJXD7",
                    "Releases": [{"Version": "4B2QJXD7", "Urgency": "high"}],
                },
                {
                    "Name": "No Updates Device",
                    "Version": "1.0",
                    "Releases": [],
                },
            ]
        })
        fw_updates = mod.parse_fwupdmgr_updates(fw_json)
        self.assertEqual(len(fw_updates), 1)
        self.assertIn("Samsung SSD 990 PRO 1TB", fw_updates[0])
        self.assertIn("3B2QJXD7 -> available 4B2QJXD7", fw_updates[0])
        self.assertEqual(mod.parse_fwupdmgr_updates(""), [])
        self.assertEqual(mod.parse_fwupdmgr_updates("not json"), [])

        # Firmware APT extraction
        self.assertEqual(
            mod.extract_firmware_apt_packages(["curl", "linux-firmware", "intel-microcode", "vim", "firmware-sof-signed"]),
            ["firmware-sof-signed", "intel-microcode", "linux-firmware"],
        )

        # Upstream pinned BT firmware commit check
        fw_files = {
            "brcm/BCM20702A1-0a5c-21e8.hcd": {
                "github_repo": "winterheart/broadcom-bt-firmware",
                "github_branch": "master",
                "github_path": "brcm/BCM20702A1-0a5c-21e8.hcd",
                "commit": "ddb24edc5169d064af3f405d6307aa4661a2cc52",
            }
        }
        with mock.patch.object(mod, "fetch_github_latest_path_commit", return_value="ddb24edc5169d064af3f405d6307aa4661a2cc52"):
            self.assertEqual(mod.check_bluetooth_firmware_updates(fw_files), [])
        with mock.patch.object(mod, "fetch_github_latest_path_commit", return_value="1111111111111111111111111111111111111111"):
            ups = mod.check_bluetooth_firmware_updates(fw_files)
            self.assertEqual(len(ups), 1)
            self.assertIn("ddb24edc5169 -> upstream 111111111111", ups[0])

    def test_smoke_test_bluetooth_check(self):
        mod = load_epp_module("smoke-test.py.epp", replacements={"<%= $config_file %>": "/tmp/smoke.json"})
        with tempfile.TemporaryDirectory() as tmp:
            sys_root = pathlib.Path(tmp) / "sys"
            fw_root = pathlib.Path(tmp) / "fw"
            (sys_root / "module/btusb/parameters").mkdir(parents=True)
            (sys_root / "module/btusb/parameters/enable_autosuspend").write_text("N\n", encoding="utf-8")
            dev = sys_root / "bus/usb/devices/1-1.4"
            (dev / "power").mkdir(parents=True)
            (dev / "idVendor").write_text("0a5c\n", encoding="utf-8")
            (dev / "idProduct").write_text("21e8\n", encoding="utf-8")
            (dev / "power/control").write_text("on\n", encoding="utf-8")

            dis = sys_root / "bus/usb/devices/3-10"
            dis.mkdir(parents=True)
            (dis / "idVendor").write_text("8087\n", encoding="utf-8")
            (dis / "idProduct").write_text("0026\n", encoding="utf-8")
            (dis / "authorized").write_text("0\n", encoding="utf-8")

            fw_file = fw_root / "brcm/BCM20702A1-0a5c-21e8.hcd"
            fw_file.parent.mkdir(parents=True)
            payload = b"dummy-hcd-firmware-bytes"
            fw_file.write_bytes(payload)
            import hashlib
            good_sha = hashlib.sha256(payload).hexdigest()

            cfg = {
                "bluetooth": {
                    "enabled": True,
                    "disable_autosuspend": True,
                    "usb_devices": [{"vendor": "0a5c", "product": "21e8", "label": "Broadcom BCM20702A1"}],
                    "disabled_adapters": [{"vendor": "8087", "product": "0026", "label": "Intel AX201"}],
                    "firmware_files": {"brcm/BCM20702A1-0a5c-21e8.hcd": {"sha256": good_sha}},
                }
            }
            runner = mod.SmokeRunner(use_color=False, json_mode=True, skip_external=True)
            mod.check_bluetooth(runner, cfg, sys_root=str(sys_root), fw_root=str(fw_root))
            self.assertEqual(runner.counts["FAIL"], 0)
            self.assertEqual(runner.counts["PASS"], 4)

            # Corrupt firmware file + still-authorized disabled adapter trigger FAIL
            fw_file.write_bytes(b"corrupted")
            (dis / "authorized").write_text("1\n", encoding="utf-8")
            runner2 = mod.SmokeRunner(use_color=False, json_mode=True, skip_external=True)
            mod.check_bluetooth(runner2, cfg, sys_root=str(sys_root), fw_root=str(fw_root))
            self.assertEqual(runner2.counts["FAIL"], 2)


class TestVictoriaLogsShippers(unittest.TestCase):
    def test_docker_logs_shipper_demux_level_and_cursor(self):
        import struct
        mod = load_epp_module(
            "docker-logs-shipper.py.epp",
            replacements={
                "<%= $vl_url %>": "http://127.0.0.1:9428",
                "<%= $state_file %>": "/tmp/dl-state.json",
                "<%= $poll_interval %>": "15",
                "<%= $exclude_list %>": "noisy",
            },
        )
        msg1 = b"2026-12-27T18:45:01.100000000Z INFO starting homeassistant\n"
        msg2 = b"2026-12-27T18:45:02.200000000Z \x1b[31mERROR\x1b[0m failed to connect\n"
        framed = (
            bytes([1, 0, 0, 0]) + struct.pack(">I", len(msg1)) + msg1
            + bytes([2, 0, 0, 0]) + struct.pack(">I", len(msg2)) + msg2
        )
        entries, max_ns = mod.parse_log_entries("homeassistant", "abcdef0123456789", framed, is_tty=False, last_ts_ns=0)
        self.assertEqual(len(entries), 2)
        self.assertEqual(entries[0]["stream"], "stdout")
        self.assertEqual(entries[0]["level"], "info")
        self.assertEqual(entries[0]["container"], "homeassistant")
        self.assertEqual(entries[1]["stream"], "stderr")
        self.assertEqual(entries[1]["level"], "error")
        self.assertNotIn("\x1b", entries[1]["_msg"])

        # Re-parsing with cursor skips already shipped lines
        entries2, max_ns2 = mod.parse_log_entries("homeassistant", "abcdef0123456789", framed, is_tty=False, last_ts_ns=max_ns)
        self.assertEqual(entries2, [])
        self.assertEqual(max_ns2, max_ns)

        # TTY raw stream fallback
        tty_raw = b"2026-12-27T18:45:03.000000000Z WARNING low battery\n"
        tty_entries, _ = mod.parse_log_entries("scrypted", "1234567890ab", tty_raw, is_tty=True, last_ts_ns=0)
        self.assertEqual(len(tty_entries), 1)
        self.assertEqual(tty_entries[0]["level"], "warn")

        # JSON-formatted log line level extraction
        self.assertEqual(mod.detect_level('{"level":"warning","msg":"slow"}', "stdout"), "warn")
        self.assertEqual(mod.detect_level('{"lvl":"fatal","msg":"boom"}', "stdout"), "error")

        # 3-letter zerolog (homebox), PHP-FPM access logs (wallos), Postgres LOG:, and Apache/Nginx notice on stderr
        self.assertEqual(
            mod.detect_level("3:48AM INF ../go/src/app/internal/web/mid/logger.go:61 > request finished status=200", "stderr"),
            "info",
        )
        self.assertEqual(mod.detect_level("3:48AM WRN slow query", "stderr"), "warn")
        self.assertEqual(mod.detect_level("3:48AM ERR db locked", "stderr"), "error")
        self.assertEqual(mod.detect_level('127.0.0.1 -  29/Dec/2026:22:48:44 -0500 "GET /health.php" 200', "stderr"), "info")
        self.assertEqual(mod.detect_level('127.0.0.1 -  29/Dec/2026:22:48:27 -0500 "GET /index.php" 302', "stderr"), "info")
        self.assertEqual(mod.detect_level('127.0.0.1 -  29/Dec/2026:22:48:27 -0500 "GET /missing.php" 404', "stderr"), "warn")
        self.assertEqual(mod.detect_level('127.0.0.1 -  29/Dec/2026:22:48:27 -0500 "POST /save.php" 500', "stderr"), "error")
        self.assertEqual(mod.detect_level("2026-12-29 22:44:26.403 EST [27] LOG:  checkpoint starting: time", "stderr"), "info")
        self.assertEqual(mod.detect_level("2026-12-29 22:44:26.403 EST [27] ERROR:  duplicate key", "stderr"), "error")
        self.assertEqual(mod.detect_level("2026/12/29 13:54:23 [notice] 12#12: start worker process 21", "stderr"), "info")
        self.assertEqual(mod.detect_level("/entrypoint.sh: line 150: crond: Operation not permitted", "stderr"), "error")
        self.assertEqual(
            mod.detect_level("SCRYPTED_DOCKER_AVAHI != true, not starting avahi-daemon", "stderr"),
            "info",
        )

        # Multiline Python tracebacks fold into a single log entry
        tb_lines = [
            b"2026-12-31T13:06:17.980000000Z 2026-12-31 08:06:17.980 ERROR [SolixBLE.device] Failed to process packet!\n",
            b"2026-12-31T13:06:17.980100000Z Traceback (most recent call last):\n",
            b'2026-12-31T13:06:17.980200000Z   File "/app/device.py", line 391, in _decrypt\n',
            b"2026-12-31T13:06:17.980300000Z     raise ValueError(\"bad padding\")\n",
            b"2026-12-31T13:06:17.980400000Z ValueError: Data must be padded to 16 byte boundary\n",
            b"2026-12-31T13:06:18.500000000Z 2026-12-31 08:06:18.500 INFO [homeassistant] recovered\n",
        ]
        tb_framed = b"".join(bytes([2, 0, 0, 0]) + struct.pack(">I", len(l)) + l for l in tb_lines)
        tb_entries, _ = mod.parse_log_entries("homeassistant", "abcdef0123456789", tb_framed, is_tty=False, last_ts_ns=0)
        self.assertEqual(len(tb_entries), 2)
        self.assertEqual(tb_entries[0]["level"], "error")
        self.assertIn("Traceback (most recent call last):", tb_entries[0]["_msg"])
        self.assertIn("ValueError: Data must be padded to 16 byte boundary", tb_entries[0]["_msg"])
        self.assertEqual(tb_entries[1]["level"], "info")

        # Successful /health.php and /status.php access probes are dropped, errors kept
        hc_lines = [
            b'2026-12-31T13:07:00.000000000Z 127.0.0.1 -  31/Dec/2026:08:07:00 -0500 "GET /health.php" 200\n',
            b'2026-12-31T13:07:01.000000000Z 172.21.0.1 - - [31/Dec/2026:08:07:01 -0500] "GET /status.php HTTP/1.1" 200 123\n',
            b'2026-12-31T13:07:02.000000000Z 127.0.0.1 -  31/Dec/2026:08:07:02 -0500 "GET /health.php" 500\n',
        ]
        hc_framed = b"".join(bytes([1, 0, 0, 0]) + struct.pack(">I", len(l)) + l for l in hc_lines)
        hc_entries, _ = mod.parse_log_entries("wallos", "abcdef0123456789", hc_framed, is_tty=False, last_ts_ns=0)
        self.assertEqual(len(hc_entries), 1)
        self.assertEqual(hc_entries[0]["level"], "error")

    def test_hubitat_logs_shipper_transform_and_ws_framing(self):
        import io
        mod = load_epp_module(
            "hubitat-logs-shipper.py.epp",
            replacements={
                "<%= $vl_url %>": "http://127.0.0.1:9428",
                "<%= $config_file %>": "/tmp/hubitat-logs.json",
                "<%= $timezone %>": "America/New_York",
            },
        )
        raw = json.dumps({
            "name": "Hubitat Package Manager",
            "msg": "<span style='color:red'>Error</span> checking updates",
            "type": "app",
            "id": 133,
            "level": "error",
            "time": "2026-12-27 14:23:45.123",
        })
        ev = mod.transform_log_event("hub_a", raw, tz_name="America/New_York")
        self.assertIsNotNone(ev)
        self.assertEqual(ev["_msg"], "Error checking updates")
        self.assertEqual(ev["_time"], "2026-12-27T19:23:45.123Z")
        self.assertEqual(ev["source"], "hubitat")
        self.assertEqual(ev["hub"], "hub_a")
        self.assertEqual(ev["type"], "app")
        self.assertEqual(ev["level"], "error")
        self.assertEqual(ev["entity_id"], "133")
        self.assertIsNone(mod.transform_log_event("hub_a", "not-json"))

        # Round-trip masked RFC 6455 frame encoding + decoding
        payload = b"hello hubitat"
        encoded = mod.encode_ws_frame(0x1, payload)
        class FakeSock:
            def __init__(self, data):
                self._bio = io.BytesIO(data)
            def recv(self, n):
                return self._bio.read(n)
        fin, opcode, decoded = mod.read_ws_frame(FakeSock(encoded))
        self.assertTrue(fin)
        self.assertEqual(opcode, 0x1)
        self.assertEqual(decoded, payload)

        # 16-bit extended length frame
        big = b"x" * 300
        fin2, op2, dec2 = mod.read_ws_frame(FakeSock(mod.encode_ws_frame(0x1, big)))
        self.assertTrue(fin2)
        self.assertEqual(op2, 0x1)
        self.assertEqual(dec2, big)

        # Idle timeout on initial byte raises socket.timeout; mid-frame timeout raises ConnectionError
        import socket as _socket

        class IdleTimeoutSock:
            def recv(self, n):
                raise _socket.timeout("timed out")

        with self.assertRaises(_socket.timeout):
            mod.read_ws_frame(IdleTimeoutSock())

        class MidFrameTimeoutSock:
            def __init__(self):
                self._sent = False

            def recv(self, n):
                if not self._sent:
                    self._sent = True
                    return b"\x81\x05"  # header for 5-byte text frame, payload never arrives
                raise _socket.timeout("timed out")

        with self.assertRaises(ConnectionError):
            mod.read_ws_frame(MidFrameTimeoutSock())

    def test_syslog_relay_dropbear_and_asuswrt_normalization(self):
        mod = load_epp_module(
            "syslog-relay.py.epp",
            replacements={
                "<%= $listen_addr %>": "0.0.0.0",
                "<%= $listen_port %>": "1514",
                "<%= $forward_addr %>": "127.0.0.1",
                "<%= $forward_port %>": "15140",
            },
        )
        # Dropbear authorized_keys option warnings are dropped (with or without hostname/pid)
        self.assertIsNone(mod.process_syslog_packet(
            b"<36>Dec 31 08:15:25 RT-BE92U dropbear[1234]: Restrict option set"
        ))
        self.assertIsNone(mod.process_syslog_packet(
            b"<36>Dec 31 08:15:25 dropbear[1234]: Port forwarding disabled."
        ))
        self.assertIsNone(mod.process_syslog_packet(
            b"<36>Dec 31 08:15:25 RT-BE92U dropbear: Agent forwarding disabled."
        ))
        # Genuine Dropbear auth logs pass through unchanged
        auth_pkt = b"<37>Dec 31 08:15:25 RT-BE92U dropbear[1234]: Pubkey auth succeeded for 'admin'"
        self.assertEqual(mod.process_syslog_packet(auth_pkt), auth_pkt)

        # AsusWRT <0> routine daemons are normalized to <14> (user.info)
        wd_pkt = b"<0>Dec 31 10:29:38 RT-BE92U WATCHDOG: [FAUPGRADE] check once"
        self.assertEqual(
            mod.process_syslog_packet(wd_pkt),
            b"<14>Dec 31 10:29:38 RT-BE92U WATCHDOG: [FAUPGRADE] check once",
        )
        # AsusWRT <0> acsd aborts are normalized to <12> (user.warning), even without hostname
        acsd_pkt = b"<0>Dec 31 13:06:56 acsd: acsd_main_loop(1370): sync_id: 38606, status:4"
        self.assertEqual(
            mod.process_syslog_packet(acsd_pkt),
            b"<12>Dec 31 13:06:56 acsd: acsd_main_loop(1370): sync_id: 38606, status:4",
        )
        # Real kernel <0> emergency is preserved untouched
        kern_emerg = b"<0>Dec 31 13:06:56 RT-BE92U kernel: Kernel panic - not syncing"
        self.assertEqual(mod.process_syslog_packet(kern_emerg), kern_emerg)


class TestHubitatExportStatusCheck(unittest.TestCase):
    """Tests for update-check.py.epp Hubitat export freshness reporting."""

    def test_update_check_hubitat_export_status(self):
        upd = load_epp_module("update-check.py.epp")
        with tempfile.TemporaryDirectory() as tmp:
            status_f = pathlib.Path(tmp) / "status.json"
            base_cfg = {
                "hubitat_export_enabled": True,
                "hubitat_export_status_file": str(status_f),
                "hubitat_export_max_age_hours": 36,
            }
            # Missing status file on brand-new host -> silent
            self.assertEqual(upd.check_hubitat_export(base_cfg), [])

            # Recent success -> healthy
            status_f.write_text(json.dumps({"last_ok": True, "last_success_ts": time.time() - 3600}), encoding="utf-8")
            self.assertEqual(upd.check_hubitat_export(base_cfg), [])

            # Failed export -> alert
            status_f.write_text(json.dumps({"last_ok": False, "last_error": "hub_a: HTTP 401"}), encoding="utf-8")
            msgs = upd.check_hubitat_export(base_cfg)
            self.assertEqual(len(msgs), 1)
            self.assertIn("HTTP 401", msgs[0])

            # Stale export -> alert
            status_f.write_text(json.dumps({"last_ok": True, "last_success_ts": time.time() - 48 * 3600}), encoding="utf-8")
            stale_msgs = upd.check_hubitat_export(base_cfg)
            self.assertEqual(len(stale_msgs), 1)
            self.assertIn("stale", stale_msgs[0])

            # Disabled -> silent
            base_cfg["hubitat_export_enabled"] = False
            self.assertEqual(upd.check_hubitat_export(base_cfg), [])


class TestNextcloudProvisioner(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mod = load_epp_module(
            "nextcloud-provision.py.epp",
            replacements={"<%= $config_file %>": "/tmp/nc-prov.json"},
        )

    def test_build_occ_commands_and_idempotent_stamp(self):
        cfg = {
            "container_name": "nextcloud",
            "port": 8080,
            "local_fqdn": "cloud.lan.example.com",
            "local_scheme": "https",
            "trusted_domains": ["cloud.lan.example.com", "127.0.0.1", "192.0.2.2"],
            "trusted_proxies": ["127.0.0.1", "::1", "172.16.0.0/12"],
            "default_phone_region": "CA",
            "maintenance_window_utc": 1,
            "chunk_upload_bytes": 52428800,
            "enable_totp_app": True,
            "smtp_ready": True,
            "smtp_host": "smtp.gmail.com",
            "smtp_port": 587,
            "smtp_use_ssl": False,
            "smtp_user": "user@example.com",
            "smtp_password": "app-password",
            "mail_from_address": "homelab",
            "mail_domain": "example.com",
        }
        cmds = self.mod.build_occ_commands(cfg)
        self.assertIn(["background:cron"], cmds)
        self.assertIn(["config:system:set", "default_phone_region", "--value", "CA"], cmds)
        self.assertIn(["config:system:set", "auth.bruteforce.protection.enabled", "--type=boolean", "--value", "true"], cmds)
        self.assertIn(["config:app:set", "files", "max_chunk_size", "--value", "52428800"], cmds)
        self.assertIn(["config:system:set", "overwrite.cli.url", "--value", "https://cloud.lan.example.com"], cmds)
        self.assertIn(["config:system:set", "overwriteprotocol", "--value", "https"], cmds)
        self.assertIn(["config:system:set", "trusted_domains", "0", "--value", "cloud.lan.example.com"], cmds)
        self.assertIn(["config:system:set", "trusted_proxies", "2", "--value", "172.16.0.0/12"], cmds)
        self.assertIn(["config:system:set", "mail_smtphost", "--value", "smtp.gmail.com"], cmds)
        self.assertIn(["config:system:set", "mail_from_address", "--value", "homelab"], cmds)
        self.assertIn(["config:system:set", "mail_domain", "--value", "example.com"], cmds)

        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            cfg_file = tmp_path / "provision.json"
            stamp_file = tmp_path / ".provision.sha256"
            cfg_file.write_text(json.dumps(cfg), encoding="utf-8")

            ok_proc = types.SimpleNamespace(returncode=0, stdout="", stderr="")
            with (
                mock.patch.object(self.mod, "CONFIG_PATH", cfg_file),
                mock.patch.object(self.mod, "STAMP_PATH", stamp_file),
                mock.patch.object(self.mod, "fetch_status", return_value={"installed": True, "maintenance": False}),
                mock.patch.object(self.mod, "run_occ", return_value=ok_proc) as mock_occ,
            ):
                # Before applying, --check returns 1 (needs reconcile)
                with mock.patch.object(sys, "argv", ["nextcloud-provision", "--check"]):
                    self.assertEqual(self.mod.main(), 1)
                # Apply reconciles settings and writes stamp
                with mock.patch.object(sys, "argv", ["nextcloud-provision"]):
                    self.assertEqual(self.mod.main(), 0)
                self.assertTrue(stamp_file.exists())
                self.assertGreaterEqual(mock_occ.call_count, len(cmds))
                # After applying, --check returns 0 (idempotent)
                with mock.patch.object(sys, "argv", ["nextcloud-provision", "--check"]):
                    self.assertEqual(self.mod.main(), 0)


class TestHubitatDiagnostics(unittest.TestCase):
    def setUp(self):
        self.mod = load_epp_module(
            "hubitat-diagnostics.py.epp",
            replacements={"<%= $config_file %>": "/tmp/hubitat-diagnostics.json"},
        )

    def test_summarize_metrics_and_alert_payload(self):
        import datetime

        raw = [
            {"check_id": "static.ok", "category": "static", "title": "OK check", "status": "PASS", "summary": "all good"},
            {"check_id": "static.ignored", "category": "static", "title": "Known issue", "status": "FAIL", "summary": "deferred"},
            {"check_id": "live.rule_553", "category": "behavioral", "title": "Rule #553", "status": "FAIL", "summary": "cable stayed OFF", "details": ["sample detail"]},
            {"check_id": "live.rule_100", "category": "behavioral", "title": "Rule #100", "status": "WARN", "summary": "transient error"},
            {"check_id": "live.rule_200", "category": "behavioral", "title": "Rule #200", "status": "NO_EVENTS", "summary": "no triggers"},
        ]
        summary = self.mod.summarize_results(raw, {"static.ignored"})
        self.assertEqual(summary["counts"], {"pass": 1, "warn": 1, "fail": 1, "error": 0, "no_events": 1, "ignored": 1})
        self.assertEqual(len(summary["failing"]), 1)
        self.assertEqual(summary["failing"][0]["check_id"], "live.rule_553")

        report = {
            "timestamp": 1735560000.0,
            "duration_seconds": 4.25,
            "runner_ok": True,
            "pull_ok": True,
            "error": None,
            "disabled_devices": [{"device_id": "379", "device_human_label": "Thermostat serre"}],
            **summary,
        }
        prom = self.mod.render_prometheus_metrics(report)
        self.assertIn("homelab_hubitat_diag_runner_ok 1", prom)
        self.assertIn("homelab_hubitat_diag_failing_checks 1", prom)
        self.assertIn('homelab_hubitat_diag_checks_total{status="ignored"} 1', prom)
        self.assertIn('homelab_hubitat_diag_check_status{check_id="live.rule_553",category="behavioral"} 2', prom)
        self.assertIn('homelab_hubitat_diag_check_status{check_id="static.ignored",category="static"} -2', prom)
        self.assertIn('homelab_hubitat_device_disabled{device_id="379",device_human_label="Thermostat serre"} 1', prom)

        now = datetime.datetime(2026, 12, 30, 12, 0, 0, tzinfo=datetime.timezone.utc)
        cfg = {"alert_severity": "warning", "max_age_hours": 12}
        firing = self.mod.build_alertmanager_payload(report, cfg, now_dt=now)
        self.assertEqual(firing[0]["labels"]["alertname"], "HomelabHubitatDiagnosticsIssue")
        self.assertIn("Rule #553", firing[0]["annotations"]["description"])
        self.assertNotEqual(firing[0]["startsAt"], firing[0]["endsAt"])

        clean_report = {**report, "failing": []}
        resolved = self.mod.build_alertmanager_payload(clean_report, cfg, now_dt=now)
        self.assertEqual(resolved[0]["startsAt"], resolved[0]["endsAt"])

    def test_smoke_test_hubitat_diagnostics_check(self):
        smoke_mod = load_epp_module("smoke-test.py.epp", replacements={"<%= $config_file %>": "/tmp/smoke.json"})
        with tempfile.TemporaryDirectory() as tmp:
            status_file = pathlib.Path(tmp) / "latest.json"
            cfg = {
                "hubitat_diagnostics": {
                    "active": True,
                    "status_file": str(status_file),
                    "max_age_hours": 12,
                }
            }
            # Missing report -> WARN (first run pending)
            r0 = smoke_mod.SmokeRunner(use_color=False, json_mode=True, skip_external=True)
            smoke_mod.check_hubitat_diagnostics(r0, cfg)
            self.assertEqual(r0.counts["WARN"], 1)
            self.assertEqual(r0.counts["FAIL"], 0)

            # Fresh passing report -> 2 PASS
            status_file.write_text(
                json.dumps({
                    "timestamp": time.time() - 600,
                    "runner_ok": True,
                    "failing": [],
                    "counts": {"pass": 10, "warn": 0, "fail": 0, "error": 0},
                }),
                encoding="utf-8",
            )
            r1 = smoke_mod.SmokeRunner(use_color=False, json_mode=True, skip_external=True)
            smoke_mod.check_hubitat_diagnostics(r1, cfg)
            self.assertEqual(r1.counts["PASS"], 2)
            self.assertEqual(r1.counts["FAIL"], 0)

            # Stale + failing report -> 2 FAIL
            status_file.write_text(
                json.dumps({
                    "timestamp": time.time() - 20 * 3600,
                    "runner_ok": True,
                    "failing": [{"check_id": "live.rule_553", "title": "Rule #553"}],
                    "counts": {"pass": 9, "warn": 0, "fail": 1, "error": 0},
                }),
                encoding="utf-8",
            )
            r2 = smoke_mod.SmokeRunner(use_color=False, json_mode=True, skip_external=True)
            smoke_mod.check_hubitat_diagnostics(r2, cfg)
            self.assertEqual(r2.counts["FAIL"], 2)


class TestReolinkStats(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mod = load_epp_module(
            "reolink-stats.py.epp",
            {
                "config_file": "/etc/homelab/reolink.json",
                "textfile_path": "/var/lib/prometheus/node-exporter/reolink.prom",
            },
        )

    def test_parse_home_hub_multi_channel_and_storage(self):
        dev_info = {"model": "Home Hub", "firmVer": "v3.3.0", "hardVer": "HW1", "channelNum": 2}
        hdd_list = [
            {"number": 0, "storageType": "SD", "capacity": 1000, "size": 250, "format": 1, "mount": 1},
            {"number": 1, "storageType": "HDD", "capacity": 2000, "size": 2000, "format": 0, "mount": 1},
        ]
        channels = [
            {"channel": 0, "name": "Doorbell", "online": 1, "typeInfo": "Doorbell"},
            {"channel": 1, "name": "TrackMix", "online": 0, "typeInfo": "TrackMix"},
        ]
        res = self.mod.parse_responses("home_hub", dev_info, hdd_list, channels)
        self.assertTrue(res["ok"])
        self.assertEqual(len(res["storage"]), 2)
        self.assertEqual(res["storage"][0]["ok"], 1)
        self.assertAlmostEqual(res["storage"][0]["used_ratio"], 0.75, places=4)
        self.assertEqual(res["storage"][1]["ok"], 0)
        self.assertEqual(res["channels"][0]["online"], 1)
        self.assertEqual(res["channels"][1]["online"], 0)

        prom = self.mod.render_prometheus_metrics([res])
        self.assertIn('homelab_reolink_scrape_ok{target="home_hub"} 1', prom)
        self.assertIn('homelab_reolink_hdd_status{target="home_hub",hdd="0",name="SD"} 1', prom)
        self.assertIn('homelab_reolink_hdd_status{target="home_hub",hdd="1",name="HDD"} 0', prom)
        self.assertIn('homelab_reolink_channel_online{target="home_hub",channel="0",name="Doorbell"} 1', prom)
        self.assertIn('homelab_reolink_channel_online{target="home_hub",channel="1",name="TrackMix"} 0', prom)

    def test_parse_standalone_camera_without_channelstatus(self):
        dev_info = {"model": "RLC-811A", "name": "Driveway", "firmVer": "v3.1.0", "hardVer": "IPC_523"}
        res = self.mod.parse_responses("driveway", dev_info, [], [])
        self.assertEqual(len(res["channels"]), 1)
        self.assertEqual(res["channels"][0]["channel"], "0")
        self.assertEqual(res["channels"][0]["name"], "Driveway")
        self.assertEqual(res["channels"][0]["online"], 1)

    def test_parse_batch_responses_reports_nonzero_code_errors(self):
        responses = [
            {"cmd": "GetDevInfo", "code": 0, "value": {"DevInfo": {"model": "Home Hub"}}},
            {"cmd": "GetHddInfo", "code": 1, "error": {"detail": "device busy", "rspCode": -27}},
            {"cmd": "GetChannelstatus", "code": 0, "value": {"status": [{"channel": 0, "name": "Doorbell", "online": 1}]}},
        ]
        dev_info, hdd_list, channels, errors = self.mod.parse_batch_responses(responses)
        self.assertEqual(dev_info["model"], "Home Hub")
        self.assertEqual(hdd_list, [])
        self.assertEqual(len(channels), 1)
        self.assertEqual(len(errors), 1)
        self.assertIn("GetHddInfo failed (code=1): device busy", errors[0])

    def test_poll_instance_retries_on_batch_error(self):
        inst = {"host": "192.0.2.10", "username": "admin", "password": "pw", "timeout": 5}
        bad = [{"cmd": "GetDevInfo", "code": 1, "error": {"detail": "busy"}}]
        good = [
            {"cmd": "GetDevInfo", "code": 0, "value": {"DevInfo": {"model": "Home Hub", "channelNum": 1}}},
            {"cmd": "GetHddInfo", "code": 0, "value": {"HddInfo": []}},
            {"cmd": "GetChannelstatus", "code": 0, "value": {"status": [{"channel": 0, "name": "Doorbell", "online": 1}]}},
        ]
        buf = io.StringIO()
        with (
            mock.patch.object(self.mod, "login", side_effect=["tok1", "tok2"]),
            mock.patch.object(self.mod, "api_post", side_effect=[bad, good]),
            mock.patch.object(self.mod, "logout"),
            mock.patch.object(self.mod.time, "sleep"),
            contextlib.redirect_stderr(buf),
        ):
            res = self.mod.poll_instance("home_hub", inst, max_attempts=2, retry_delay=0)
        self.assertTrue(res["ok"])
        self.assertEqual(len(res["channels"]), 1)
        self.assertIn("attempt=1/2", buf.getvalue())


class TestLogAnomalyStats(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mod = load_epp_module(
            "log-stats.py.epp",
            replacements={
                "<%= $emitter_floor %>": "300",
                "<%= $signature_min_hits %>": "3",
            },
        )

    def test_bucket_source_target(self):
        self.assertEqual(
            self.mod.bucket_source_target({"source": "hubitat", "hub": "maxime"}),
            ("hubitat", "maxime"),
        )
        self.assertEqual(
            self.mod.bucket_source_target({"source": "docker", "container": "scrypted"}),
            ("docker", "scrypted"),
        )
        self.assertEqual(
            self.mod.bucket_source_target({"source": "router", "app_name": "acsd"}),
            ("router", "router"),
        )
        self.assertEqual(
            self.mod.bucket_source_target({"_SYSTEMD_UNIT": "bluetooth.service"}),
            ("journald", "bluetooth.service"),
        )
        self.assertEqual(
            self.mod.bucket_source_target({"_SYSTEMD_UNIT": "session-307.scope"}),
            ("journald", "session.scope"),
        )
        self.assertEqual(self.mod.bucket_source_target({}), ("host", "kernel"))

    def test_normalize_message_strips_volatile_tokens(self):
        a = self.mod.normalize_message(
            "2027-01-01 23:15:43.039-05:00 ERROR [ef_ble - 10:91:**:**:**] "
            "Failed to connect to 192.168.6.50 id 0x1a2b uuid 33eea86d-86ea-4ffd-9232-8dc9cef3a698 after 4 attempts"
        )
        b = self.mod.normalize_message(
            "2027-01-02 04:00:01.100Z ERROR [ef_ble - 10:91:**:**:**] "
            "Failed to connect to 192.168.6.99 id 0xffff uuid 0d2a33f1-6bb2-4852-a17b-e0f37271cd83 after 7 attempts"
        )
        self.assertEqual(a, b)
        self.assertIn("<ts>", a)
        self.assertIn("<mac>", a)
        self.assertIn("<ip>", a)
        self.assertIn("<hex>", a)
        self.assertIn("<uuid>", a)
        self.assertIn("<n>", a)

    def test_find_new_error_signatures(self):
        baseline = [
            {
                "source": "docker",
                "container": "homeassistant",
                "_msg": "2027-01-01 10:00:00 ERROR known failure 1",
                "hits": "10",
            },
        ]
        recent = [
            {
                "source": "docker",
                "container": "homeassistant",
                "_msg": "2027-01-01 23:00:00 ERROR known failure 99",
                "hits": "5",
            },
            {
                "source": "docker",
                "container": "scrypted",
                "_msg": "listen loop connection failed status 502",
                "hits": "4",
            },
            {
                "source": "hubitat",
                "hub": "maxime",
                "app_name": "Frigo",
                "_msg": "one-off transient timeout",
                "hits": "2",
            },
        ]
        sig_counts, sig_hits, samples = self.mod.find_new_error_signatures(
            recent, baseline, min_hits=3
        )
        self.assertEqual(sig_counts, {("docker", "scrypted"): 1})
        self.assertEqual(sig_hits, {("docker", "scrypted"): 4})
        self.assertEqual(len(samples), 1)
        self.assertEqual(samples[0]["target"], "scrypted")

    def test_render_prometheus_metrics_escapes_labels(self):
        prom = self.mod.render_prometheus_metrics(
            ok=True,
            timestamp=1700000000.5,
            total_lines={("hubitat", "maxime"): 12359},
            error_lines={("docker", "scrypted"): 359},
            warn_lines={("router", "router"): 8},
            hubitat_emitters=[
                {
                    "hub": "maxime",
                    "entity_id": "613",
                    "app_name": 'Anker "F3800" Plus',
                    "hits": "3414",
                }
            ],
            new_sig_counts={("docker", "scrypted"): 1},
            new_sig_hits={("docker", "scrypted"): 359},
        )
        self.assertIn("homelab_log_stats_scrape_ok 1", prom)
        self.assertIn('homelab_log_lines_1h{source="hubitat",target="maxime"} 12359', prom)
        self.assertIn('homelab_log_errors_1h{source="docker",target="scrypted"} 359', prom)
        self.assertIn('homelab_log_warns_1h{source="router",target="router"} 8', prom)
        self.assertIn(
            'homelab_hubitat_emitter_lines_1h{app_name="Anker \\"F3800\\" Plus",entity_id="613",hub="maxime"} 3414',
            prom,
        )
        self.assertIn('homelab_log_new_error_signatures_1h{source="docker",target="scrypted"} 1', prom)
        self.assertIn('homelab_log_new_error_hits_1h{source="docker",target="scrypted"} 359', prom)

    def test_parse_ufw_blocks_filters_multicast_noise(self):
        rows = [
            {"_msg": "[UFW BLOCK] IN=enp2s0 SRC=fe80::1 DST=ff02::c PROTO=UDP DPT=1900"},
            {"_msg": "[UFW BLOCK] IN=enp2s0 SRC=192.168.6.5 DST=224.0.0.251 PROTO=UDP DPT=5353"},
            {"_msg": "[UFW BLOCK] IN=enp2s0 SRC=203.0.113.10 DST=192.168.6.2 PROTO=TCP DPT=22"},
            {"_msg": "[UFW BLOCK] IN=enp2s0 SRC=203.0.113.10 DST=192.168.6.2 PROTO=TCP DPT=443"},
            {"_msg": "[UFW BLOCK] IN=enp2s0 SRC=198.51.100.7 DST=192.168.6.2 PROTO=TCP DPT=8080"},
        ]
        total, distinct_srcs = self.mod.parse_ufw_blocks(rows)
        self.assertEqual(total, 3)
        self.assertEqual(distinct_srcs, 2)

    def test_count_caddy_auth_errors(self):
        rows = [
            {"_msg": '{"msg":"handled request","status":401}'},
            {"_msg": '{"msg":"handled request","status": 403}'},
            {"_msg": '{"msg":"handled request","status":200}'},
            {"status": 429, "_msg": "rate limited"},
        ]
        self.assertEqual(self.mod.count_caddy_auth_errors(rows), 3)

    def test_render_prometheus_metrics_includes_security_counters(self):
        prom = self.mod.render_prometheus_metrics(
            ok=True,
            timestamp=1700000000.0,
            total_lines={},
            error_lines={},
            warn_lines={},
            hubitat_emitters=[],
            new_sig_counts={},
            new_sig_hits={},
            auth_failures={"ssh": 12, "router": 0},
            ufw_blocks=42,
            ufw_distinct_srcs=5,
            caddy_auth_errors=31,
        )
        self.assertIn('homelab_auth_failures_1h{service="router"} 0', prom)
        self.assertIn('homelab_auth_failures_1h{service="ssh"} 12', prom)
        self.assertIn("homelab_ufw_blocks_1h 42", prom)
        self.assertIn("homelab_ufw_block_distinct_srcs_1h 5", prom)
        self.assertIn("homelab_caddy_auth_errors_1h 31", prom)


if __name__ == "__main__":
    unittest.main()
