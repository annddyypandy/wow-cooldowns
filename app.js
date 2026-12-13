const CRAFTS = [
  { profession: "Alchemy", cooldown: "Transmute Arcanite", timer: "48h", ms: 48 * 3600000 },
  { profession: "Tailoring", cooldown: "Mooncloth", timer: "95h", ms: 95 * 3600000 },
  { profession: "Leatherworking", cooldown: "Salt Shaker", timer: "71h", ms: 71 * 3600000 }
];

const STORAGE_KEY = "wow-profession-cooldowns-v1";

const SEED = {
  remindAgainMinutes: 60,
  playSound: true,
  entries: [
    { id: "beeby11-dispels-xoxo-tailoring-mooncloth", account: "Beeby11", character: "Dispels xoxo", realm: "PVP", profession: "Tailoring", cooldown: "Mooncloth", timer: "95h" },
    { id: "wow1-follow-arrow-alchemy-transmute-arcanite", account: "WOW1", character: "Follow Arrow", realm: "PVP", profession: "Alchemy", cooldown: "Transmute Arcanite", timer: "48h" },
    { id: "wow1-follow-arrow-leatherworking-salt-shaker", account: "WOW1", character: "Follow Arrow", realm: "PVP", profession: "Leatherworking", cooldown: "Salt Shaker", timer: "71h" },
    { id: "wow1-annddyy-judge-alchemy-transmute-arcanite", account: "WOW1", character: "Annddyy Judge", realm: "PVP", profession: "Alchemy", cooldown: "Transmute Arcanite", timer: "48h" },
    { id: "wow1-annddyy-judge-tailoring-mooncloth", account: "WOW1", character: "Annddyy Judge", realm: "PVP", profession: "Tailoring", cooldown: "Mooncloth", timer: "95h" },
    { id: "beeby1989-thatdamn-rogue-alchemy-transmute-arcanite", account: "Beeby1989", character: "Thatdamn Rogue", realm: "", profession: "Alchemy", cooldown: "Transmute Arcanite", timer: "48h" },
    { id: "beeby1989-thatdamn-rogue-tailoring-mooncloth", account: "Beeby1989", character: "Thatdamn Rogue", realm: "", profession: "Tailoring", cooldown: "Mooncloth", timer: "95h" }
  ],
  timers: {
    "wow1-annddyy-judge-tailoring-mooncloth": { readyAt: "2026-12-13T13:40:21.8228405+00:00", lastNotifiedAt: null },
    "wow1-follow-arrow-alchemy-transmute-arcanite": { readyAt: "2026-12-13T18:40:39.3061244+00:00", lastNotifiedAt: null },
    "wow1-annddyy-judge-alchemy-transmute-arcanite": { readyAt: "2026-12-12T18:38:42.3545117+00:00", lastNotifiedAt: null },
    "beeby1989-thatdamn-rogue-tailoring-mooncloth": { readyAt: "2026-12-15T11:41:34.8013849+00:00", lastNotifiedAt: null },
    "wow1-follow-arrow-leatherworking-salt-shaker": { readyAt: "2026-12-14T11:40:53.8958153+00:00", lastNotifiedAt: null },
    "beeby1989-thatdamn-rogue-alchemy-transmute-arcanite": { readyAt: "2026-12-12T09:20:05.4996599+00:00", lastNotifiedAt: null },
    "beeby11-dispels-xoxo-tailoring-mooncloth": { readyAt: "2026-12-14T13:42:12.5748862+00:00", lastNotifiedAt: null }
  }
};

const listEl = document.querySelector("#list");
const statusEl = document.querySelector("#status");
const nextEl = document.querySelector("#next-line");
const sheet = document.querySelector("#sheet");
const sheetTitle = document.querySelector("#sheet-title");
const sheetBody = document.querySelector("#sheet-body");
const sheetError = document.querySelector("#sheet-error");
const sheetActions = document.querySelector("#sheet-actions");

let state = loadState();
let readyKey = "";
let audioCtx = null;
let deferredInstall = null;

function loadState() {
  try {
    const raw = localStorage.getItem(STORAGE_KEY);
    if (!raw) return clone(SEED);
    const parsed = JSON.parse(raw);
    if (!parsed || !Array.isArray(parsed.entries)) return clone(SEED);
    return parsed;
  } catch (error) {
    return clone(SEED);
  }
}

function saveState() {
  localStorage.setItem(STORAGE_KEY, JSON.stringify(state));
}

