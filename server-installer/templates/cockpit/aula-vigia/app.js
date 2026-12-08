const api = cockpit.http(8765);
const grid = document.getElementById("grid");
const modeSelect = document.getElementById("mode-select");
const colsSelect = document.getElementById("cols-select");
const speakersBtn = document.getElementById("speakers-global-btn");
const allowBtn = document.getElementById("allowlist-btn");
const wolAllBtn = document.getElementById("wol-all-btn");
const poweroffAllBtn = document.getElementById("poweroff-all-btn");
const selectionBar = document.getElementById("selection-bar");
const selectionCountEl = document.getElementById("selection-count");
const selPoweroffBtn = document.getElementById("sel-poweroff-btn");
const selWolBtn = document.getElementById("sel-wol-btn");
const selClearBtn = document.getElementById("sel-clear-btn");
const selectedHosts = new Set();

const SVG_SPEAKER_ON = `<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polygon points="11 5 6 9 2 9 2 15 6 15 11 19 11 5"></polygon><path d="M15.54 8.46a5 5 0 0 1 0 7.07"></path><path d="M19.07 4.93a10 10 0 0 1 0 14.14"></path></svg>`;
const SVG_SPEAKER_OFF = `<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polygon points="11 5 6 9 2 9 2 15 6 15 11 19 11 5"></polygon><line x1="23" y1="9" x2="17" y2="15"></line><line x1="17" y1="9" x2="23" y2="15"></line></svg>`;
const SVG_POWER = `<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M18.36 6.64a9 9 0 1 1-12.73 0"></path><line x1="12" y1="2" x2="12" y2="12"></line></svg>`;
const SVG_WOL = `<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polygon points="13 2 3 14 12 14 11 22 21 10 12 10 13 2"></polygon></svg>`;
const POWEROFF_HELPER = "/usr/share/cockpit/aula-vigia/poweroff-auth.py";

let toastTimer = null;
function showToast(msg, isError = false) {
  const el = document.getElementById("vigia-toast");
  if (!el) return;
  el.textContent = msg;
  el.classList.toggle("error", Boolean(isError));
  el.classList.add("is-visible");
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { el.classList.remove("is-visible"); }, 3800);
}

if (wolAllBtn) {
  wolAllBtn.innerHTML = `${SVG_WOL}<span>Encender todos</span>`;
  wolAllBtn.addEventListener("click", () => sendWol("ALL"));
}
if (poweroffAllBtn) {
  poweroffAllBtn.innerHTML = `${SVG_POWER}<span>Apagar todos</span>`;
}

function updateSelectionUI() {
  const n = selectedHosts.size;
  if (selectionBar) selectionBar.classList.toggle("is-hidden", n === 0);
  if (selectionCountEl) selectionCountEl.textContent = `${n} equipo${n === 1 ? "" : "s"} seleccionado${n === 1 ? "" : "s"}`;
  if (selPoweroffBtn) selPoweroffBtn.innerHTML = `${SVG_POWER}<span>Apagar seleccionados (${n})</span>`;
  if (selWolBtn) selWolBtn.innerHTML = `${SVG_WOL}<span>Encender seleccionados (${n})</span>`;
}

if (selPoweroffBtn) {
  selPoweroffBtn.addEventListener("click", () => {
    if (selectedHosts.size > 0) openPoweroffModal([...selectedHosts]);
  });
}
if (selWolBtn) {
  selWolBtn.addEventListener("click", () => {
    if (selectedHosts.size > 0) sendWol([...selectedHosts]);
  });
}
if (selClearBtn) {
  selClearBtn.addEventListener("click", () => {
    selectedHosts.clear();
    grid.querySelectorAll(".card.selected").forEach(c => c.classList.remove("selected"));
    grid.querySelectorAll(".host-chk").forEach(chk => { chk.checked = false; });
    updateSelectionUI();
  });
}

