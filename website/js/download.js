// Download page. Links are built from RELEASES (js/releases.js) and always
// work. Sizes and dates come from GitHub's public API (no login): one request
// returns every release, and the answer is kept in the browser, so most
// visits make no request at all. If the API can't be reached, the buttons
// still work; only the sizes and dates are missing.
(function () {
  const FILES = [
    {
      abi: "arm64-v8a",
      title: "Most phones",
      cpu: "64-bit ARM",
      note: "Fits almost every Android phone from the last several years. Not sure? Take this one.",
    },
    {
      abi: "armeabi-v7a",
      title: "Older phones",
      cpu: "32-bit ARM",
      note: 'Try this one if the first says "App not installed".',
    },
    {
      abi: "x86_64",
      title: "Emulators and PCs",
      cpu: "64-bit x86",
      note: "For Chromebooks, Android emulators and Android on a PC.",
    },
    {
      abi: "universal",
      title: "Any device",
      cpu: "All of the above",
      note: "Works on every device, but it's about three times larger.",
    },
  ];
  const CACHE_KEY = "backbench-releases-v1";
  const RECHECK_MS = 6 * 60 * 60 * 1000; // look for releases missing from RELEASES

  const $ = (id) => document.getElementById(id);
  const esc = (s) =>
    String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);

  const fileName = (v, abi) => `backbench-${v}-${abi}.apk`;
  const fileUrl = (v, abi) => `https://github.com/${REPO}/releases/download/v${v}/${fileName(v, abi)}`;
  const notesUrl = (v) => `https://github.com/${REPO}/releases/tag/v${v}`;
  const mb = (bytes) => `${(bytes / 1048576).toFixed(1)} MB`; // as GitHub shows it
  const date = (iso) =>
    new Date(iso + "T00:00:00Z").toLocaleDateString("en-GB", {
      day: "numeric",
      month: "short",
      year: "numeric",
      timeZone: "UTC",
    });

  const isVersion = (v) => /^\d+\.\d+\.\d+$/.test(v);
  const newer = (a, b) => {
    const x = a.split(".").map(Number), y = b.split(".").map(Number);
    for (let i = 0; i < 3; i++) if (x[i] !== y[i]) return x[i] > y[i];
    return false;
  };

  function readCache() {
    try {
      const c = JSON.parse(localStorage.getItem(CACHE_KEY));
      if (c && typeof c.checked === "number" && c.info && typeof c.info === "object") return c;
    } catch (_) {}
    return { checked: 0, info: {} };
  }
  function writeCache(c) {
    try { localStorage.setItem(CACHE_KEY, JSON.stringify(c)); } catch (_) {}
  }

  // { "1.1.0": { date: "2026-12-10", sizes: { "arm64-v8a": 25652382, ... } } }
  async function fetchInfo() {
    const res = await fetch(`https://api.github.com/repos/${REPO}/releases?per_page=100`, {
      headers: { Accept: "application/vnd.github+json" },
    });
    if (!res.ok) throw new Error(`GitHub answered ${res.status}`);
    const info = {};
    for (const r of await res.json()) {
      const m = /^v(\d+\.\d+\.\d+)$/.exec(r.tag_name || "");
      if (!m || r.draft || r.prerelease) continue;
      const v = m[1], sizes = {};
      for (const a of r.assets || []) {
        for (const f of FILES) if (a.name === fileName(v, f.abi)) sizes[f.abi] = a.size;
      }
      info[v] = { date: (r.published_at || "").slice(0, 10), sizes };
    }
    return info;
  }

  // Versions to show: RELEASES plus anything newer GitHub knows about
  // (in case a release was published but not added to RELEASES yet).
  function versions(info) {
    const list = RELEASES.filter(isVersion);
    for (const v of Object.keys(info)) {
      if (!list.includes(v) && (list.length === 0 || newer(v, list[0]))) list.push(v);
    }
    return list.sort((a, b) => (newer(a, b) ? -1 : newer(b, a) ? 1 : 0));
  }

  // Which files a version has: what GitHub listed, or all four if unknown.
  function filesOf(v, info) {
    const i = info[v];
    if (!i || Object.keys(i.sizes).length === 0) return FILES;
    return FILES.filter((f) => f.abi in i.sizes);
  }

  const android = /Android/i.test(navigator.userAgent);
  const apple =
    /iPhone|iPad|iPod/i.test(navigator.userAgent) ||
    (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1);

  function render(info) {
    const list = versions(info);
    if (list.length === 0) return;
    const latest = list[0], li = info[latest];

    $("latest-version").textContent = latest;
    $("latest-date").textContent = li && li.date ? `Released ${date(li.date)}` : "";
    $("notes-link").href = notesUrl(latest);

    $("apk-list").innerHTML = filesOf(latest, info)
      .map((f, i) => {
        const size = li && li.sizes[f.abi] ? mb(li.sizes[f.abi]) : "";
        const rec = i === 0 ? `<span class="rec">${android ? "Recommended for your phone" : "Recommended"}</span>` : "";
        return `<div class="apk${i === 0 ? " pick" : ""}">
          <h3>${esc(f.title)}${rec}</h3>
          <div class="meta">${esc(f.cpu)}${size ? " · " + size : ""}</div>
          <div class="muted small">${esc(f.note)}</div>
          <a class="btn${i === 0 ? "" : " ghost"}" href="${fileUrl(latest, f.abi)}" download>
            <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 4v11M7 10l5 5 5-5M5 20h14"/></svg>
            Download<span class="visually-hidden"> ${esc(f.title)}</span>
          </a>
          <div class="file">${esc(fileName(latest, f.abi))}</div>
        </div>`;
      })
      .join("");

    const older = list.slice(1);
    $("older-empty").hidden = older.length > 0;
    $("older").innerHTML = older
      .map((v) => {
        const vi = info[v];
        return `<details>
          <summary>Version ${esc(v)}${vi && vi.date ? ` <span class="muted">${date(vi.date)}</span>` : ""}</summary>
          <ul>
            ${filesOf(v, info)
              .map(
                (f) => `<li><span>${esc(f.title)} <span class="muted small">(${esc(f.cpu)})</span></span>
                  <span><a href="${fileUrl(v, f.abi)}" download>${esc(fileName(v, f.abi))}</a>${
                    vi && vi.sizes[f.abi] ? ` <span class="muted small">${mb(vi.sizes[f.abi])}</span>` : ""
                  }</span></li>`,
              )
              .join("")}
            <li><a href="${notesUrl(v)}">What was in ${esc(v)}</a></li>
          </ul>
        </details>`;
      })
      .join("");
  }

  async function main() {
    if (apple) $("apple-note").classList.add("show");
    else if (!android) $("desktop-note").classList.add("show");

    const cache = readCache();
    render(cache.info);

    const missing = RELEASES.some((v) => !(v in cache.info));
    if (!missing && Date.now() - cache.checked < RECHECK_MS) return;
    try {
      const info = await fetchInfo();
      writeCache({ checked: Date.now(), info });
      render(info);
    } catch (_) {
      // Rate limit or no connection: the download links already work.
    }
  }

  main();
})();