function clone(value) {
  return JSON.parse(JSON.stringify(value));
}

function esc(value) {
  return String(value ?? "").replace(/[&<>"']/g, (ch) => ({
    "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"
  }[ch]));
}

function identityOf(entry) {
  return [entry.account, entry.character, entry.realm]
    .map((part) => String(part || "").trim().toLowerCase())
    .join("\n");
}

function craftOf(name) {
  return CRAFTS.find((craft) => craft.cooldown.toLowerCase() === String(name || "").toLowerCase());
}

function durationOf(entry) {
  const craft = craftOf(entry.cooldown);
  return craft ? craft.ms : 48 * 3600000;
}

function timerOf(id) {
  if (!state.timers[id]) state.timers[id] = { readyAt: null, lastNotifiedAt: null };
  return state.timers[id];
}

function isReady(entry, now) {
  const readyAt = timerOf(entry.id).readyAt;
  if (!readyAt) return true;
  return Date.parse(readyAt) <= now;
}

function formatRemaining(ms) {
  const total = Math.max(0, Math.floor(ms / 1000));
  const days = Math.floor(total / 86400);
  let rest = total % 86400;
  const hours = Math.floor(rest / 3600);
  rest %= 3600;
  const minutes = Math.floor(rest / 60);
  const seconds = rest % 60;
  const pad = (n) => String(n).padStart(2, "0");
  if (days > 0) return `${days}d ${hours}h ${pad(minutes)}m`;
  if (hours > 0) return `${hours}h ${pad(minutes)}m`;
  if (minutes > 0) return `${minutes}m ${pad(seconds)}s`;
  return `${seconds}s`;
}

function formatWhen(ms) {
  const when = new Date(ms);
  const now = new Date();
  const time = when.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
  const start = (date) => new Date(date.getFullYear(), date.getMonth(), date.getDate()).getTime();
  const diff = Math.round((start(when) - start(now)) / 86400000);
  if (diff === 0) return `Today, ${time}`;
  if (diff === 1) return `Tomorrow, ${time}`;
  const date = when.toLocaleDateString([], { weekday: "short", month: "short", day: "numeric" });
  return `${date}, ${time}`;
}

function who(entry) {
  let name = String(entry.character || "").trim();
  if (entry.account) name = name ? `${name} (${entry.account})` : entry.account;
  return name ? `${name} — ${entry.cooldown}` : entry.cooldown;
}

function slug(text) {
  const cleaned = String(text || "").toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "");
  return (cleaned || "cooldown").slice(0, 80);
}

function newId(account, character, craft) {
  const base = slug(`${account}|${character}|${craft.profession}|${craft.cooldown}`);
  const used = new Set(state.entries.map((entry) => entry.id));
  if (!used.has(base)) return base;
  let n = 2;
  while (used.has(`${base}-${n}`)) n += 1;
  return `${base}-${n}`;
}

function groups() {
  const order = CRAFTS.map((craft) => craft.cooldown);
  const result = [];
  const index = new Map();
  for (const entry of state.entries) {
    const key = identityOf(entry);
    if (!index.has(key)) {
      const group = {
        key,
        account: entry.account || "",
        character: entry.character || "",
        realm: entry.realm || "",
        entries: []
      };
      index.set(key, group);
      result.push(group);
    }
    index.get(key).entries.push(entry);
  }
  for (const group of result) {
    group.entries.sort((a, b) => order.indexOf(a.cooldown) - order.indexOf(b.cooldown));
  }
  return result;
}