async function sendWol(target) {
  try {
    let payload;
    if (Array.isArray(target)) payload = { hosts: target };
    else if (target === "ALL") payload = { all: true };
    else payload = { host: target };
    const res = JSON.parse(await api.post("/api/wol", JSON.stringify(payload), {
      "Content-Type": "application/json"
    }));
    const n = (res.sent || []).length;
    if (target === "ALL" || Array.isArray(target)) {
      showToast(n > 0 ? `Wake-on-LAN enviado a ${n} equipo(s).` : "No hay direcciones MAC registradas aún (enciende cada PC al menos una vez).", n === 0);
    } else {
      showToast(n > 0 ? `Señal Wake-on-LAN enviada a ${target}.` : `No se conoce la MAC de ${target}.`, n === 0);
    }
  } catch {
    showToast("No se pudo enviar Wake-on-LAN.", true);
  }
}

let globalMuted = false;
let serverIpHint = "";

colsSelect.addEventListener("change", () => {
  grid.className = `grid cols-${colsSelect.value}`;
});

modeSelect.addEventListener("change", async () => {
  await api.post("/api/mode", JSON.stringify({ mode: modeSelect.value }), {
    "Content-Type": "application/json"
  });
  refresh();
});

speakersBtn.addEventListener("click", async () => {
  const nextMute = !globalMuted;
  await api.post("/api/speakers", JSON.stringify({ mute: nextMute }), {
    "Content-Type": "application/json"
  });
  refresh();
});

async function setHostMode(host, mode) {
  await api.post("/api/host-mode", JSON.stringify({ host, mode }), {
    "Content-Type": "application/json"
  });
  refresh();
}

async function setHostSpeakers(host, mute) {
  await api.post("/api/host-speakers", JSON.stringify({ host, mute }), {
    "Content-Type": "application/json"
  });
  refresh();
}

grid.addEventListener("click", (e) => {
  const chk = e.target.closest(".host-chk");
  if (chk) {
    const h = chk.dataset.host;
    if (chk.checked) selectedHosts.add(h);
    else selectedHosts.delete(h);
    const card = chk.closest(".card");
    if (card) card.classList.toggle("selected", chk.checked);
    updateSelectionUI();
    return;
  }
  const dotBtn = e.target.closest(".dot-btn");
  if (dotBtn) {
    setHostMode(dotBtn.dataset.host, dotBtn.dataset.mode);
    return;
  }
  const spkBtn = e.target.closest(".spk-btn");
  if (spkBtn) {
    const curMuted = spkBtn.dataset.muted === "1";
    setHostSpeakers(spkBtn.dataset.host, !curMuted);
    return;
  }
  const wolBtn = e.target.closest(".wol-btn");
  if (wolBtn && !wolBtn.disabled) {
    sendWol(wolBtn.dataset.host);
    return;
  }
  const pwrBtn = e.target.closest(".pwr-btn");
  if (pwrBtn && !pwrBtn.disabled) {
    openPoweroffModal(pwrBtn.dataset.host);
    return;
  }
  const screenEl = e.target.closest(".screen");
  if (screenEl) {
    const card = screenEl.closest(".card");
    const cardChk = card ? card.querySelector(".host-chk") : null;
    if (cardChk) {
      cardChk.checked = !cardChk.checked;
      const h = cardChk.dataset.host;
      if (cardChk.checked) selectedHosts.add(h);
      else selectedHosts.delete(h);
      card.classList.toggle("selected", cardChk.checked);
      updateSelectionUI();
    }
  }
});

async function loadImage(host, ts) {
  try {
    const b64 = await api.request({
      path: `/screens/${host}.jpg?t=${ts}`,
      method: "GET",
      body: "",
      binary: true
    });
    const bytes = new Uint8Array(b64);
    let bin = "";
    for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
    return `data:image/jpeg;base64,${btoa(bin)}`;
  } catch {
    return "";
  }
}

function updateGlobalButton(muted) {
  globalMuted = Boolean(muted);
  speakersBtn.classList.toggle("muted", globalMuted);
  speakersBtn.innerHTML = `${globalMuted ? SVG_SPEAKER_OFF : SVG_SPEAKER_ON}<span>${globalMuted ? "Activar parlantes" : "Silenciar parlantes"}</span>`;
  speakersBtn.dataset.muted = globalMuted ? "1" : "0";
}

