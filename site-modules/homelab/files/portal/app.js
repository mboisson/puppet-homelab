(function () {
  "use strict";

  const rootEl = document.documentElement;
  const searchInput = document.getElementById("search-input");
  const refreshBtn = document.getElementById("refresh-btn");
  const themeBtn = document.getElementById("theme-btn");
  const sectionsRoot = document.getElementById("sections-root");
  const vmStatusEl = document.getElementById("vm-status");
  const clockEl = document.getElementById("clock");
  const alertsBanner = document.getElementById("alerts-banner");
  const alertsTitle = document.getElementById("alerts-banner-title");
  const alertsList = document.getElementById("alerts-banner-list");
  const alertsLink = document.getElementById("alerts-banner-link");

  let portalConfig = null;
  let isRemoteMode = false;
  let refreshTimer = null;

  function initTheme() {
    const saved = localStorage.getItem("homelab_portal_theme");
    if (saved === "light" || saved === "dark") {
      rootEl.dataset.theme = saved;
    } else if (window.matchMedia && window.matchMedia("(prefers-color-scheme: light)").matches) {
      rootEl.dataset.theme = "light";
    } else {
      rootEl.dataset.theme = "dark";
    }
    updateThemeLabel();
  }

  function updateThemeLabel() {
    themeBtn.textContent = rootEl.dataset.theme === "dark" ? "Light" : "Dark";
  }

  themeBtn.addEventListener("click", function () {
    rootEl.dataset.theme = rootEl.dataset.theme === "dark" ? "light" : "dark";
    localStorage.setItem("homelab_portal_theme", rootEl.dataset.theme);
    updateThemeLabel();
  });

  function updateClock() {
    const now = new Date();
    clockEl.textContent = now.toLocaleString(undefined, {
      weekday: "short",
      month: "short",
      day: "numeric",
      hour: "2-digit",
      minute: "2-digit",
    });
  }

  function hostDisplay(url) {
    try {
      const parsed = new URL(url);
      return parsed.host + (parsed.pathname && parsed.pathname !== "/" ? parsed.pathname : "");
    } catch (_err) {
      return url;
    }
  }

  function renderSections(sections) {
    sectionsRoot.innerHTML = "";
    sections.forEach(function (section) {
      const visibleItems = (section.items || []).filter(function (item) {
        return !isRemoteMode || Boolean(item.remote_url);
      });
      if (visibleItems.length === 0) {
        return;
      }

      const block = document.createElement("section");
      block.className = "section-block";

      const heading = document.createElement("h2");
      heading.className = "section-title";
      heading.textContent = section.title || "Services";
      block.appendChild(heading);

      const grid = document.createElement("div");
      grid.className = "cards-grid";

      visibleItems.forEach(function (item) {
        const targetUrl = isRemoteMode ? item.remote_url : item.url;
        const card = document.createElement("a");
        card.className = "service-card";
        card.href = targetUrl;
        card.target = "_blank";
        card.rel = "noopener noreferrer";
        card.dataset.search = [item.name, item.description, targetUrl].join(" ").toLowerCase();
        if (item.probe) {
          card.dataset.probe = item.probe;
        }

        const head = document.createElement("div");
        head.className = "card-head";

        const titleRow = document.createElement("div");
        titleRow.className = "card-title-row";

        const badge = document.createElement("span");
        badge.className = "badge-icon";
        badge.textContent = (item.badge || item.name.slice(0, 2)).toUpperCase();

        const name = document.createElement("span");
        name.className = "card-name";
        name.textContent = item.name;

        titleRow.appendChild(badge);
        titleRow.appendChild(name);
        head.appendChild(titleRow);

        if (item.probe) {
          const pill = document.createElement("span");
          pill.className = "status-pill";
          const dot = document.createElement("span");
          dot.className = "dot";
          const txt = document.createElement("span");
          txt.className = "probe-text";
          txt.textContent = "";
          pill.appendChild(dot);
          pill.appendChild(txt);
          head.appendChild(pill);
        }

        const desc = document.createElement("p");
        desc.className = "card-desc";
        desc.textContent = item.description || "";

        const host = document.createElement("div");
        host.className = "card-host";
        host.textContent = hostDisplay(targetUrl);

        card.appendChild(head);
        card.appendChild(desc);
        card.appendChild(host);
        grid.appendChild(card);
      });

      block.appendChild(grid);
      sectionsRoot.appendChild(block);
    });
  }

  function applyFilter() {
    const q = searchInput.value.trim().toLowerCase();
    const blocks = sectionsRoot.querySelectorAll(".section-block");
    blocks.forEach(function (block) {
      let visibleCount = 0;
      block.querySelectorAll(".service-card").forEach(function (card) {
        const match = !q || (card.dataset.search || "").includes(q);
        card.classList.toggle("hidden", !match);
        if (match) {
          visibleCount += 1;
        }
      });
      block.classList.toggle("hidden", visibleCount === 0);
    });
  }

  searchInput.addEventListener("input", applyFilter);
  document.addEventListener("keydown", function (ev) {
    if (ev.key === "/" && document.activeElement !== searchInput) {
      ev.preventDefault();
      searchInput.focus();
    } else if (ev.key === "Escape" && document.activeElement === searchInput) {
      searchInput.value = "";
      applyFilter();
      searchInput.blur();
    }
  });

  async function vmQuery(expr) {
    const resp = await fetch("/api/vm/query?query=" + encodeURIComponent(expr), {
      cache: "no-store",
      credentials: "same-origin",
    });
    if (!resp.ok) {
      throw new Error("HTTP " + resp.status);
    }
    const data = await resp.json();
    if (data.status !== "success" || !data.data) {
      return [];
    }
    return data.data.result || [];
  }

  function scalarVal(results) {
    if (!results || results.length === 0 || !results[0].value) {
      return null;
    }
    const v = parseFloat(results[0].value[1]);
    return Number.isFinite(v) ? v : null;
  }

  function formatDuration(seconds) {
    if (seconds == null || seconds < 0) {
      return "--";
    }
    const days = Math.floor(seconds / 86400);
    const hours = Math.floor((seconds % 86400) / 3600);
    const mins = Math.floor((seconds % 3600) / 60);
    if (days > 0) {
      return days + "d " + hours + "h";
    }
    return hours + "h " + mins + "m";
  }

  function setCardState(id, state) {
    const el = document.getElementById(id);
    if (!el) {
      return;
    }
    el.classList.remove("state-warn", "state-bad");
    if (state) {
      el.classList.add(state);
    }
  }

  async function refreshMetrics() {
    try {
      const [
        probes,
        probeDur,
        memPct,
        diskPct,
        load1,
        cpuTemp,
        failedUnits,
        uptimeSec,
        downMbps,
        upMbps,
        ispRtt,
        lanOnline,
        lanKnown,
        nvmeWear,
        backupOk,
        backupAgeHours,
      ] = await Promise.all([
        vmQuery("probe_success"),
        vmQuery("probe_duration_seconds"),
        vmQuery("100 * (1 - (node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes))"),
        vmQuery('100 * (1 - (node_filesystem_avail_bytes{mountpoint="/"} / node_filesystem_size_bytes{mountpoint="/"}))'),
        vmQuery("node_load1"),
        vmQuery("max(node_hwmon_temp_celsius)"),
        vmQuery('sum(node_systemd_unit_state{state="failed"})'),
        vmQuery("time() - node_boot_time_seconds"),
        vmQuery("isp_speedtest_download_bps / 1000000"),
        vmQuery("isp_speedtest_upload_bps / 1000000"),
        vmQuery("isp_speedtest_latency_ms"),
        vmQuery("lan_devices_online_total"),
        vmQuery("lan_devices_known_total"),
        vmQuery("max(homelab_nvme_percentage_used)"),
        vmQuery("min(homelab_backup_ok)"),
        vmQuery("max((time() - homelab_backup_last_success_timestamp) / 3600)"),
      ]);

      // Map blackbox probe status + latency by instance
      const probeMap = {};
      probes.forEach(function (r) {
        const inst = r.metric && r.metric.instance;
        if (inst) {
          probeMap[inst] = { up: parseFloat(r.value[1]) === 1, ms: null };
        }
      });
      probeDur.forEach(function (r) {
        const inst = r.metric && r.metric.instance;
        if (inst && probeMap[inst]) {
          probeMap[inst].ms = parseFloat(r.value[1]) * 1000;
        }
      });

      document.querySelectorAll(".service-card[data-probe]").forEach(function (card) {
        const inst = card.dataset.probe;
        const dot = card.querySelector(".dot");
        const txt = card.querySelector(".probe-text");
        const info = probeMap[inst];
        if (!dot || !txt) {
          return;
        }
        dot.classList.remove("up", "down");
        if (!info) {
          txt.textContent = "";
          return;
        }
        if (info.up) {
          dot.classList.add("up");
          txt.textContent = info.ms != null ? Math.round(info.ms) + " ms" : "UP";
        } else {
          dot.classList.add("down");
          txt.textContent = "DOWN";
        }
      });

      // Host health tile
      const tempVal = scalarVal(cpuTemp);
      const loadVal = scalarVal(load1);
      const failVal = scalarVal(failedUnits);
      const tempStr = tempVal != null ? Math.round(tempVal) + " C" : "--";
      const loadStr = loadVal != null ? "Load " + loadVal.toFixed(2) : "Load --";
      document.getElementById("val-host").textContent = tempStr + " | " + loadStr;
      if (failVal != null && failVal > 0) {
        document.getElementById("sub-host").textContent = Math.round(failVal) + " failed systemd unit(s)";
        setCardState("stat-host", "state-bad");
      } else if (tempVal != null && tempVal >= 80) {
        document.getElementById("sub-host").textContent = "High CPU temperature";
        setCardState("stat-host", "state-warn");
      } else {
        document.getElementById("sub-host").textContent = "All systemd units healthy";
        setCardState("stat-host", null);
      }

      // Memory & NVMe tile
      const mVal = scalarVal(memPct);
      const dVal = scalarVal(diskPct);
      const wearVal = scalarVal(nvmeWear);
      document.getElementById("val-resources").textContent =
        (mVal != null ? Math.round(mVal) + "% RAM" : "--") +
        " | " +
        (dVal != null ? Math.round(dVal) + "% Disk" : "--");
      document.getElementById("sub-resources").textContent =
        wearVal != null ? "Root / | NVMe " + Math.round(wearVal) + "% wear" : "Root filesystem /";
      setCardState(
        "stat-resources",
        (dVal != null && dVal >= 85) || (mVal != null && mVal >= 90) || (wearVal != null && wearVal >= 90)
          ? "state-warn"
          : null
      );

      // ISP Speed tile
      const dn = scalarVal(downMbps);
      const up = scalarVal(upMbps);
      const rtt = scalarVal(ispRtt);
      if (dn != null && up != null) {
        document.getElementById("val-isp").textContent = Math.round(dn) + " / " + Math.round(up) + " Mbps";
        document.getElementById("sub-isp").textContent =
          rtt != null ? "Cloudflare RTT " + rtt.toFixed(1) + " ms" : "Cloudflare speedtest";
      } else {
        document.getElementById("val-isp").textContent = "Pending";
        document.getElementById("sub-isp").textContent = "Awaiting first speedtest";
      }

      // WAN & optional VPN bridge connectivity tile (driven by config.json)
      const telCfg = (portalConfig && portalConfig.telemetry) || {};
      const wanTarget = telCfg.wan_probe_target || "1.1.1.1";
      const wanLabel = telCfg.wan_probe_label || (wanTarget + " WAN");
      const vpnTarget = telCfg.vpn_probe_target || null;
      const vpnLabel = telCfg.vpn_probe_label || "VPN Bridge";
      const wan = probeMap[wanTarget];
      const vpn = vpnTarget ? probeMap[vpnTarget] : null;
      const wanStr = wan ? (wan.up ? Math.round(wan.ms || 0) + " ms" : "DOWN") : "--";
      const labelEl = document.getElementById("label-net");
      if (vpnTarget) {
        if (labelEl) labelEl.textContent = "WAN & Bridge";
        const vpnStr = vpn ? (vpn.up ? "VPN OK" : "VPN DOWN") : "--";
        document.getElementById("val-net").textContent = wanStr + " | " + vpnStr;
        document.getElementById("sub-net").textContent =
          vpn && vpn.up && vpn.ms != null
            ? wanLabel + " | Bridge " + Math.round(vpn.ms) + " ms"
            : wanLabel + " | " + vpnLabel;
        setCardState(
          "stat-net",
          (wan && !wan.up) || (vpn && !vpn.up) ? "state-bad" : null
        );
      } else {
        if (labelEl) labelEl.textContent = "WAN Latency";
        document.getElementById("val-net").textContent = wanStr;
        document.getElementById("sub-net").textContent = wanLabel;
        setCardState("stat-net", wan && !wan.up ? "state-bad" : null);
      }

      // LAN Devices tile
      const lOn = scalarVal(lanOnline);
      const lKn = scalarVal(lanKnown);
      if (lOn != null) {
        document.getElementById("val-lan").textContent = Math.round(lOn) + " online";
        document.getElementById("sub-lan").textContent =
          lKn != null ? Math.round(lKn) + " known MACs recorded" : "ARP scan active";
      } else {
        document.getElementById("val-lan").textContent = "Pending";
        document.getElementById("sub-lan").textContent = "Awaiting first ARP scan";
      }

      // Uptime & backup freshness tile
      const upSec = scalarVal(uptimeSec);
      const bOk = scalarVal(backupOk);
      const bAge = scalarVal(backupAgeHours);
      document.getElementById("val-uptime").textContent = formatDuration(upSec);
      if (bOk != null && bOk < 1) {
        document.getElementById("sub-uptime").textContent = "Backup FAILED (check Alertmanager)";
        setCardState("stat-uptime", "state-bad");
      } else if (bAge != null) {
        document.getElementById("sub-uptime").textContent =
          "Backup OK (" + (bAge < 1 ? "<1h" : Math.round(bAge) + "h") + " ago)";
        setCardState("stat-uptime", bAge > 36 ? "state-warn" : null);
      } else {
        const nowTime = new Date().toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit", second: "2-digit" });
        document.getElementById("sub-uptime").textContent = "Updated " + nowTime;
        setCardState("stat-uptime", null);
      }
      vmStatusEl.textContent = "Live metrics via VictoriaMetrics (refreshes every " + (portalConfig.refresh_seconds || 30) + "s)";
    } catch (_err) {
      vmStatusEl.textContent = "Live metrics unavailable (VictoriaMetrics offline or still starting)";
    }
  }

  async function refreshAlerts() {
    if (!alertsBanner) {
      return;
    }
    try {
      const resp = await fetch("/api/alerts?silenced=false&inhibited=false&active=true", {
        cache: "no-store",
        credentials: "same-origin",
      });
      if (!resp.ok) {
        alertsBanner.classList.add("hidden");
        return;
      }
      const items = await resp.json();
      if (!Array.isArray(items) || items.length === 0) {
        alertsBanner.classList.add("hidden");
        return;
      }
      const hasCritical = items.some(function (a) {
        return a.labels && a.labels.severity === "critical";
      });
      alertsBanner.classList.toggle("severity-warn", !hasCritical);
      alertsTitle.textContent =
        items.length + " Active Alert" + (items.length === 1 ? "" : "s");
      const summaries = items.slice(0, 4).map(function (a) {
        const name = (a.labels && a.labels.alertname) || "Alert";
        const sum = (a.annotations && a.annotations.summary) || "";
        return sum ? name + ": " + sum : name;
      });
      if (items.length > 4) {
        summaries.push("+" + (items.length - 4) + " more");
      }
      alertsList.textContent = summaries.join("  |  ");
      const domain = (portalConfig && portalConfig.local_domain) || "home.arpa";
      const scheme = (portalConfig && portalConfig.local_scheme) || "http";
      const amHost = (portalConfig && portalConfig.alertmanager_host) || "alerts";
      if (isRemoteMode && portalConfig && portalConfig.remote_alertmanager_url) {
        alertsLink.href = portalConfig.remote_alertmanager_url;
      } else {
        alertsLink.href = scheme + "://" + amHost + "." + domain;
      }
      alertsBanner.classList.remove("hidden");
    } catch (_err) {
      alertsBanner.classList.add("hidden");
    }
  }

  refreshBtn.addEventListener("click", function () {
    refreshMetrics();
    refreshAlerts();
  });

  async function boot() {
    initTheme();
    updateClock();
    setInterval(updateClock, 15000);

    try {
      const resp = await fetch("/config.json", { cache: "no-store", credentials: "same-origin" });
      portalConfig = await resp.json();
    } catch (_err) {
      portalConfig = { title: "Homelab", local_domain: "home.arpa", refresh_seconds: 30, sections: [] };
    }

    const currentHost = (window.location.hostname || "").toLowerCase();
    isRemoteMode = Boolean(
      portalConfig.public_host && currentHost === portalConfig.public_host.toLowerCase()
    );

    document.title = portalConfig.title || "Homelab";
    document.getElementById("portal-title").textContent = portalConfig.title || "Homelab";
    document.getElementById("portal-subtitle").textContent = isRemoteMode
      ? "Remote Travel Portal (" + portalConfig.public_host + ")"
      : "Local Network Portal (" + (portalConfig.local_domain || "home.arpa") + ")";

    renderSections(portalConfig.sections || []);
    await Promise.all([refreshMetrics(), refreshAlerts()]);

    const intervalMs = Math.max(10, portalConfig.refresh_seconds || 30) * 1000;
    refreshTimer = setInterval(function () {
      refreshMetrics();
      refreshAlerts();
    }, intervalMs);
  }

  boot();
})();