function render() {
  const now = Date.now();
  const ready = state.entries.filter((entry) => isReady(entry, now));
  readyKey = state.entries.map((entry) => (isReady(entry, now) ? "1" : "0")).join("");
  const grouped = groups();
  const showAccounts = grouped.some((group) => group.account);
  let html = "";
  if (ready.length) {
    html += `<section class="ready-strip"><h2>${ready.length} ready</h2>`;
    for (const entry of ready) {
      html += `<button type="button" data-action="jump" data-id="${esc(entry.id)}">${esc(who(entry))}</button>`;
    }
    html += `</section>`;
  }
  if (!state.entries.length) {
    html += `<div class="empty"><p>Add a character and tick the crafts they have.</p></div>`;
  }
  let lastAccount = null;
  for (const group of grouped) {
    if (showAccounts) {
      const label = group.account || "No account";
      if (label !== lastAccount) {
        html += `<div class="account">${esc(label)}</div>`;
        lastAccount = label;
      }
    }
    const firstId = group.entries[0] ? group.entries[0].id : "";
    html += `<div class="character-row"><h2>${esc(group.character)}`;
    if (group.realm) html += ` <span class="realm">${esc(group.realm)}</span>`;
    html += `</h2><button type="button" class="ghost" data-action="edit" data-id="${esc(firstId)}">Edit</button></div>`;
    for (const entry of group.entries) {
      const readyNow = isReady(entry, now);
      const at = timerOf(entry.id).readyAt;
      html += `<article class="card${readyNow ? " ready" : ""}" id="card-${esc(entry.id)}">`;
      html += `<div class="accent"></div><div class="card-body"><div>`;
      html += `<div class="prof">${esc(entry.profession)}</div>`;
      html += `<h3>${esc(entry.cooldown)}</h3>`;
      html += `<div class="every">every ${esc(entry.timer)}</div>`;
      html += `<div class="when" data-when="${esc(entry.id)}">${readyNow || !at ? "Ready now" : esc(formatWhen(Date.parse(at)))}</div>`;
      html += `</div><div class="side">`;
      html += `<div class="remain" data-remain="${esc(entry.id)}">${readyNow ? "Ready" : esc(formatRemaining(Date.parse(at) - now))}</div>`;
      html += `<div class="card-buttons">`;
      html += `<button type="button" class="${readyNow ? "primary" : "ghost"}" data-action="done" data-id="${esc(entry.id)}">${readyNow ? "Done" : "Restart"}</button>`;
      html += `<button type="button" class="ghost" data-action="left" data-id="${esc(entry.id)}">Time left</button>`;
      html += `</div></div></div></article>`;
    }
  }
  listEl.innerHTML = html;
  const running = state.entries.filter((entry) => !isReady(entry, now));
  statusEl.textContent = `${ready.length} ready   ·   ${state.entries.length} tracked`;
  paintNext(now, running);
}

function paintNext(now, running) {
  let best = null;
  for (const entry of running) {
    const at = Date.parse(timerOf(entry.id).readyAt);
    if (!best || at < best.at) best = { at, entry };
  }
  if (!best) {
    nextEl.textContent = state.entries.some((entry) => isReady(entry, now))
      ? "A cooldown is ready."
      : "Add a character to start tracking.";
    return;
  }
  nextEl.textContent = `Next: ${best.entry.character} · ${best.entry.cooldown} in ${formatRemaining(best.at - now)}`;
}

function paintTimes() {
  const now = Date.now();
  const key = state.entries.map((entry) => (isReady(entry, now) ? "1" : "0")).join("");
  if (key !== readyKey) {
    render();
    checkAlerts(now);
    return;
  }
  const running = [];
  for (const entry of state.entries) {
    const remain = listEl.querySelector(`[data-remain="${CSS.escape(entry.id)}"]`);
    const when = listEl.querySelector(`[data-when="${CSS.escape(entry.id)}"]`);
    if (isReady(entry, now)) continue;
    const at = Date.parse(timerOf(entry.id).readyAt);
    running.push(entry);
    if (remain) remain.textContent = formatRemaining(at - now);
    if (when) when.textContent = formatWhen(at);
  }
  paintNext(now, running);
  checkAlerts(now);
}

function notificationDue(entry, now) {
  if (!isReady(entry, now)) return false;
  const seen = timerOf(entry.id).lastNotifiedAt;
  if (!seen) return true;
  const minutes = Number(state.remindAgainMinutes) || 0;
  if (minutes <= 0) return false;
  return now - Date.parse(seen) >= minutes * 60000;
}

async function checkAlerts(now) {
  const due = state.entries.filter((entry) => notificationDue(entry, now));
  if (!due.length) return;
  for (const entry of due) timerOf(entry.id).lastNotifiedAt = new Date(now).toISOString();
  saveState();
  const body = due.map(who).join("\n");
  const title = due.length === 1 ? "Cooldown ready" : `${due.length} cooldowns ready`;
  if (state.playSound) playChime();
  if (typeof Notification === "undefined" || Notification.permission !== "granted") return;
  try {
    const reg = await navigator.serviceWorker?.getRegistration();
    if (reg) {
      await reg.showNotification(title, { body, icon: "icon-192.png", badge: "icon-192.png", tag: "wow-cd" });
    } else {
      new Notification(title, { body, icon: "icon-192.png" });
    }
  } catch (error) {
    /* The ready strip still shows the cooldown. */
  }
}