async function init() {
  const cfg = JSON.parse(await api.get("/api/config"));
  serverIpHint = cfg.server_ip || "";
  document.getElementById("school-title").textContent = `${cfg.school} — Aula Vigía v2`;
  modeSelect.value = cfg.mode;
  updateGlobalButton(cfg.mute_speakers);
  refresh();
  setInterval(refresh, 4000);
}

async function refresh() {
  const data = JSON.parse(await api.get("/api/grid"));
  modeSelect.value = data.mode;
  updateGlobalButton(data.mute_speakers);
  const active = data.hosts.filter(h => h.online).length;
  document.getElementById("stats").textContent = `${active} / ${data.hosts.length} activos`;

  const cards = await Promise.all(data.hosts.map(async h => {
    const screenReady = h.screen_ready !== undefined ? Boolean(h.screen_ready) : Boolean(h.online);
    const isSddm = Boolean(h.online) && !screenReady;
    const src = screenReady ? await loadImage(h.host, h.ts) : "";
    const m = h.mode || data.mode;
    const hMuted = Boolean(h.mute_speakers);
    const statusLabel = screenReady ? (h.user || "En línea") : (isSddm ? "En login (SDDM)" : "Apagado");
    const screenFallback = isSddm ? "Pantalla de inicio (SDDM)" : "Sin señal";
    const isSelected = selectedHosts.has(h.host);
    return `
      <div class="card ${h.online ? "online" : ""} ${isSddm ? "state-sddm" : `mode-${m}`} ${isSelected ? "selected" : ""}">
        <div class="card-head">
          <input type="checkbox" class="host-chk" data-host="${h.host}" ${isSelected ? "checked" : ""} title="Seleccionar ${h.host}">
          <strong>${h.host}</strong>
          <div class="host-dots" title="Modo individual para ${h.host}">
            <button class="dot-btn green ${m === "normal" ? "active" : ""}" data-host="${h.host}" data-mode="normal" title="Clase Normal"></button>
            <button class="dot-btn yellow ${m === "exam" ? "active" : ""}" data-host="${h.host}" data-mode="exam" title="Modo Evaluación"></button>
            <button class="dot-btn red ${m === "attention" ? "active" : ""}" data-host="${h.host}" data-mode="attention" title="Atención al Tablero"></button>
          </div>
          <button type="button" class="spk-btn ${hMuted ? "muted" : ""}" data-host="${h.host}" data-muted="${hMuted ? "1" : "0"}" title="${hMuted ? "Activar parlantes" : "Silenciar parlantes"}">${hMuted ? SVG_SPEAKER_OFF : SVG_SPEAKER_ON}</button>
          ${h.online
            ? `<button type="button" class="pwr-btn" data-host="${h.host}" title="Apagar ${h.host}">${SVG_POWER}</button>`
            : `<button type="button" class="wol-btn" data-host="${h.host}" ${h.mac ? "" : "disabled"} title="${h.mac ? `Encender ${h.host} por Wake-on-LAN (${h.mac})` : `MAC de ${h.host} no registrada aún`}">${SVG_WOL}</button>`
          }
          <span class="${isSddm ? "status-sddm" : ""}">${statusLabel}</span>
        </div>
        <div class="screen ${isSddm ? "screen-sddm" : ""}">
          ${src ? `<img src="${src}" alt="${h.host}">` : screenFallback}
        </div>
      </div>`;
  }));
  grid.innerHTML = cards.join("");
}
init();

