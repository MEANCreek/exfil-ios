"use strict";

const TOKEN = location.hash.slice(1);
const $ = (id) => document.getElementById(id);
let status = null;
const open = new Set(); // checklist rows the person expanded
let modalResolve = null;

function el(tag, attrs = {}, ...kids) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (k === "class") e.className = v;
    else if (k.startsWith("on")) e.addEventListener(k.slice(2), v);
    else if (v !== undefined && v !== null && v !== false) e.setAttribute(k, v === true ? "" : v);
  }
  for (const k of kids.flat()) if (k !== null && k !== undefined) e.append(k);
  return e;
}

async function api(path, body) {
  const opts = { headers: { "X-Exfil-Token": TOKEN } };
  if (body !== undefined) {
    opts.method = "POST";
    opts.headers["Content-Type"] = "application/json";
    opts.body = JSON.stringify(body);
  }
  const r = await fetch(path, opts);
  const data = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(data.error || r.statusText);
  return data;
}

function toast(text) {
  const t = $("toast");
  t.textContent = text;
  t.hidden = false;
  clearTimeout(toast.timer);
  toast.timer = setTimeout(() => (t.hidden = true), 2600);
}

// ---------- modal

function modal({ title, body, ok = "OK", cancel = "Cancel", danger = false }) {
  $("modalTitle").textContent = title;
  const b = $("modalBody");
  b.replaceChildren(...(Array.isArray(body) ? body : [body]));
  $("modalOK").textContent = ok;
  $("modalOK").className = "btn " + (danger ? "danger" : "primary");
  $("modalCancel").textContent = cancel;
  $("modalCancel").hidden = cancel === null;
  $("modal").hidden = false;
  setTimeout(() => (b.querySelector("input") || $("modalOK")).focus(), 30);
  return new Promise((res) => (modalResolve = res));
}
function closeModal(v) {
  $("modal").hidden = true;
  if (modalResolve) modalResolve(v);
  modalResolve = null;
}
$("modalOK").onclick = () => closeModal(true);
$("modalCancel").onclick = () => closeModal(false);
$("modal").addEventListener("keydown", (e) => {
  if (e.key === "Escape") closeModal(false);
  if (e.key === "Enter" && e.target.tagName === "INPUT") closeModal(true);
});

// ---------- actions

async function runAction(a) {
  if (a.form === "apollo-login") return loginForm();
  if (a.form === "show-password") return showPassword();
  if (a.confirm) {
    const ok = await modal({ title: a.label, body: el("p", {}, a.confirm), ok: "Continue", danger: true });
    if (!ok) return;
  }
  try {
    await api("/api/action", { id: a.id });
    refresh();
  } catch (e) {
    toast(e.message);
  }
}

async function loginForm() {
  const user = el("input", { value: "", autocomplete: "username" });
  const pass = el("input", { type: "password", autocomplete: "current-password" });
  const err = el("div", { class: "msg err" });
  for (;;) {
    const ok = await modal({
      title: "Apollo login",
      body: [
        el("p", {}, "The username and password you made for Apollo's web page. Exfil PC saves them, encrypted with your Windows account."),
        el("label", { class: "field" }, "Username", user),
        el("label", { class: "field" }, "Password", pass),
        err,
      ],
      ok: "Sign in",
    });
    if (!ok) return;
    try {
      await api("/api/login", { user: user.value, pass: pass.value });
      toast("Signed in to Apollo");
      return refresh();
    } catch (e) {
      err.textContent = e.message;
    }
  }
}

async function showPassword() {
  try {
    const c = await api("/api/password");
    await modal({
      title: "Apollo login",
      body: [
        el("p", {}, "For Apollo's own web page (https://localhost:47990). Exfil PC signs in for you, so you rarely need this."),
        el("label", { class: "field" }, "Username", el("div", { class: "secret" }, c.user)),
        el("label", { class: "field" }, "Password", el("div", { class: "secret" }, c.pass)),
      ],
      ok: "Done",
      cancel: null,
    });
  } catch (e) {
    toast(e.message);
  }
}