function playChime() {
  try {
    if (!audioCtx) audioCtx = new AudioContext();
    if (audioCtx.state === "suspended") audioCtx.resume();
    const now = audioCtx.currentTime;
    const osc = audioCtx.createOscillator();
    const gain = audioCtx.createGain();
    osc.type = "sine";
    osc.frequency.setValueAtTime(660, now);
    osc.frequency.exponentialRampToValueAtTime(880, now + 0.12);
    gain.gain.setValueAtTime(0.0001, now);
    gain.gain.exponentialRampToValueAtTime(0.06, now + 0.03);
    gain.gain.exponentialRampToValueAtTime(0.0001, now + 0.45);
    osc.connect(gain);
    gain.connect(audioCtx.destination);
    osc.start(now);
    osc.stop(now + 0.46);
  } catch (error) {
    /* Sound is optional. */
  }
}

function markDone(id) {
  const entry = state.entries.find((item) => item.id === id);
  if (!entry) return;
  const timer = timerOf(id);
  timer.readyAt = new Date(Date.now() + durationOf(entry)).toISOString();
  timer.lastNotifiedAt = null;
  saveState();
  render();
}

function setTimeLeft(id, ms) {
  const entry = state.entries.find((item) => item.id === id);
  if (!entry) return;
  const duration = durationOf(entry);
  if (ms < 0) throw new Error("Time left cannot be negative.");
  if (ms > duration) throw new Error(`Time left cannot be longer than ${entry.timer}.`);
  const timer = timerOf(id);
  const now = Date.now();
  timer.readyAt = new Date(now + ms).toISOString();
  timer.lastNotifiedAt = ms === 0 ? new Date(now).toISOString() : null;
  saveState();
  render();
}

function setCharacter(account, character, realm, names, originalKey) {
  const match = originalKey || identityOf({ account, character, realm });
  const wanted = new Set(names.map((name) => name.toLowerCase()));
  const existing = state.entries.filter((entry) => identityOf(entry) === match);
  const byName = new Map(existing.map((entry) => [entry.cooldown.toLowerCase(), entry]));
  const block = [];
  const created = [];
  for (const craft of CRAFTS) {
    if (!wanted.has(craft.cooldown.toLowerCase())) continue;
    const prev = byName.get(craft.cooldown.toLowerCase());
    if (prev) {
      prev.account = account;
      prev.character = character;
      prev.realm = realm;
      prev.profession = craft.profession;
      prev.timer = craft.timer;
      block.push(prev);
    } else {
      const id = newId(account, character, craft);
      const entry = {
        id, account, character, realm,
        profession: craft.profession,
        cooldown: craft.cooldown,
        timer: craft.timer
      };
      block.push(entry);
      created.push(id);
    }
  }
  const mine = new Set(existing.map((entry) => entry.id));
  const result = [];
  let inserted = false;
  for (const entry of state.entries) {
    if (!mine.has(entry.id)) {
      result.push(entry);
      continue;
    }
    if (!inserted) {
      result.push(...block);
      inserted = true;
    }
  }
  if (!inserted) result.push(...block);
  state.entries = result;
  for (const entry of existing) {
    if (!block.includes(entry)) delete state.timers[entry.id];
  }
  const now = new Date().toISOString();
  for (const id of created) state.timers[id] = { readyAt: null, lastNotifiedAt: now };
  saveState();
  render();
}

function removeCharacter(key) {
  const removed = state.entries.filter((entry) => identityOf(entry) === key);
  state.entries = state.entries.filter((entry) => identityOf(entry) !== key);
  for (const entry of removed) delete state.timers[entry.id];
  saveState();
  render();
}

function applySnapshot(snapshot) {
  state = {
    remindAgainMinutes: Number(snapshot.remindAgainMinutes) || 60,
    playSound: snapshot.playSound !== false,
    entries: snapshot.entries || [],
    timers: snapshot.timers || {}
  };
  saveState();
  readyKey = "";
  render();
  checkAlerts(Date.now());
}

function openSheet(title, body, actions) {
  sheetTitle.textContent = title;
  sheetBody.innerHTML = body;
  sheetError.textContent = "";
  sheetActions.innerHTML = actions;
  if (!sheet.open) sheet.showModal();
}

function closeSheet() {
  sheetError.textContent = "";
  if (sheet.open) sheet.close();
}

function showError(message) {
  sheetError.textContent = message;
}