// --- Modal Sitios Evaluación (Lista Blanca Chrome) ---
const modal = document.createElement("div");
modal.id = "allowlist-modal";
modal.className = "modal-backdrop";
modal.innerHTML = `
  <div class="modal-card">
    <h3 class="modal-title">Sitios permitidos en Modo Evaluación</h3>
    <p class="modal-desc">Escribe un dominio o enlace por línea (ej. <code>forms.gle</code>, <code>docs.google.com</code> o la IP local del servidor). El resto de internet quedará bloqueado en Chrome.</p>
    <textarea id="allowlist-text" class="modal-textarea" rows="8"></textarea>
    <div class="modal-actions">
      <button type="button" id="allowlist-cancel" class="modal-btn">Cancelar</button>
      <button type="button" id="allowlist-save" class="modal-btn primary">Guardar lista</button>
    </div>
  </div>
`;
document.body.appendChild(modal);

allowBtn.addEventListener("click", async () => {
  try {
    const res = JSON.parse(await api.get("/api/allowlist"));
    document.getElementById("allowlist-text").value = (res.urls || []).join("\n");
  } catch {
    document.getElementById("allowlist-text").value = serverIpHint || "";
  }
  modal.classList.add("is-open");
});

document.getElementById("allowlist-cancel").addEventListener("click", () => {
  modal.classList.remove("is-open");
});

document.getElementById("allowlist-save").addEventListener("click", async () => {
  const rawLines = document.getElementById("allowlist-text").value.split(/\r?\n/);
  const urls = rawLines.map(s => s.trim()).filter(Boolean);
  await api.post("/api/allowlist", JSON.stringify({ urls }), {
    "Content-Type": "application/json"
  });
  modal.classList.remove("is-open");
  showToast("Lista blanca de evaluación guardada.");
});

// --- Modal Apagado Remoto (Confirmación obligatoria con contraseña administrativa) ---
let pendingPoweroffTarget = null;
let cachedAdminUser = "";

const powerModal = document.createElement("div");
powerModal.id = "poweroff-modal";
powerModal.className = "modal-backdrop";
powerModal.innerHTML = `
  <div class="modal-card modal-sm modal-danger">
    <h3 id="poweroff-title" class="modal-title danger-title">Confirmar apagado</h3>
    <p id="poweroff-desc" class="modal-desc"></p>
    <label for="poweroff-pass" id="poweroff-user-label" class="modal-label">Contraseña administrativa:</label>
    <input type="password" id="poweroff-pass" class="modal-input" autocomplete="current-password" placeholder="Escribe tu contraseña de administrador">
    <div id="poweroff-error" class="modal-error"></div>
    <div class="modal-actions">
      <button type="button" id="poweroff-cancel" class="modal-btn">Cancelar</button>
      <button type="button" id="poweroff-confirm" class="modal-btn danger">Confirmar apagado</button>
    </div>
  </div>
`;
document.body.appendChild(powerModal);

const powerTitleEl = document.getElementById("poweroff-title");
const powerDescEl = document.getElementById("poweroff-desc");
const powerUserLabelEl = document.getElementById("poweroff-user-label");
const powerPassEl = document.getElementById("poweroff-pass");
const powerErrEl = document.getElementById("poweroff-error");
const powerCancelBtn = document.getElementById("poweroff-cancel");
const powerConfirmBtn = document.getElementById("poweroff-confirm");

async function openPoweroffModal(target) {
  pendingPoweroffTarget = target;
  if (!cachedAdminUser) {
    try {
      const u = await cockpit.user();
      cachedAdminUser = (u && u.name) ? u.name : "";
    } catch {
      cachedAdminUser = "";
    }
  }
  const isAll = target === "ALL";
  const isBatch = Array.isArray(target);
  if (isAll) {
    powerTitleEl.textContent = "Apagar TODOS los equipos";
    powerDescEl.textContent = "Se enviará la orden de apagado a todos los equipos activos del laboratorio (se apagarán en ~5 segundos). Por seguridad, confirma nuevamente tu contraseña administrativa.";
  } else if (isBatch) {
    powerTitleEl.textContent = `Apagar ${target.length} equipo(s) seleccionado(s)`;
    powerDescEl.textContent = `Se enviará la orden de apagado a: ${target.join(", ")} (se apagarán en ~5 segundos). Por seguridad, confirma nuevamente tu contraseña administrativa.`;
  } else {
    powerTitleEl.textContent = `Apagar equipo ${target}`;
    powerDescEl.textContent = `Se enviará la orden de apagado al equipo ${target} (se apagará en ~5 segundos). Por seguridad, confirma nuevamente tu contraseña administrativa.`;
  }
  powerUserLabelEl.textContent = cachedAdminUser
    ? `Contraseña administrativa de "${cachedAdminUser}":`
    : "Contraseña administrativa:";
  powerPassEl.value = "";
  powerErrEl.classList.remove("is-visible");
  powerErrEl.textContent = "";
  powerConfirmBtn.disabled = false;
  powerConfirmBtn.textContent = "Confirmar apagado";
  powerModal.classList.add("is-open");
  setTimeout(() => powerPassEl.focus(), 30);
}