// ---------- rendering

const MARK = { ok: "✓", todo: "•", warn: "!", fail: "×", wait: "–" };

function renderChecks(checks) {
  const box = $("checks");
  const frag = document.createDocumentFragment();
  let group = "";
  for (const c of checks) {
    if (c.group !== group) {
      group = c.group;
      frag.append(el("div", { class: "group-title" }, group.toUpperCase()));
    }
    const isOpen = open.has(c.id);
    const primary = (c.actions || []).find((a) => a.primary);
    const row = el("div", { class: `check s-${c.state}${isOpen ? " open" : ""}`, "data-id": c.id });
    row.append(
      el("div", { class: "mark", title: c.state }, MARK[c.state] || "?"),
      el("div", {}, el("div", { class: "check-title" }, c.title), el("div", { class: "check-summary" }, c.summary)),
      el("div", { class: "check-quick" },
        !isOpen && primary && c.state !== "ok"
          ? el("button", { class: "btn small primary", onclick: (e) => { e.stopPropagation(); runAction(primary); } }, primary.label)
          : null),
    );
    const detail = el("div", { class: "check-detail" }, c.detail || "");
    if (c.actions && c.actions.length) {
      detail.append(el("div", { class: "check-actions" },
        c.actions.map((a) => el("button", { class: "btn small " + (a.primary ? "primary" : "ghost"), onclick: (e) => { e.stopPropagation(); runAction(a); } }, a.label))));
    }
    row.append(detail);
    row.addEventListener("click", () => {
      open.has(c.id) ? open.delete(c.id) : open.add(c.id);
      renderChecks(status.checks);
    });
    frag.append(row);
  }
  box.replaceChildren(frag);
}

function renderDevices(devices) {
  const box = $("devices");
  if (!devices || !devices.length) {
    box.replaceChildren(el("div", { class: "empty" }, status.canPair ? "None yet" : "Shown once Apollo's login is set up"));
    return;
  }
  box.replaceChildren(...devices.map((d) => el("div", { class: "device" },
    el("span", { class: "dot" + (d.connected ? " on" : ""), title: d.connected ? "Streaming now" : "Not connected" }),
    el("div", {},
      el("div", { class: "device-name" }, d.name || "Unnamed"),
      el("div", { class: "device-sub" + (d.modeOK ? "" : " bad") },
        d.connected ? "Streaming now" : d.displayMode ? "Fixed at " + d.displayMode + (d.modeOK ? "" : " · not 16:9") : "Paired",
        d.fullControl ? "" : " · limited control")),
    el("div", {},
      !d.modeOK ? el("button", { class: "btn small primary", onclick: () => runAction({ id: "display.clear:" + d.uuid }) }, "Unfix") : null,
      !d.modeOK && !d.fullControl ? " " : null,
      !d.fullControl ? el("button", { class: "btn small primary", title: "Let it use touch, mouse, keyboard and controllers, and launch games", onclick: () => runAction({ id: "device.full:" + d.uuid }) }, "Full control") : null,
      " ",
      el("button", { class: "btn small danger", onclick: () => runAction({ id: "device.unpair:" + d.uuid, label: "Remove " + d.name, confirm: `Remove ${d.name}? It will need the PIN again to connect.` }) }, "Remove"),
    ),
  )));
}

function fmtDuration(since) {
  const s = Math.max(0, Math.floor((Date.now() - new Date(since)) / 1000));
  const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), sec = s % 60;
  return (h ? h + ":" + String(m).padStart(2, "0") : m) + ":" + String(sec).padStart(2, "0");
}