function openAdd(existing) {
  const owned = new Set();
  let originalKey = "";
  let account = "";
  let character = "";
  let realm = "";
  if (existing) {
    originalKey = identityOf(existing);
    account = existing.account || "";
    character = existing.character || "";
    realm = existing.realm || "";
    for (const entry of state.entries) {
      if (identityOf(entry) === originalKey) owned.add(entry.cooldown.toLowerCase());
    }
  }
  const checks = CRAFTS.map((craft) => {
    const on = owned.has(craft.cooldown.toLowerCase()) ? " checked" : "";
    return `<label class="check"><input type="checkbox" value="${esc(craft.cooldown)}"${on}> ${esc(craft.cooldown)} · ${esc(craft.timer)}</label>`;
  }).join("");
  const remove = originalKey ? `<button type="button" class="danger" id="remove-character">Remove character</button>` : "";
  openSheet(
    existing ? "Edit character" : "Add character",
    `<label class="field">Account<input type="text" id="account" value="${esc(account)}" autocomplete="off"></label>
     <label class="field">Character<input type="text" id="character" value="${esc(character)}" autocomplete="off"></label>
     <label class="field">Realm<input type="text" id="realm" value="${esc(realm)}" autocomplete="off"></label>
     <p class="help">Tick the cooldowns this character has. The same craft on another character keeps its own timer.</p>
     ${checks}`,
    `${remove}<button type="button" class="ghost" id="sheet-cancel">Cancel</button><button type="button" class="primary" id="save-character">Save</button>`
  );
  sheetBody.querySelector("#character").focus();
  sheetActions.querySelector("#sheet-cancel").onclick = closeSheet;
  const removeButton = sheetActions.querySelector("#remove-character");
  if (removeButton) {
    removeButton.onclick = () => {
      if (!window.confirm("Remove this character and all of their cooldowns?")) return;
      removeCharacter(originalKey);
      closeSheet();
    };
  }
  sheetActions.querySelector("#save-character").onclick = () => {
    const name = sheetBody.querySelector("#character").value.trim();
    const names = [...sheetBody.querySelectorAll("input[type=checkbox]:checked")].map((box) => box.value);
    if (!name) return showError("Enter the character name.");
    if (!names.length) return showError("Choose at least one cooldown.");
    setCharacter(
      sheetBody.querySelector("#account").value.trim(),
      name,
      sheetBody.querySelector("#realm").value.trim(),
      names,
      originalKey
    );
    closeSheet();
  };
}

function openTimeLeft(entry) {
  const timer = timerOf(entry.id);
  const now = Date.now();
  let hours = 0;
  let minutes = 0;
  if (timer.readyAt && Date.parse(timer.readyAt) > now) {
    const left = Date.parse(timer.readyAt) - now;
    hours = Math.floor(left / 3600000);
    minutes = Math.floor((left % 3600000) / 60000);
  }
  openSheet(
    "Time left",
    `<p class="help">${esc(who(entry))}. This cooldown is ${esc(entry.timer)} long.</p>
     <button type="button" class="ghost" id="ready-now">Ready now</button>
     <div class="time-row">
       <input id="hours" inputmode="numeric" type="text" value="${hours}" aria-label="Hours left">
       <span>hours</span>
       <input id="mins" inputmode="numeric" type="text" value="${minutes}" aria-label="Minutes left">
       <span>minutes left</span>
     </div>`,
    `<button type="button" class="ghost" id="sheet-cancel">Cancel</button><button type="button" class="primary" id="save-left">Set time left</button>`
  );
  const apply = (ms) => {
    try {
      setTimeLeft(entry.id, ms);
      closeSheet();
    } catch (error) {
      showError(error.message);
    }
  };
  sheetBody.querySelector("#ready-now").onclick = () => apply(0);
  sheetActions.querySelector("#sheet-cancel").onclick = closeSheet;
  sheetActions.querySelector("#save-left").onclick = () => {
    const h = sheetBody.querySelector("#hours").value.trim();
    const m = sheetBody.querySelector("#mins").value.trim();
    if (!/^\d+$/.test(h) || !/^\d+$/.test(m)) return showError("Hours and minutes must be whole numbers.");
    apply((Number(h) * 60 + Number(m)) * 60000);
  };
}