function closePoweroffModal() {
  powerModal.classList.remove("is-open");
  powerPassEl.value = "";
  pendingPoweroffTarget = null;
}

async function submitPoweroff() {
  if (!pendingPoweroffTarget) return;
  const password = powerPassEl.value;
  if (!password) {
    powerErrEl.textContent = "Debes escribir la contraseña administrativa.";
    powerErrEl.classList.add("is-visible");
    powerPassEl.focus();
    return;
  }

  const target = pendingPoweroffTarget;
  powerErrEl.classList.remove("is-visible");
  powerConfirmBtn.disabled = true;
  powerConfirmBtn.textContent = "Verificando...";

  try {
    const targetArg = Array.isArray(target) ? target.join(",") : target;
    const args = ["python3", POWEROFF_HELPER, targetArg];
    if (cachedAdminUser) args.push(cachedAdminUser);
    const proc = cockpit.spawn(args, { superuser: "require", err: "message" });
    proc.input(`${password}\n`, false);
    const out = await proc;
    const res = JSON.parse(out.trim());
    if (res && res.ok) {
      closePoweroffModal();
      if (Array.isArray(target)) {
        selectedHosts.clear();
        grid.querySelectorAll(".card.selected").forEach(c => c.classList.remove("selected"));
        grid.querySelectorAll(".host-chk").forEach(chk => { chk.checked = false; });
        updateSelectionUI();
      }
      const label = target === "ALL"
        ? "todos los equipos activos"
        : (Array.isArray(target) ? `${target.length} equipo(s) seleccionado(s)` : target);
      showToast(`Orden de apagado enviada a ${label} (se apagará en ~5s).`);
    } else {
      powerErrEl.textContent = (res && res.error) ? res.error : "No se pudo autorizar el apagado.";
      powerErrEl.classList.add("is-visible");
      powerPassEl.value = "";
      powerPassEl.focus();
    }
  } catch (err) {
    let msg = "Contraseña administrativa incorrecta o sin acceso administrativo en Cockpit.";
    if (err && typeof err.message === "string" && err.message.trim()) {
      try {
        const parsed = JSON.parse(err.message.trim());
        if (parsed && parsed.error) msg = parsed.error;
      } catch {
        if (err.problem === "access-denied") {
          msg = "Activa 'Acceso administrativo' arriba en Cockpit antes de apagar equipos.";
        }
      }
    }
    powerErrEl.textContent = msg;
    powerErrEl.classList.add("is-visible");
    powerPassEl.value = "";
    powerPassEl.focus();
  } finally {
    powerConfirmBtn.disabled = false;
    powerConfirmBtn.textContent = "Confirmar apagado";
  }
}

poweroffAllBtn.addEventListener("click", () => openPoweroffModal("ALL"));
powerCancelBtn.addEventListener("click", closePoweroffModal);
powerConfirmBtn.addEventListener("click", submitPoweroff);
powerPassEl.addEventListener("keydown", (e) => {
  if (e.key === "Enter") {
    e.preventDefault();
    submitPoweroff();
  } else if (e.key === "Escape") {
    e.preventDefault();
    closePoweroffModal();
  }
});