function renderStream(st) {
  const box = $("stream");
  if (!st.active) {
    box.replaceChildren(el("div", { class: "empty" }, "No phone is streaming. Stats appear here while you play."));
    return;
  }
  const stat = (label, value, unit) => el("div", { class: "stat" }, el("div", { class: "stat-label" }, label), el("div", { class: "stat-value" }, value, unit ? el("small", {}, unit) : null));
  box.replaceChildren(
    el("div", { class: "stream-who" }, el("b", {}, st.device), st.app ? " · " + st.app : ""),
    el("div", { class: "stats" },
      stat("UPLOAD", st.mbps ? st.mbps.toFixed(1) : "…", "Mbps"),
      st.encoderPercent >= 0 ? stat("ENCODER", Math.round(st.encoderPercent), "%") : null,
      stat("TIME", st.since ? fmtDuration(st.since) : "—"),
      stat("CAP", (status.profiles.find((p) => p.id === status.profile) || {}).maxBitrate ? Math.round(status.profiles.find((p) => p.id === status.profile).maxBitrate / 1000) : "None", (status.profiles.find((p) => p.id === status.profile) || {}).maxBitrate ? "Mbps" : ""),
    ),
  );
}

function renderProfiles(s) {
  $("profiles").replaceChildren(...s.profiles.map((p) => el("label", { class: "profile" },
    el("input", { type: "radio", name: "profile", value: p.id, checked: p.id === s.profile,
      onchange: async (e) => {
        if (status.stream.active && !(await modal({ title: p.title + " profile", body: el("p", {}, "Apollo restarts to apply this, which ends the stream on " + status.stream.device + ". Continue?"), ok: "Continue", danger: true }))) {
          e.target.checked = false;
          return renderProfiles(status);
        }
        try { await api("/api/profile", { id: p.id }); toast(p.title + " profile"); refresh(); } catch (e) { toast(e.message); }
      } }),
    el("div", {}, el("div", { class: "profile-title" }, p.title), el("div", { class: "profile-detail" }, p.detail)),
  )));
}

function renderAudio(s) {
  const sel = $("audioOut");
  const devs = s.audioSources || [];
  const busy = !!(s.job && s.job.running);
  sel.disabled = busy || s.stream.active;
  const relay = { heard: "The phone is getting this sound now.", quiet: "Listening, but this device is silent so far.", off: "Not sending this device's sound right now." };
  $("audioNote").textContent = s.audioMissing ? "The device you picked isn't switched on, so the phone won't hear it."
    : s.audioOffer ? "This device is silent, but " + s.audioOffer + " is playing. Exfil on the phone asks whether to switch."
    : s.stream.active && s.audioOn ? (relay[s.audioRelay] || "Problem: " + s.audioRelay)
    : s.stream.active ? "End the stream to change this."
    : s.audioDirect ? "To hear everything here during a stream too, pick Phone + PC in Exfil's sound menu on the phone."
    : s.audioOn ? "During a stream, apps that follow Windows' default output play on the phone only. Apps your mixer routes keep playing here too." : "";
  if (document.activeElement === sel && !sel.disabled) return; // don't close an open list
  const group = (label, list) => list.length
    ? el("optgroup", { label }, ...list.map((d) => el("option", { value: d.id }, d.name))) : "";
  sel.replaceChildren(
    el("option", { value: "" }, s.audioMixer ? "Automatic (" + s.audioMixer + " found)" : "Automatic (no mixer found)"),
    el("option", { value: "default" }, "Windows default only"),
    group("Mixes and inputs", devs.filter((d) => d.input)),
    group("Outputs", devs.filter((d) => !d.input)),
    s.audioMissing ? el("option", { value: s.audioSource }, "Not switched on: " + s.audioSource) : "",
  );
  sel.value = s.audioSource;
}

$("audioOut").onchange = async (e) => {
  const sel = e.target;
  const id = sel.value;
  const name = sel.selectedOptions[0].textContent;
  const input = (status.audioSources || []).some((d) => d.id === id && d.input);
  sel.blur();
  const ok = id === "" || id === "default" || await modal({
    title: "Stream sound",
    body: [
      el("p", {}, "The phone will hear " + name + ", plus anything playing to Windows' default output."),
      el("p", {}, input
        ? "During a stream, Windows' default output changes to Steam's silent speakers, and changes back when the stream ends. Apps that follow the default play on the phone only meanwhile. Apps your mixer routes keep playing here too."
        : "During a stream, Windows' default output changes to this one, and changes back when the stream ends. With Phone + PC picked in Exfil's sound menu, it all plays here too."),
      el("p", {}, "Your mixer's settings aren't changed. If you pick a microphone, the phone hears that microphone."),
    ],
    ok: "Use this",
  });
  if (ok) {
    try { await api("/api/audio", { id }); } catch (err) { toast(err.message); }
  }
  renderAudio(status);
  refresh();
};