function openSettings() {
  const sound = state.playSound ? " checked" : "";
  const ios = /iPad|iPhone|iPod/.test(navigator.userAgent) && !navigator.standalone;
  const install = deferredInstall ? `<button type="button" class="primary" id="install-app">Add to Home Screen</button>` : "";
  const iosHelp = ios ? `<p class="help">On iPhone, open the Share menu and choose Add to Home Screen. Alerts work after it is installed.</p>` : "";
  openSheet(
    "Settings",
    `${iosHelp}
     <p class="help">This phone keeps its own copy. The PC app does not change until you load from it.</p>
     <label class="check"><input type="checkbox" id="sound"${sound}> Play a sound</label>
     <label class="field">Remind again every
       <input id="remind" inputmode="numeric" type="text" value="${Number(state.remindAgainMinutes) || 0}">
     </label>
     <p class="help">Minutes while a cooldown is still ready. 0 alerts only once.</p>
     ${install}`,
    `<button type="button" class="ghost" id="allow-alerts">Allow alerts</button>
     <button type="button" class="ghost" id="test-alert">Test alert</button>
     <button type="button" class="ghost" id="pull-pc">Load from PC</button>
     <button type="button" class="ghost" id="sheet-cancel">Close</button>`
  );
  sheetBody.querySelector("#sound").onchange = (event) => {
    state.playSound = event.target.checked;
    saveState();
  };
  sheetBody.querySelector("#remind").onchange = (event) => {
    if (!/^\d+$/.test(event.target.value.trim())) return showError("Remind again must be a whole number of minutes.");
    state.remindAgainMinutes = Number(event.target.value.trim());
    saveState();
    showError("");
  };
  const installButton = sheetBody.querySelector("#install-app");
  if (installButton) {
    installButton.onclick = async () => {
      deferredInstall.prompt();
      await deferredInstall.userChoice;
      deferredInstall = null;
      installButton.remove();
    };
  }
  sheetActions.querySelector("#allow-alerts").onclick = async () => {
    if (typeof Notification === "undefined") return showError("This browser cannot show alerts.");
    const result = await Notification.requestPermission();
    showError(result === "granted" ? "Alerts are on." : "Alerts stay off until you allow them.");
  };
  sheetActions.querySelector("#test-alert").onclick = async () => {
    if (typeof Notification === "undefined") return showError("This browser cannot show alerts.");
    if (Notification.permission !== "granted") {
      const result = await Notification.requestPermission();
      if (result !== "granted") return showError("Allow alerts to try one.");
    }
    if (state.playSound) playChime();
    const reg = await navigator.serviceWorker?.getRegistration();
    if (reg) await reg.showNotification("WoW Profession Cooldowns", { body: "Alerts are working.", icon: "icon-192.png", tag: "wow-cd-test" });
    else new Notification("WoW Profession Cooldowns", { body: "Alerts are working.", icon: "icon-192.png" });
  };
  sheetActions.querySelector("#pull-pc").onclick = async () => {
    try {
      const response = await fetch("api/snapshot", { cache: "no-store" });
      if (!response.ok) throw new Error("The PC copy is not available from here.");
      const snapshot = await response.json();
      if (!window.confirm("Replace the timers on this phone with the ones saved on the PC?")) return;
      applySnapshot(snapshot);
      closeSheet();
    } catch (error) {
      showError(error.message || "The PC copy is not available from here.");
    }
  };
  sheetActions.querySelector("#sheet-cancel").onclick = closeSheet;
}

listEl.addEventListener("click", (event) => {
  const button = event.target.closest("[data-action]");
  if (!button) return;
  const id = button.dataset.id;
  const entry = state.entries.find((item) => item.id === id);
  if (button.dataset.action === "jump" && entry) {
    document.getElementById("card-" + id)?.scrollIntoView({ behavior: "smooth", block: "center" });
    return;
  }
  if (!entry) return;
  if (button.dataset.action === "done") markDone(id);
  if (button.dataset.action === "left") openTimeLeft(entry);
  if (button.dataset.action === "edit") openAdd(entry);
});

document.querySelector("#add-button").addEventListener("click", () => openAdd(null));
document.querySelector("#settings-button").addEventListener("click", openSettings);
document.querySelector("#sheet-form").addEventListener("submit", (event) => event.preventDefault());

window.addEventListener("beforeinstallprompt", (event) => {
  event.preventDefault();
  deferredInstall = event;
});

document.addEventListener("visibilitychange", () => {
  if (document.visibilityState === "visible") {
    render();
    checkAlerts(Date.now());
  }
});

if ("serviceWorker" in navigator) {
  navigator.serviceWorker.register("sw.js").catch(() => {});
}

render();
checkAlerts(Date.now());
setInterval(paintTimes, 1000);