function renderJob(job) {
  const box = $("job");
  if (!job) { box.hidden = true; return; }
  box.hidden = false;
  $("jobTitle").textContent = job.title;
  $("jobSpin").className = "spinner" + (job.running ? "" : job.error ? " failed" : " stopped");
  const log = $("jobLog");
  const atBottom = log.scrollTop + log.clientHeight >= log.scrollHeight - 4;
  const lines = job.log.map((l) => el("div", { class: l === "Done." ? "done" : "" }, l));
  if (job.error) lines.push(el("div", { class: "err" }, "Failed: " + job.error));
  log.replaceChildren(...lines);
  if (atBottom) log.scrollTop = log.scrollHeight;
  $("jobClose").hidden = job.running;
}

let lastProfileKey = "";
let lastPending = "";

// Until Exfil PC has looked over the PC once (a few seconds after it starts, or
// after an update), the checks below aren't real yet: Apollo would read as not
// installed and the buttons would offer setup this PC doesn't need. Show what's
// happening instead, with nothing to click.
function renderLoading(s) {
  const box = $("loading");
  box.hidden = !!s.loaded;
  document.body.classList.toggle("is-loading", !s.loaded);
  if (s.loaded) return;
  $("loadingTitle").textContent = s.justUpdated ? "FINISHING THE UPDATE" : "STARTING EXFIL PC";
  $("loadingText").textContent = s.justUpdated
    ? "Exfil PC v" + s.version + " is installed and starting up. It's checking Apollo, Tailscale and this PC's settings. Nothing needs installing; this screen goes away by itself in a few seconds."
    : "Checking Apollo, Tailscale and this PC's settings. This takes a few seconds; there's nothing to click yet.";
}

function render(s) {
  renderLoading(s);
  if (!s.loaded) return;
  status = s;
  // Picks waiting for the stream changed (queued, or just applied): refresh the list
  const pending = (s.pendingGames || []).join(",");
  if (pending !== lastPending) {
    lastPending = pending;
    if (games) renderGames();
  }
  $("version").textContent = "· v" + s.version;
  $("mock").hidden = !s.mock;
  $("pcName").textContent = s.pc.name;
  $("pairPC").textContent = s.pc.name;
  $("installSelf").hidden = s.installed;
  $("updateBtn").hidden = !s.update;
  if (s.update) {
    $("updateBtn").textContent = "Update to v" + s.update.version;
    $("updateBtn").title = s.update.notes || "";
    $("updateBtn").disabled = !!(s.job && s.job.running);
  }

  const hero = $("hero");
  hero.className = "hero " + (s.stream.active ? "streaming" : s.ready ? "ready" : "todo");
  $("headline").textContent = s.headline;
  $("subline").textContent = s.subline;
  const busy = s.job && s.job.running;
  $("setupAll").hidden = s.ready;
  $("setupAll").disabled = busy;

  $("lanIP").textContent = (s.pc.lan && s.pc.lan[0]) || "—";
  $("tsIP").textContent = s.pc.tailscaleIP || "—";
  $("copyTS").hidden = !s.pc.tailscaleIP;
  $("tsName").textContent = s.pc.tailscaleIP ? (s.pc.tailscaleName ? s.pc.tailscaleName + " · phone needs Tailscale on" : "Phone needs Tailscale on") : s.pc.tailscaleState ? "Tailscale: " + s.pc.tailscaleState : "Not set up";
  $("tsRelay").hidden = !s.pc.tailscaleRelay;
  $("tsRelay").textContent = s.pc.tailscaleRelay ? "RELAYED · " + s.pc.tailscaleRelay : "";

  renderChecks(s.checks);
  renderDevices(s.devices);
  if (document.activeElement !== $("fullCtl")) $("fullCtl").checked = !!s.fullControlNew;
  renderStream(s.stream);
  $("pairForm").hidden = !s.canPair;
  $("pairBlocked").hidden = s.canPair;
  const pk = s.profile + s.profiles.length;
  if (pk !== lastProfileKey || !document.activeElement || document.activeElement.name !== "profile") {
    renderProfiles(s);
    lastProfileKey = pk;
  }
  renderAudio(s);
  renderJob(s.job);
  if (s.termsAccepted < s.termsVersion) showTerms(true);
  const running = !!(s.job && s.job.running);
  if (lastJobRunning && !running) loadGames(); // setup may have installed Apollo; tiles may have changed
  lastJobRunning = running;
  if (games) updateGamesButton();
  document.querySelectorAll("[data-action]").forEach((b) => (b.disabled = busy && b.dataset.action !== "open.apollo"));
}

// ---------- terms of use

let termsShowing = false;

// Just enough Markdown for terms.md: headings, paragraphs, bullets, **bold**
function termsDoc(md) {
  const inline = (text) => text.split(/(\*\*[^*]+\*\*)/).filter(Boolean).map((part) =>
    part.startsWith("**") ? el("b", {}, part.slice(2, -2)) : document.createTextNode(part));
  const out = [];
  let list = null;
  for (const raw of md.split("\n")) {
    const line = raw.trim();
    if (!line) { list = null; continue; }
    if (line.startsWith("- ")) {
      if (!list) { list = el("ul"); out.push(list); }
      list.append(el("li", {}, inline(line.slice(2))));
      continue;
    }
    list = null;
    if (line.startsWith("## ")) out.push(el("h3", {}, line.slice(3)));
    else if (line.startsWith("# ")) continue; // the dialog's own title says it
    else if (line.startsWith("Version ")) out.push(el("p", { class: "terms-meta" }, line));
    else out.push(el("p", {}, inline(line)));
  }
  return el("div", { class: "terms" }, out);
}

async function showTerms(asking) {
  if (termsShowing) return;
  termsShowing = true;
  try {
    const md = await fetch("terms.md", { cache: "no-store" }).then((r) => r.text());
    const ok = await modal({
      title: asking ? "Before you start: terms of use" : "Terms of use",
      body: termsDoc(md),
      ok: asking ? "I agree" : "Close",
      cancel: null,
    });
    if (asking && ok) {
      await api("/api/terms/accept", { version: status.termsVersion });
      refresh();
    }
  } catch (e) {
    toast(e.message);
  } finally {
    termsShowing = false;
  }
}

$("termsBtn").onclick = () => showTerms(false);

// ---------- games

let games = null;          // last list from /api/games
let gamesReady = false;    // Apollo is installed, so tiles can be added
const gamePick = new Map(); // id -> wanted on phone (only the ones the person changed)

async function loadGames() {
  try {
    const r = await api("/api/games");
    games = r.games || [];
    gamesReady = !!r.apollo;
    gamePick.clear();
    renderGames();
  } catch (e) {
    $("games").replaceChildren(el("div", { class: "empty" }, "Couldn't look for games: " + e.message));
  }
}

function adds(add, remove) {
  return add.length && remove.length ? "Tiles will update" : add.length ? "Will be added" : "Will be removed";
}

function renderGames() {
  const pending = new Set((status && status.pendingGames) || []);
  const box = $("games");
  if (!games.length) {
    box.replaceChildren(el("div", { class: "empty" }, "No Steam, Epic or Battlestate games found on this PC."));
    $("gamesSave").hidden = true;
    return;
  }
  const rows = games.map((g) => {
    const want = gamePick.has(g.id) ? gamePick.get(g.id) : g.onPhone;
    const box = el("input", { type: "checkbox", checked: want, disabled: !gamesReady, onchange: (e) => {
      if (e.target.checked === g.onPhone) gamePick.delete(g.id); else gamePick.set(g.id, e.target.checked);
      updateGamesButton();
    } });
    return el("label", { class: "game" + (want ? " on" : "") },
      box,
      gameArt(g),
      el("div", {},
        el("div", { class: "game-name" }, g.name),
        el("div", { class: "game-sub" }, g.store + (pending.has(g.id) ? " · waiting for the stream to end" : g.onPhone ? " · on your phone" : "") + (g.note ? " · " + g.note : ""))));
  });
  box.replaceChildren(...(gamesReady ? [] : [el("div", { class: "blocked" }, "Set up Apollo first, then pick games here.")]), ...rows);
  $("gamesArt").textContent = status && status.pendingArt ? "Pictures update when your stream ends" : "Update pictures on your phone";
  updateGamesButton();
}

// The picture the phone gets for a game, or a blank card that says why there
// isn't one (hover or tap for the reason)
const artURLs = new Map();
function gameArt(g) {
  const box = el("div", { class: "game-art" });
  const show = (url, why) => {
    if (url) box.replaceChildren(el("img", { src: url, alt: "" }));
    else {
      box.classList.add("none");
      box.title = why;
      box.replaceChildren(el("span", {}, "NO PICTURE"));
      // Say why on the row itself, not only on hover
      queueMicrotask(() => {
        const sub = box.parentElement && box.parentElement.querySelector(".game-sub");
        if (sub && why && !sub.dataset.why) { sub.dataset.why = "1"; sub.append(el("div", { class: "game-why" }, why)); }
      });
    }
  };
  const known = artURLs.get(g.id);
  if (known) { show(known.url, known.why); return box; }
  fetch("/api/games/art?id=" + encodeURIComponent(g.id), { headers: { "X-Exfil-Token": TOKEN } })
    .then(async (r) => {
      const entry = r.ok ? { url: URL.createObjectURL(await r.blob()) } : { why: await r.text() };
      artURLs.set(g.id, entry);
      show(entry.url, entry.why);
    })
    .catch(() => show(null, "Couldn't load the picture"));
  return box;
}

// What Apollo did in the last stream, to copy and send when something's off
$("diagBtn").onclick = async () => {
  let text;
  try {
    text = (await api("/api/diagnostics")).text;
  } catch (e) {
    toast(e.message);
    return;
  }
  const pre = el("pre", { class: "diag" }, text);
  const ok = await modal({ title: "Stream diagnostics", body: el("div", {}, el("p", {}, "What Apollo did in the last stream. Press Copy and paste it to Claude."), pre), ok: "Copy" });
  if (ok) {
    try { await navigator.clipboard.writeText(text); toast("Copied"); } catch { toast("Couldn't copy: select the text and copy it instead"); }
  }
};

$("gamesArt").onclick = async () => {
  const streaming = !!(status && status.stream && status.stream.active);
  const ok = await modal(streaming
    ? { title: "Update pictures on your phone", body: el("p", {}, "You're streaming right now. Exfil PC will remake the pictures as soon as the stream ends, since Apollo has to restart. Reopen this PC in Exfil on your phone afterwards to see them."), ok: "Do it after the stream" }
    : { title: "Update pictures on your phone", body: el("p", {}, "Exfil PC remakes the pictures for the game tiles already on your phone and restarts Apollo. Reopen this PC in Exfil afterwards to see them."), ok: "Update" });
  if (!ok) return;
  try {
    const res = await api("/api/games/refresh-art", {});
    artURLs.clear();
    if (res.queued) toast("Pictures update as soon as your stream ends");
  } catch (e) {
    toast(e.message);
  }
};

function updateGamesButton() {
  const n = gamePick.size;
  const btn = $("gamesSave");
  btn.hidden = n === 0;
  btn.disabled = !!(status && status.job && status.job.running);
  const adds = [...gamePick.values()].filter(Boolean).length, removes = n - adds;
  btn.textContent = adds && removes ? `Update ${n} tiles` : adds ? `Add ${adds} tile${adds > 1 ? "s" : ""}` : `Remove ${removes} tile${removes > 1 ? "s" : ""}`;
  document.querySelectorAll("#games label.game").forEach((row, i) => {
    const g = games[i];
    row.classList.toggle("on", gamePick.has(g.id) ? gamePick.get(g.id) : g.onPhone);
  });
}

$("gamesSave").onclick = async () => {
  const add = [], remove = [];
  for (const [id, on] of gamePick) (on ? add : remove).push(id);
  const streaming = !!(status && status.stream && status.stream.active);
  const ok = await modal(streaming
    ? { title: "Update game tiles", body: el("p", {}, "You're streaming right now. Exfil PC will make the change as soon as the stream ends, since Apollo has to restart to show new tiles. Reopen the PC in Exfil on your phone afterwards to see them."), ok: "Do it after the stream" }
    : { title: "Update game tiles", body: el("p", {}, "Exfil PC adds the tiles to Apollo and restarts it. That takes a few seconds."), ok: "Update" });
  if (!ok) return;
  try {
    const res = await api("/api/games/change", { add, remove });
    if (res.queued) toast(adds(add, remove) + " when your stream ends");
    gamePick.clear();
    $("gamesSave").hidden = true;
    refresh();
  } catch (e) {
    toast(e.message);
  }
};

let lastJobRunning = false;

async function refresh() {
  try {
    render(await api("/api/status"));
  } catch (e) {
    $("headline").textContent = "CONNECTION LOST";
    $("subline").textContent = "Exfil PC's background part stopped. Close this window and open Exfil PC again.";
  }
}

// ---------- wiring

$("setupAll").onclick = () => runAction({ id: "setup" });
$("installSelf").onclick = () => runAction({ id: "self.install" });
$("updateBtn").onclick = () => runAction({ id: "self.update", label: $("updateBtn").textContent,
  confirm: "Install Exfil PC v" + status.update.version + "? Exfil PC restarts; Apollo and any stream keep running." + (status.update.notes ? " What's new: " + status.update.notes : "") });
$("jobClose").onclick = async () => { await api("/api/dismiss", {}); refresh(); };
$("copyTS").onclick = async () => {
  try { await navigator.clipboard.writeText(status.pc.tailscaleIP); toast("Copied " + status.pc.tailscaleIP); } catch { toast(status.pc.tailscaleIP); }
};
document.querySelectorAll("[data-action]").forEach((b) => {
  b.onclick = () => {
    const id = b.dataset.action;
    const check = status && status.checks.find((c) => (c.actions || []).some((a) => a.id === id));
    const a = check ? check.actions.find((a) => a.id === id) : { id, label: b.textContent };
    runAction(a);
  };
});

$("fullCtl").addEventListener("change", async (e) => {
  const on = e.target.checked;
  try {
    await api("/api/fullcontrol", { on });
    toast(on ? "New devices get full control" : "New devices can only view streams until you allow more");
    refresh();
  } catch (err) { e.target.checked = !on; toast(err.message); }
});

// PIN: digits only
$("pin").addEventListener("input", () => { $("pin").value = $("pin").value.replace(/\D/g, "").slice(0, 4); });

$("pairForm").addEventListener("submit", async (e) => {
  e.preventDefault();
  const pin = $("pin").value;
  const msg = $("pairMsg");
  msg.className = "msg";
  msg.textContent = "Pairing…";
  $("pairBtn").disabled = true;
  try {
    await api("/api/pair", { pin, name: $("pairName").value });
    msg.className = "msg ok";
    msg.textContent = "Paired. The phone connects in a moment.";
    $("pin").value = "";
    refresh();
  } catch (err) {
    msg.className = "msg err";
    msg.textContent = err.message;
  } finally {
    $("pairBtn").disabled = false;
  }
});

refresh();
loadGames();
setInterval(refresh, 1500);
