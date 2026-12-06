const BACKEND = "/usr/share/cockpit/aula-ad/backend.py";
let state = null;
let selectedUsers = new Set();
let lastBulkCreds = [];
let toastTimer = null;

function esc(s) {
  return String(s ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

function showToast(msg, isError = false) {
  const el = document.getElementById("toast");
  if (!el) return;
  el.textContent = msg;
  el.classList.toggle("error", Boolean(isError));
  el.classList.add("is-visible");
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => el.classList.remove("is-visible"), 4600);
}

function callBackend(action, payload = null) {
  return new Promise((resolve, reject) => {
    let outBuf = "";
    const proc = cockpit.spawn(["python3", BACKEND, action], { superuser: "require", err: "out" });
    proc.stream(chunk => {
      outBuf += chunk;
    });
    if (payload !== null) {
      proc.input(JSON.stringify(payload), false);
    }
    proc.then(
      out => {
        const raw = (outBuf || out || "").trim();
        let data;
        try {
          data = JSON.parse(raw);
        } catch {
          reject(new Error(raw || "Respuesta inesperada del backend"));
          return;
        }
        if (!data.ok) {
          reject(new Error(data.error || "Error desconocido"));
          return;
        }
        resolve(data);
      },
      (err, data) => {
        const raw = (
          outBuf ||
          (typeof data === "string" ? data : "") ||
          (err && (err.message || err.problem || String(err))) ||
          "Error de ejecución"
        ).trim();
        try {
          const parsed = JSON.parse(raw);
          if (parsed && parsed.error) {
            reject(new Error(parsed.error));
            return;
          }
        } catch {
          // respuesta en texto plano
        }
        reject(new Error(raw));
      }
    );
  });
}

function showAdminBanner() {
  document.getElementById("admin_banner").classList.remove("is-hidden");
  document.getElementById("main_content").classList.add("is-hidden");
  const badge = document.getElementById("domain_badge");
  badge.textContent = "Sin privilegios admin";
  badge.className = "badge warn";
}

function openModal(title, bodyHtml, footHtml) {
  document.getElementById("modal_title").textContent = title;
  document.getElementById("modal_body").innerHTML =
    `<div id="modal_err" class="err-box is-hidden"></div>${bodyHtml}`;
  document.getElementById("modal_foot").innerHTML = footHtml;
  document.getElementById("modal_backdrop").classList.remove("is-hidden");
}

function showModalError(msg) {
  const el = document.getElementById("modal_err");
  if (el) {
    el.textContent = msg;
    el.classList.remove("is-hidden");
    el.scrollIntoView({ block: "nearest", behavior: "smooth" });
  }
  showToast(msg, true);
}

function clearModalError() {
  const el = document.getElementById("modal_err");
  if (el) {
    el.textContent = "";
    el.classList.add("is-hidden");
  }
}

function closeModal() {
  document.getElementById("modal_backdrop").classList.add("is-hidden");
}

function downloadCsv(filename, rows) {
  const lines = rows.map(r => r.map(v => {
    const s = String(v ?? "");
    return /[;"\n\r,]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
  }).join(";"));
  const blob = new Blob(["\uFEFF" + lines.join("\r\n")], { type: "text/csv;charset=utf-8;" });
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

function ouOptionsHtml(selectedRel = "", includeDefaultUsers = true, includeRootLabel = null) {
  let html = "";
  if (includeRootLabel !== null) {
    html += `<option value="" ${selectedRel === "" ? "selected" : ""}>${esc(includeRootLabel)}</option>`;
  } else if (includeDefaultUsers) {
    html += `<option value="" ${!selectedRel || selectedRel === "CN=Users" ? "selected" : ""}>CN=Users (por defecto)</option>`;
  }
  (state?.ous || []).forEach(o => {
    if (o.protected) return;
    const indent = "\u00A0\u00A0".repeat(o.depth);
    const sel = o.rel_dn.toLowerCase() === String(selectedRel || "").toLowerCase() ? "selected" : "";
    html += `<option value="${esc(o.rel_dn)}" ${sel}>${indent}${esc(o.name)} (${esc(o.rel_dn)})</option>`;
  });
  return html;
}

function nonSystemGroups() {
  return (state?.groups || []).filter(g => !g.is_system && g.name.toLowerCase() !== "domain users");
}

function labComputers() {
  return (state?.computers || []).filter(c => !c.is_dc);
}

// ============================================================================
// RENDERIZADO PRINCIPAL
// ============================================================================
function renderAll() {
  if (!state) return;
  document.getElementById("admin_banner").classList.add("is-hidden");
  document.getElementById("main_content").classList.remove("is-hidden");

  const dBadge = document.getElementById("domain_badge");
  dBadge.textContent = (state.domain || "Sin dominio").toUpperCase();
  dBadge.className = state.sam_ready ? "badge ok" : "badge err";

  const sBadge = document.getElementById("samba_badge");
  sBadge.textContent = state.samba_active ? "Samba AD activo" : "Samba AD detenido";
  sBadge.className = state.samba_active ? "badge ok" : "badge err";

  const pp = state.password_policy || {};
  const maxAgeTxt = Number(pp.max_pwd_age) === 0 ? "No vencen" : `${pp.max_pwd_age} días`;
  const lockTxt = Number(pp.lockout_threshold || 0) === 0 ? "Sin bloqueo" : `${pp.lockout_threshold} intentos`;
  const profBadge = pp.profile === "school"
    ? `<span class="badge ok">🎒 Perfil Escolar</span>`
    : pp.profile === "strict"
      ? `<span class="badge warn">🏢 Perfil Estricto</span>`
      : `<span class="badge">⚙️ Personalizada</span>`;
  document.getElementById("policy_bar").innerHTML = `
    <span>🔐 <strong>Política AD:</strong></span>
    ${profBadge}
    <span>Mín. <strong>${esc(pp.min_length)}</strong> car.</span>
    <span>Complejidad: <strong>${pp.complexity === "on" ? "Activa" : "Desactivada (sencillas)"}</strong></span>
    <span>Vigencia: <strong>${esc(maxAgeTxt)}</strong></span>
    <span>Bloqueo: <strong>${esc(lockTxt)}</strong></span>
  `;

  document.getElementById("cnt_users").textContent = String((state.users || []).length);
  document.getElementById("cnt_groups").textContent = String(nonSystemGroups().length);
  document.getElementById("cnt_ous").textContent = String((state.ous || []).length);
  document.getElementById("cnt_computers").textContent = String((state.computers || []).length);

  populateSelects();
  renderUsersTable();
  renderGroupsTable();
  renderOusTable();
  renderComputersTable();
}

function populateSelects() {
  const prevOu = document.getElementById("u_filter_ou").value;
  document.getElementById("u_filter_ou").innerHTML =
    `<option value="">Todas las OUs</option><option value="CN=Users">CN=Users (por defecto)</option>` +
    (state.ous || []).map(o => `<option value="${esc(o.rel_dn)}">${"\u00A0\u00A0".repeat(o.depth)}${esc(o.name)}</option>`).join("");
  document.getElementById("u_filter_ou").value = prevOu;

  const prevGrp = document.getElementById("u_filter_group").value;
  document.getElementById("u_filter_group").innerHTML =
    `<option value="">Todos los grupos</option>` +
    nonSystemGroups().map(g => `<option value="${esc(g.name)}">${esc(g.name)}</option>`).join("");
  document.getElementById("u_filter_group").value = prevGrp;

  const prevBulkOu = document.getElementById("bulk_default_ou").value;
  document.getElementById("bulk_default_ou").innerHTML = ouOptionsHtml(prevBulkOu, true);

  const prevBulkGrp = document.getElementById("bulk_default_group").value;
  document.getElementById("bulk_default_group").innerHTML =
    `<option value="">Ninguno adicional</option>` +
    nonSystemGroups().map(g => `<option value="${esc(g.name)}">${esc(g.name)}</option>`).join("");
  document.getElementById("bulk_default_group").value = prevBulkGrp;

  const prevGou = document.getElementById("g_new_ou").value || "OU=Grupos";
  document.getElementById("g_new_ou").innerHTML = ouOptionsHtml(prevGou, true);

  const prevParent = document.getElementById("ou_new_parent").value;
  document.getElementById("ou_new_parent").innerHTML = ouOptionsHtml(prevParent, false, "Raíz del dominio");
}

// ============================================================================
// TAB 1: USUARIOS
// ============================================================================
function getFilteredUsers() {
  const q = (document.getElementById("u_search").value || "").trim().toLowerCase();
  const fOu = document.getElementById("u_filter_ou").value.toLowerCase();
  const fGrp = document.getElementById("u_filter_group").value.toLowerCase();
  const fSt = document.getElementById("u_filter_status").value;

  return (state?.users || []).filter(u => {
    if (q) {
      const hay = `${u.username} ${u.display_name} ${u.given_name} ${u.surname} ${(u.workstations || []).join(" ")} ${(u.groups || []).join(" ")}`.toLowerCase();
      if (!hay.includes(q)) return false;
    }
    if (fOu && (u.ou_rel || "").toLowerCase() !== fOu) return false;
    if (fGrp && !(u.groups || []).some(g => g.toLowerCase() === fGrp)) return false;
    if (fSt === "enabled" && !u.enabled) return false;
    if (fSt === "disabled" && u.enabled) return false;
    if (fSt === "restricted" && !(u.workstations && u.workstations.length)) return false;
    if (fSt === "unrestricted" && u.workstations && u.workstations.length) return false;
    return true;
  });
}

function updateBatchBar() {
  const bar = document.getElementById("batch_bar");
  const n = selectedUsers.size;
  document.getElementById("batch_count").textContent = `${n} seleccionado${n === 1 ? "" : "s"}`;
  bar.classList.toggle("is-hidden", n === 0);
}

function renderUsersTable() {
  const tbody = document.getElementById("users_tbody");
  const list = getFilteredUsers();
  const validSet = new Set((state?.users || []).map(u => u.username));
  selectedUsers.forEach(u => { if (!validSet.has(u)) selectedUsers.delete(u); });
  updateBatchBar();

  if (!list.length) {
    tbody.innerHTML = `<tr><td colspan="7" class="empty">No hay usuarios que coincidan con el filtro.</td></tr>`;
    return;
  }

  tbody.innerHTML = "";
  list.forEach(u => {
    const tr = document.createElement("tr");
    const wsHtml = (u.workstations && u.workstations.length)
      ? u.workstations.map(w => `<span class="pill info">💻 ${esc(w)}</span>`).join("")
      : `<span class="pill muted">🌐 Cualquiera</span>`;
    const grpHtml = (u.groups && u.groups.length)
      ? u.groups.slice(0, 4).map(g => `<span class="pill muted">${esc(g)}</span>`).join("") +
        (u.groups.length > 4 ? `<span class="pill muted">+${u.groups.length - 4}</span>` : "")
      : `<span class="user-sub">—</span>`;
    const stPill = u.enabled
      ? `<span class="pill ok">Activo</span>`
      : `<span class="pill warn">Deshabilitado</span>`;
    const protTag = u.protected ? ` <span class="pill warn" title="Cuenta protegida del sistema">Sistema</span>` : "";

    tr.innerHTML = `
      <td class="col-chk">${u.protected ? "" : `<input type="checkbox" class="u-chk" data-u="${esc(u.username)}" ${selectedUsers.has(u.username) ? "checked" : ""}>`}</td>
      <td>
        <div class="user-main">${esc(u.username)}${protTag}</div>
        <div class="user-sub">${esc(u.display_name || "")}</div>
      </td>
      <td><code>${esc(u.ou_rel || "CN=Users")}</code></td>
      <td>${grpHtml}</td>
      <td>${wsHtml}</td>
      <td>${stPill}</td>
      <td>
        <div class="row-actions">
          <button class="btn sm act-edit" type="button">Editar</button>
          <button class="btn sm act-pwd" type="button">Clave</button>
          ${u.protected ? "" : `<button class="btn sm act-toggle" type="button">${u.enabled ? "Deshab." : "Activar"}</button>`}
          ${u.protected ? "" : `<button class="btn sm danger act-del" type="button">Borrar</button>`}
        </div>
      </td>
    `;

    const chk = tr.querySelector(".u-chk");
    if (chk) {
      chk.addEventListener("change", () => {
        if (chk.checked) selectedUsers.add(u.username);
        else selectedUsers.delete(u.username);
        updateBatchBar();
      });
    }
    tr.querySelector(".act-edit").addEventListener("click", () => openUserModal(u));
    tr.querySelector(".act-pwd").addEventListener("click", () => openResetPwdModal(u));
    const btnTog = tr.querySelector(".act-toggle");
    if (btnTog) {
      btnTog.addEventListener("click", async () => {
        try {
          const res = await callBackend("set-enabled", { username: u.username, enabled: !u.enabled });
          showToast(res.message);
          await loadState();
        } catch (err) {
          showToast(err.message, true);
        }
      });
    }
    const btnDel = tr.querySelector(".act-del");
    if (btnDel) {
      btnDel.addEventListener("click", () => openConfirmDeleteUser(u));
    }
    tbody.appendChild(tr);
  });
}

function buildWorkstationPickerHtml(selectedWs = []) {
  const set = new Set((selectedWs || []).map(w => w.toUpperCase()));
  const pcs = labComputers();
  const chips = pcs.map(c => {
    const nm = c.name.toUpperCase();
    const isSel = set.has(nm);
    return `<label class="chip ${isSel ? "selected" : ""}"><input type="checkbox" class="ws-chip" value="${esc(nm)}" ${isSel ? "checked" : ""}> 💻 ${esc(nm)}</label>`;
  }).join("");
  const extraManual = (selectedWs || []).filter(w => !pcs.some(c => c.name.toUpperCase() === w.toUpperCase()));
  return `
    <div>
      <div class="card-head-row" style="margin-bottom:6px;">
        <span style="font-size:0.82rem;color:#cbd5e1;">Estaciones permitidas (<code>userWorkstations</code>)</span>
        <button id="m_ws_clear" class="btn sm" type="button">🌐 Permitir cualquiera</button>
      </div>
      ${pcs.length ? `<div class="chip-grid" id="m_ws_chips">${chips}</div>` : `<p class="hint">Aún no hay equipos clientes registrados en AD; escribe el nombre manualmente abajo.</p>`}
      <label style="margin-top:6px;">Estaciones adicionales (separadas por coma, vacío = cualquier PC)
        <input id="m_ws_manual" type="text" value="${esc(extraManual.join(", "))}" placeholder="Ej. LAB-05 o LAB-05, LAB-06">
      </label>
    </div>
  `;
}

function collectWorkstationsFromModal() {
  const out = [];
  document.querySelectorAll(".ws-chip:checked").forEach(el => out.push(el.value));
  const manual = (document.getElementById("m_ws_manual")?.value || "").trim();
  if (manual) out.push(...manual.split(/[,;|\s]+/).filter(Boolean));
  return [...new Set(out.map(x => x.toUpperCase()))];
}

function wireChipStyling() {
  document.querySelectorAll(".chip input[type='checkbox']").forEach(inp => {
    inp.addEventListener("change", () => inp.closest(".chip").classList.toggle("selected", inp.checked));
  });
  const btnClr = document.getElementById("m_ws_clear");
  if (btnClr) {
    btnClr.addEventListener("click", () => {
      document.querySelectorAll(".ws-chip").forEach(el => {
        el.checked = false;
        el.closest(".chip").classList.remove("selected");
      });
      const man = document.getElementById("m_ws_manual");
      if (man) man.value = "";
    });
  }
}

function openUserModal(user = null) {
  const isEdit = Boolean(user);
  const grps = nonSystemGroups();
  const userGrpSet = new Set((user?.groups || []).map(g => g.toLowerCase()));
  const grpChips = grps.map(g => {
    const chk = userGrpSet.has(g.name.toLowerCase());
    return `<label class="chip ${chk ? "selected" : ""}"><input type="checkbox" class="grp-chip" value="${esc(g.name)}" ${chk ? "checked" : ""}> ${esc(g.name)}</label>`;
  }).join("");

  const body = `
    <div class="form-row">
      <label>Nombre
        <input id="m_given" type="text" value="${esc(user?.given_name || "")}" placeholder="Ej. María">
      </label>
      <label>Apellido
        <input id="m_surname" type="text" value="${esc(user?.surname || "")}" placeholder="Ej. Peña">
      </label>
    </div>
    <div class="form-row">
      <label>Usuario de inicio de sesión (sAMAccountName)
        <input id="m_user" type="text" value="${esc(user?.username || "")}" ${isEdit ? "disabled" : ""} placeholder="Ej. m.pena">
      </label>
      <label>Unidad Organizativa (OU)
        <select id="m_ou">${ouOptionsHtml(user?.ou_rel || "", true)}</select>
      </label>
    </div>
    ${isEdit ? "" : `
      <div class="form-row">
        <label>Contraseña inicial
          <input id="m_pw" type="password" placeholder="${state?.password_policy?.complexity === "off" ? "Ej. mesa o luna24 (vacía = generar fácil)" : "Déjala vacía para generar una segura"}">
        </label>
        <div class="checks-row" style="align-items:center;">
          <label class="chk-inline"><input id="m_show_pw" type="checkbox"> Mostrar</label>
          <label class="chk-inline"><input id="m_auto_pw" type="checkbox"> Generar aleatoria</label>
          <label class="chk-inline"><input id="m_no_exp" type="checkbox" checked> No vence</label>
          <label class="chk-inline"><input id="m_must_chg" type="checkbox"> Cambiar al entrar</label>
        </div>
      </div>
    `}
    <div class="form-row">
      <label>Correo (opcional)
        <input id="m_mail" type="text" value="${esc(user?.mail || "")}" placeholder="usuario@colegio.edu">
      </label>
      <label>Descripción / Grado (opcional)
        <input id="m_desc" type="text" value="${esc(user?.description || "")}" placeholder="Ej. Estudiante 10A">
      </label>
    </div>
    <div>
      <div style="font-size:0.82rem;color:#cbd5e1;margin-bottom:6px;">Grupos del dominio</div>
      <div class="chip-grid">${grpChips || `<span class="hint">No hay grupos personalizados aún.</span>`}</div>
    </div>
    ${buildWorkstationPickerHtml(user?.workstations || [])}
  `;

  openModal(
    isEdit ? `Editar usuario: ${user.username}` : "Crear nuevo usuario de Active Directory",
    body,
    `<button class="btn" id="m_cancel" type="button">Cancelar</button>
     <button class="btn primary" id="m_save" type="button">${isEdit ? "Guardar cambios" : "Crear usuario"}</button>`
  );
  wireChipStyling();
  const showPwChk = document.getElementById("m_show_pw");
  if (showPwChk) {
    showPwChk.addEventListener("change", () => {
      document.getElementById("m_pw").type = showPwChk.checked ? "text" : "password";
    });
  }

  document.getElementById("m_cancel").addEventListener("click", closeModal);
  document.getElementById("m_save").addEventListener("click", async () => {
    const btn = document.getElementById("m_save");
    clearModalError();
    btn.disabled = true;
    try {
      const groups = [...document.querySelectorAll(".grp-chip:checked")].map(el => el.value);
      const workstations = collectWorkstationsFromModal();
      if (isEdit) {
        const res = await callBackend("update-user", {
          username: user.username,
          given_name: document.getElementById("m_given").value.trim(),
          surname: document.getElementById("m_surname").value.trim(),
          mail: document.getElementById("m_mail").value.trim(),
          description: document.getElementById("m_desc").value.trim(),
          ou_rel: document.getElementById("m_ou").value,
          groups,
          workstations,
        });
        closeModal();
        showToast(res.message);
        await loadState();
      } else {
        const pw = document.getElementById("m_pw").value;
        const autoPw = document.getElementById("m_auto_pw").checked || !pw;
        const res = await callBackend("create-user", {
          username: document.getElementById("m_user").value.trim(),
          given_name: document.getElementById("m_given").value.trim(),
          surname: document.getElementById("m_surname").value.trim(),
          password: pw,
          auto_password: autoPw,
          no_expiry: document.getElementById("m_no_exp").checked,
          must_change: document.getElementById("m_must_chg").checked,
          mail: document.getElementById("m_mail").value.trim(),
          description: document.getElementById("m_desc").value.trim(),
          ou_rel: document.getElementById("m_ou").value,
          groups,
          workstations,
        });
        await loadState();
        if (autoPw && res.user?.password) {
          openModal(
            "✔ Usuario creado",
            `<div class="cred-box">
               <div>Usuario: <code>${esc(res.user.username)}</code></div>
               <div style="margin-top:6px;">Contraseña generada: <code>${esc(res.user.password)}</code></div>
               <div style="margin-top:6px;">Estación: <strong>${esc((res.user.workstations || []).join(", ") || "Cualquiera")}</strong></div>
             </div>
             <p class="hint">Anótala ahora; por seguridad no se guarda en texto plano.</p>`,
            `<button class="btn primary" id="m_ok_close" type="button">Entendido</button>`
          );
          document.getElementById("m_ok_close").addEventListener("click", closeModal);
        } else {
          closeModal();
          showToast(res.message);
        }
      }
    } catch (err) {
      showModalError(err.message);
      btn.disabled = false;
    }
  });
}

function openResetPwdModal(user) {
  const isSimple = state?.password_policy?.complexity === "off";
  openModal(
    `Resetear contraseña: ${user.username}`,
    `<div class="form-row">
       <label>Nueva contraseña (déjala vacía para generar ${isSimple ? "una fácil" : "una aleatoria"})
         <input id="rp_pw" type="password" placeholder="${isSimple ? "Ej. mesa o sol24" : "Ej. Estud2026*"}">
       </label>
     </div>
     <div class="checks-row">
       <label class="chk-inline"><input id="rp_show" type="checkbox"> Mostrar clave</label>
       <label class="chk-inline"><input id="rp_auto" type="checkbox"> Generar ${isSimple ? "clave sencilla" : "aleatoria segura"}</label>
       <label class="chk-inline"><input id="rp_no_exp" type="checkbox" checked> No vence</label>
       <label class="chk-inline"><input id="rp_must" type="checkbox"> Pedir cambio al entrar</label>
     </div>`,
    `<button class="btn" id="m_cancel" type="button">Cancelar</button>
     <button class="btn primary" id="rp_save" type="button">Actualizar contraseña</button>`
  );
  document.getElementById("rp_show").addEventListener("change", e => {
    document.getElementById("rp_pw").type = e.target.checked ? "text" : "password";
  });
  document.getElementById("m_cancel").addEventListener("click", closeModal);
  document.getElementById("rp_save").addEventListener("click", async () => {
    const btn = document.getElementById("rp_save");
    btn.disabled = true;
    try {
      const pw = document.getElementById("rp_pw").value;
      const autoPw = document.getElementById("rp_auto").checked || !pw;
      const res = await callBackend("reset-password", {
        username: user.username,
        password: pw,
        auto_password: autoPw,
        no_expiry: document.getElementById("rp_no_exp").checked,
        must_change: document.getElementById("rp_must").checked,
      });
      if (autoPw && res.password) {
        openModal(
          "✔ Contraseña actualizada",
          `<div class="cred-box">Usuario: <code>${esc(user.username)}</code><br>Nueva clave: <code>${esc(res.password)}</code></div>`,
          `<button class="btn primary" id="m_ok_close" type="button">Listo</button>`
        );
        document.getElementById("m_ok_close").addEventListener("click", closeModal);
      } else {
        closeModal();
        showToast(res.message);
      }
    } catch (err) {
      showModalError(err.message);
      btn.disabled = false;
    }
  });
}

function openConfirmDeleteUser(user) {
  openModal(
    `Eliminar usuario: ${user.username}`,
    `<div class="warn-box">¿Seguro que deseas eliminar permanentemente a <strong>${esc(user.username)}</strong> (${esc(user.display_name)}) del dominio Active Directory? Esta acción no se puede deshacer.</div>`,
    `<button class="btn" id="m_cancel" type="button">Cancelar</button>
     <button class="btn danger" id="m_del_go" type="button">Eliminar definitivamente</button>`
  );
  document.getElementById("m_cancel").addEventListener("click", closeModal);
  document.getElementById("m_del_go").addEventListener("click", async () => {
    try {
      const res = await callBackend("delete-user", { username: user.username });
      selectedUsers.delete(user.username);
      closeModal();
      showToast(res.message);
      await loadState();
    } catch (err) {
      showToast(err.message, true);
    }
  });
}

// ============================================================================
// ACCIONES EN LOTE SOBRE USUARIOS SELECCIONADOS
// ============================================================================
function runBatchOp(op) {
  const usernames = [...selectedUsers];
  if (!usernames.length) return;

  if (op === "enable" || op === "disable" || op === "delete") {
    const label = op === "enable" ? "activar" : (op === "disable" ? "deshabilitar" : "ELIMINAR PERMANENTEMENTE");
    openModal(
      `Acción en lote (${usernames.length} usuarios)`,
      `<div class="warn-box">Vas a <strong>${label}</strong> a ${usernames.length} usuarios: <code>${esc(usernames.slice(0, 12).join(", "))}${usernames.length > 12 ? "..." : ""}</code></div>`,
      `<button class="btn" id="m_cancel" type="button">Cancelar</button>
       <button class="btn ${op === "delete" ? "danger" : "primary"}" id="b_go" type="button">Confirmar</button>`
    );
    document.getElementById("m_cancel").addEventListener("click", closeModal);
    document.getElementById("b_go").addEventListener("click", async () => {
      try {
        const res = await callBackend("batch-action", { op, usernames });
        if (op === "delete") selectedUsers.clear();
        closeModal();
        showToast(res.message, res.errors && res.errors.length > 0);
        await loadState();
      } catch (err) {
        showToast(err.message, true);
      }
    });
    return;
  }

  if (op === "move_ou") {
    openModal(
      `Mover ${usernames.length} usuarios de OU`,
      `<label>OU destino<select id="b_ou">${ouOptionsHtml("", true)}</select></label>`,
      `<button class="btn" id="m_cancel" type="button">Cancelar</button>
       <button class="btn primary" id="b_go" type="button">Mover ahora</button>`
    );
    document.getElementById("m_cancel").addEventListener("click", closeModal);
    document.getElementById("b_go").addEventListener("click", async () => {
      try {
        const res = await callBackend("batch-action", { op, usernames, ou_rel: document.getElementById("b_ou").value });
        closeModal();
        showToast(res.message, res.errors && res.errors.length > 0);
        await loadState();
      } catch (err) {
        showToast(err.message, true);
      }
    });
    return;
  }

  if (op === "add_group" || op === "remove_group") {
    const opts = nonSystemGroups().map(g => `<option value="${esc(g.name)}">${esc(g.name)}</option>`).join("");
    openModal(
      `${op === "add_group" ? "Agregar" : "Quitar"} grupo a ${usernames.length} usuarios`,
      `<label>Grupo<select id="b_grp">${opts}</select></label>`,
      `<button class="btn" id="m_cancel" type="button">Cancelar</button>
       <button class="btn primary" id="b_go" type="button">Aplicar</button>`
    );
    document.getElementById("m_cancel").addEventListener("click", closeModal);
    document.getElementById("b_go").addEventListener("click", async () => {
      try {
        const res = await callBackend("batch-action", { op, usernames, group: document.getElementById("b_grp").value });
        closeModal();
        showToast(res.message, res.errors && res.errors.length > 0);
        await loadState();
      } catch (err) {
        showToast(err.message, true);
      }
    });
    return;
  }

  if (op === "set_workstations") {
    openModal(
      `Asignar estación a ${usernames.length} usuarios`,
      buildWorkstationPickerHtml([]),
      `<button class="btn" id="m_cancel" type="button">Cancelar</button>
       <button class="btn primary" id="b_go" type="button">Aplicar estación</button>`
    );
    wireChipStyling();
    document.getElementById("m_cancel").addEventListener("click", closeModal);
    document.getElementById("b_go").addEventListener("click", async () => {
      try {
        const res = await callBackend("batch-action", { op, usernames, workstations: collectWorkstationsFromModal() });
        closeModal();
        showToast(res.message, res.errors && res.errors.length > 0);
        await loadState();
      } catch (err) {
        showToast(err.message, true);
      }
    });
    return;
  }

  if (op === "reset_password") {
    openModal(
      `Cambiar contraseña a ${usernames.length} usuarios`,
      `<label>Nueva clave común (déjala vacía para generar una distinta a cada usuario)
         <input id="b_pw" type="password" placeholder="Vacío = aleatoria individual">
       </label>
       <label class="chk-inline"><input id="b_must" type="checkbox"> Pedir cambio al primer inicio</label>`,
      `<button class="btn" id="m_cancel" type="button">Cancelar</button>
       <button class="btn primary" id="b_go" type="button">Aplicar claves</button>`
    );
    document.getElementById("m_cancel").addEventListener("click", closeModal);
    document.getElementById("b_go").addEventListener("click", async () => {
      try {
        const pw = document.getElementById("b_pw").value;
        const res = await callBackend("batch-action", {
          op,
          usernames,
          password: pw,
          auto_password: !pw,
          must_change: document.getElementById("b_must").checked,
        });
        closeModal();
        showToast(res.message, res.errors && res.errors.length > 0);
        if (res.credentials && res.credentials.length) {
          downloadCsv("claves-actualizadas-ad.csv", [["usuario", "nueva_clave"], ...res.credentials.map(c => [c.username, c.password])]);
        }
      } catch (err) {
        showToast(err.message, true);
      }
    });
  }
}

// ============================================================================
// TAB 2: IMPORTACIÓN EN LOTE
// ============================================================================
function collectBulkPayload() {
  const defGrp = document.getElementById("bulk_default_group").value;
  return {
    csv_text: document.getElementById("bulk_text").value,
    default_ou: document.getElementById("bulk_default_ou").value,
    default_groups: defGrp ? [defGrp] : [],
    password_mode: document.getElementById("bulk_pw_mode").value,
    common_password: document.getElementById("bulk_common_pw").value.trim(),
    existing_mode: document.getElementById("bulk_existing_mode").value,
    auto_create_missing: document.getElementById("bulk_auto_create").checked,
    no_expiry: document.getElementById("bulk_no_expiry").checked,
    must_change: document.getElementById("bulk_must_change").checked,
  };
}

async function previewBulk() {
  const payload = collectBulkPayload();
  if (!payload.csv_text.trim()) {
    showToast("Pega filas de Excel o carga un archivo CSV primero.", true);
    return;
  }
  try {
    const res = await callBackend("preview-bulk", payload);
    const s = res.summary || {};
    const sumEl = document.getElementById("bulk_summary");
    sumEl.innerHTML = `
      <span>Total filas: <strong>${s.total || 0}</strong></span>
      <span class="pill ok">Crear: ${s.create || 0}</span>
      <span class="pill info">Actualizar: ${s.update || 0}</span>
      <span class="pill muted">Omitir: ${s.skip || 0}</span>
      <span class="pill err">Errores: ${s.error || 0}</span>
    `;
    sumEl.classList.remove("is-hidden");

    const tbody = document.getElementById("bulk_preview_tbody");
    tbody.innerHTML = "";
    (res.rows || []).forEach(r => {
      const tr = document.createElement("tr");
      const badgeMap = {
        create: `<span class="pill ok">CREAR</span>`,
        update: `<span class="pill info">ACTUALIZAR</span>`,
        skip: `<span class="pill muted">OMITIR</span>`,
        error: `<span class="pill err">ERROR</span>`,
      };
      tr.innerHTML = `
        <td>${r.row}</td>
        <td>${badgeMap[r.status] || esc(r.status)}</td>
        <td><code>${esc(r.username)}</code></td>
        <td>${esc(r.display_name)}</td>
        <td>${esc(r.pw_source)}</td>
        <td><code>${esc(r.ou_rel)}</code></td>
        <td>${esc((r.groups || []).join(", ") || "—")}</td>
        <td>${esc((r.workstations || []).join(", ") || "Cualquiera")}</td>
        <td style="color:${r.status === "error" ? "#fca5a5" : "#94a3b8"}">${esc((r.errors || []).join("; ") || "OK")}</td>
      `;
      tbody.appendChild(tr);
    });
    document.getElementById("bulk_preview_wrap").classList.remove("is-hidden");
    document.getElementById("btn_bulk_run").disabled = ((s.create || 0) + (s.update || 0)) === 0;
  } catch (err) {
    showToast(err.message, true);
  }
}

async function executeBulk() {
  const btn = document.getElementById("btn_bulk_run");
  btn.disabled = true;
  btn.textContent = "⏳ Procesando lote...";
  let keepDisabled = false;
  try {
    const res = await callBackend("bulk-users", collectBulkPayload());
    lastBulkCreds = res.created || [];
    const dlBtn = document.getElementById("btn_bulk_dl_creds");
    dlBtn.classList.toggle("is-hidden", lastBulkCreds.length === 0);

    const failedCount = (res.failed || []).length;
    const failLines = (res.failed || []).map(f => `Fila ${f.row} (${f.username}): ${f.error}`).join(" | ");
    document.getElementById("bulk_summary").innerHTML = `
      <span class="pill ok">Creados: ${(res.created || []).length}</span>
      <span class="pill info">Actualizados: ${(res.updated || []).length}</span>
      <span class="pill muted">Omitidos: ${(res.skipped || []).length}</span>
      <span class="pill err">Errores: ${failedCount}</span>
      ${failLines ? `<div style="width:100%;color:#fca5a5;font-size:0.8rem;">${esc(failLines)}</div>` : ""}
    `;
    if (failedCount === 0) {
      document.getElementById("bulk_text").value = "";
      document.getElementById("bulk_common_pw").value = "";
      document.getElementById("bulk_preview_tbody").innerHTML = "";
      document.getElementById("bulk_preview_wrap").classList.add("is-hidden");
      keepDisabled = true;
    }
    showToast(res.message, failedCount > 0);
    await loadState();
  } catch (err) {
    showToast(err.message, true);
  } finally {
    btn.textContent = "⚡ Ejecutar importación";
    btn.disabled = keepDisabled;
  }
}

// ============================================================================
// TAB 3: GRUPOS
// ============================================================================
function renderGroupsTable() {
  const tbody = document.getElementById("groups_tbody");
  const showSys = document.getElementById("g_show_system").checked;
  const list = (state?.groups || []).filter(g => showSys || !g.is_system);

  if (!list.length) {
    tbody.innerHTML = `<tr><td colspan="5" class="empty">No hay grupos para mostrar.</td></tr>`;
    return;
  }
  tbody.innerHTML = "";
  list.forEach(g => {
    const tr = document.createElement("tr");
    const preview = (g.members || []).slice(0, 6).join(", ") + ((g.members || []).length > 6 ? "..." : "");
    tr.innerHTML = `
      <td><strong>${esc(g.name)}</strong> ${g.protected ? `<span class="pill warn">Protegido</span>` : ""}</td>
      <td><code>${esc(g.ou_rel)}</code></td>
      <td>${esc(g.description || "—")}</td>
      <td><span class="pill info">${g.member_count}</span> <span class="user-sub">${esc(preview)}</span></td>
      <td>
        <div class="row-actions">
          <button class="btn sm act-mem" type="button">Miembros</button>
          ${g.protected ? "" : `<button class="btn sm danger act-del" type="button">Eliminar</button>`}
        </div>
      </td>
    `;
    tr.querySelector(".act-mem").addEventListener("click", () => openGroupMembersModal(g));
    const delBtn = tr.querySelector(".act-del");
    if (delBtn) {
      delBtn.addEventListener("click", () => {
        openModal(
          `Eliminar grupo: ${g.name}`,
          `<div class="warn-box">¿Eliminar el grupo <strong>${esc(g.name)}</strong>? Los usuarios que pertenecían a él NO serán eliminados.</div>`,
          `<button class="btn" id="m_cancel" type="button">Cancelar</button>
           <button class="btn danger" id="g_del_go" type="button">Eliminar grupo</button>`
        );
        document.getElementById("m_cancel").addEventListener("click", closeModal);
        document.getElementById("g_del_go").addEventListener("click", async () => {
          try {
            const res = await callBackend("delete-group", { name: g.name });
            closeModal();
            showToast(res.message);
            await loadState();
          } catch (err) {
            showToast(err.message, true);
          }
        });
      });
    }
    tbody.appendChild(tr);
  });
}

function openGroupMembersModal(group) {
  const memSet = new Set((group.members || []).map(m => m.toLowerCase()));
  const allUsers = (state?.users || []).filter(u => !u.protected);

  const body = `
    <input id="gm_search" type="search" placeholder="Filtrar usuarios...">
    <div id="gm_list" class="chip-grid" style="max-height:280px;">
      ${allUsers.map(u => {
        const isIn = memSet.has(u.username.toLowerCase());
        return `<label class="chip gm-item ${isIn ? "selected" : ""}" data-q="${esc((u.username + " " + u.display_name).toLowerCase())}">
          <input type="checkbox" class="gm-chk" value="${esc(u.username)}" ${isIn ? "checked" : ""}> ${esc(u.username)} <span class="user-sub">(${esc(u.display_name)})</span>
        </label>`;
      }).join("")}
    </div>
  `;
  openModal(
    `Miembros de: ${group.name}`,
    body,
    `<button class="btn" id="m_cancel" type="button">Cancelar</button>
     <button class="btn primary" id="gm_save" type="button">Guardar miembros</button>`
  );
  wireChipStyling();

  document.getElementById("gm_search").addEventListener("input", e => {
    const q = e.target.value.trim().toLowerCase();
    document.querySelectorAll(".gm-item").forEach(el => {
      el.classList.toggle("is-hidden", q && !el.dataset.q.includes(q));
    });
  });
  document.getElementById("m_cancel").addEventListener("click", closeModal);
  document.getElementById("gm_save").addEventListener("click", async () => {
    const chosen = new Set([...document.querySelectorAll(".gm-chk:checked")].map(el => el.value));
    const toAdd = [...chosen].filter(u => !memSet.has(u.toLowerCase()));
    const toRem = (group.members || []).filter(m => allUsers.some(u => u.username.toLowerCase() === m.toLowerCase()) && ![...chosen].some(c => c.toLowerCase() === m.toLowerCase()));
    try {
      if (toAdd.length) await callBackend("group-members", { name: group.name, op: "add", members: toAdd });
      if (toRem.length) await callBackend("group-members", { name: group.name, op: "remove", members: toRem });
      closeModal();
      showToast(`Grupo '${group.name}' actualizado (+${toAdd.length} / -${toRem.length}).`);
      await loadState();
    } catch (err) {
      showToast(err.message, true);
    }
  });
}

// ============================================================================
// TAB 4: UNIDADES ORGANIZATIVAS (OUs)
// ============================================================================
function renderOusTable() {
  const tbody = document.getElementById("ous_tbody");
  const list = state?.ous || [];
  if (!list.length) {
    tbody.innerHTML = `<tr><td colspan="5" class="empty">No hay Unidades Organizativas creadas.</td></tr>`;
    return;
  }
  tbody.innerHTML = "";
  list.forEach(o => {
    const tr = document.createElement("tr");
    const pad = o.depth * 18;
    tr.innerHTML = `
      <td style="padding-left:${10 + pad}px;"><strong>${o.depth ? "↳ " : "🗂️ "}${esc(o.name)}</strong> ${o.protected ? `<span class="pill warn">Sistema</span>` : ""}</td>
      <td><code>${esc(o.rel_dn)}</code></td>
      <td><span class="pill ${o.object_count > 0 ? "info" : "muted"}">${o.object_count}</span></td>
      <td>${esc(o.description || "—")}</td>
      <td>${o.protected ? "" : `<button class="btn sm danger act-del" type="button">Eliminar</button>`}</td>
    `;
    const delBtn = tr.querySelector(".act-del");
    if (delBtn) {
      delBtn.addEventListener("click", () => {
        const hasObjs = o.object_count > 0;
        openModal(
          `Eliminar OU: ${o.rel_dn}`,
          hasObjs
            ? `<div class="warn-box">Esta OU contiene <strong>${o.object_count} objeto(s)</strong> (usuarios, grupos, equipos o sub-OUs). Mueve esos objetos primero o marca la casilla para borrar todo el subárbol.</div>
               <label class="chk-inline"><input id="ou_force_chk" type="checkbox"> Forzar borrado recursivo de toda la OU y su contenido</label>`
            : `<p>¿Eliminar la Unidad Organizativa vacía <code>${esc(o.rel_dn)}</code>?</p>`,
          `<button class="btn" id="m_cancel" type="button">Cancelar</button>
           <button class="btn danger" id="ou_del_go" type="button">Eliminar OU</button>`
        );
        document.getElementById("m_cancel").addEventListener("click", closeModal);
        document.getElementById("ou_del_go").addEventListener("click", async () => {
          const force = Boolean(document.getElementById("ou_force_chk")?.checked);
          if (hasObjs && !force) {
            showToast("La OU no está vacía. Mueve sus objetos o marca la casilla de confirmación.", true);
            return;
          }
          try {
            const res = await callBackend("delete-ou", { ou_rel: o.rel_dn, force });
            closeModal();
            showToast(res.message);
            await loadState();
          } catch (err) {
            showToast(err.message, true);
          }
        });
      });
    }
    tbody.appendChild(tr);
  });
}

// ============================================================================
// TAB 5: EQUIPOS
// ============================================================================
function renderComputersTable() {
  const tbody = document.getElementById("computers_tbody");
  const list = state?.computers || [];
  if (!list.length) {
    tbody.innerHTML = `<tr><td colspan="6" class="empty">No hay equipos unidos al dominio.</td></tr>`;
    return;
  }
  tbody.innerHTML = "";
  list.forEach(c => {
    const tr = document.createElement("tr");
    tr.innerHTML = `
      <td><strong>💻 ${esc(c.name)}</strong> ${c.is_dc ? `<span class="pill ok">Controlador DC</span>` : ""}</td>
      <td><code>${esc(c.dns_host || "—")}</code></td>
      <td><code>${esc(c.ou_rel)}</code></td>
      <td>${esc(c.os || "Linux / AD")}</td>
      <td>${c.enabled ? `<span class="pill ok">Activo</span>` : `<span class="pill warn">Deshab.</span>`}</td>
      <td>
        ${c.is_dc ? "" : `<div class="row-actions">
          <button class="btn sm act-move" type="button">Mover OU</button>
          <button class="btn sm danger act-del" type="button">Eliminar</button>
        </div>`}
      </td>
    `;
    const btnMov = tr.querySelector(".act-move");
    if (btnMov) {
      btnMov.addEventListener("click", () => {
        openModal(
          `Mover equipo: ${c.name}`,
          `<label>OU destino<select id="c_mv_ou">${ouOptionsHtml(c.ou_rel, false, "CN=Computers (por defecto)")}</select></label>`,
          `<button class="btn" id="m_cancel" type="button">Cancelar</button>
           <button class="btn primary" id="c_mv_go" type="button">Mover equipo</button>`
        );
        document.getElementById("m_cancel").addEventListener("click", closeModal);
        document.getElementById("c_mv_go").addEventListener("click", async () => {
          try {
            const res = await callBackend("move-computer", { name: c.name, ou_rel: document.getElementById("c_mv_ou").value });
            closeModal();
            showToast(res.message);
            await loadState();
          } catch (err) {
            showToast(err.message, true);
          }
        });
      });
    }
    const btnDel = tr.querySelector(".act-del");
    if (btnDel) {
      btnDel.addEventListener("click", () => {
        openModal(
          `Eliminar equipo: ${c.name}`,
          `<div class="warn-box">¿Eliminar la cuenta del equipo <strong>${esc(c.name)}</strong> de Active Directory? Si el PC sigue en uso tendrá que volver a unirse al dominio.</div>`,
          `<button class="btn" id="m_cancel" type="button">Cancelar</button>
           <button class="btn danger" id="c_del_go" type="button">Eliminar equipo</button>`
        );
        document.getElementById("m_cancel").addEventListener("click", closeModal);
        document.getElementById("c_del_go").addEventListener("click", async () => {
          try {
            const res = await callBackend("delete-computer", { name: c.name });
            closeModal();
            showToast(res.message);
            await loadState();
          } catch (err) {
            showToast(err.message, true);
          }
        });
      });
    }
    tbody.appendChild(tr);
  });
}

// ============================================================================
// POLÍTICA DE CONTRASEÑAS DEL DOMINIO
// ============================================================================
function openPolicyModal() {
  const pp = state?.password_policy || {};
  openModal(
    "Política de contraseñas del dominio AD",
    `<div class="preset-grid">
       <button id="pp_preset_school" class="preset-card ${pp.profile === "school" ? "active" : ""}" type="button">
         <div class="preset-title">🎒 Aplicar perfil Escolar (Recomendado aula)</div>
         <div class="preset-desc">Mín. 4 caracteres • Palabras sencillas (sin símbolos) • No vencen • Sin historial • Sin bloqueo por intentos</div>
       </button>
       <button id="pp_preset_strict" class="preset-card ${pp.profile === "strict" ? "active" : ""}" type="button">
         <div class="preset-title">🏢 Aplicar perfil Estricto / Corporativo</div>
         <div class="preset-desc">Mín. 8 caracteres • Complejidad obligatoria • Vencen cada 90 días • Historial 12 • Bloqueo tras 5 intentos</div>
       </button>
     </div>
     <hr class="modal-sep">
     <div class="form-row">
       <label>Longitud mínima (caracteres)
         <input id="pp_len" type="number" min="4" max="24" value="${esc(pp.min_length ?? 4)}">
       </label>
       <label>Complejidad obligatoria
         <select id="pp_comp">
           <option value="off" ${pp.complexity === "off" ? "selected" : ""}>Desactivada (palabras sencillas para aula)</option>
           <option value="on" ${pp.complexity === "on" ? "selected" : ""}>Activa (Mayús/Minús/Núm/Símb)</option>
         </select>
       </label>
     </div>
     <div class="form-row">
       <label>Vigencia máxima (días; 0 = nunca vencen)
         <input id="pp_max" type="number" min="0" max="999" value="${esc(pp.max_pwd_age ?? 0)}">
       </label>
       <label>Bloqueo tras intentos fallidos (0 = sin bloqueo)
         <input id="pp_lock" type="number" min="0" max="999" value="${esc(pp.lockout_threshold ?? 0)}">
       </label>
       <label>Historial de claves (0 = permite repetir)
         <input id="pp_hist" type="number" min="0" max="24" value="${esc(pp.history_length ?? 0)}">
       </label>
     </div>
     <p class="hint">En perfil Escolar las cuentas de estudiantes pueden usar claves fáciles (ej. <code>mesa</code> o <code>sol24</code>) y nunca se bloquean ni caducan. Mantén siempre una clave fuerte para <code>Administrator</code> y docentes.</p>`,
    `<button class="btn" id="m_cancel" type="button">Cancelar</button>
     <button class="btn primary" id="pp_save" type="button">Guardar ajustes manuales</button>`
  );
  document.getElementById("m_cancel").addEventListener("click", closeModal);

  const applyPreset = async preset => {
    try {
      const res = await callBackend("set-password-policy", { preset });
      closeModal();
      showToast(res.message);
      await loadState();
    } catch (err) {
      showToast(err.message, true);
    }
  };
  document.getElementById("pp_preset_school").addEventListener("click", () => applyPreset("school"));
  document.getElementById("pp_preset_strict").addEventListener("click", () => applyPreset("strict"));

  document.getElementById("pp_save").addEventListener("click", async () => {
    try {
      const res = await callBackend("set-password-policy", {
        min_length: Number(document.getElementById("pp_len").value),
        complexity: document.getElementById("pp_comp").value,
        max_pwd_age: Number(document.getElementById("pp_max").value),
        min_pwd_age: 0,
        history_length: Number(document.getElementById("pp_hist").value),
        lockout_threshold: Number(document.getElementById("pp_lock").value),
      });
      closeModal();
      showToast(res.message);
      await loadState();
    } catch (err) {
      showToast(err.message, true);
    }
  });
}

// ============================================================================
// CARGA INICIAL Y EVENTOS
// ============================================================================
async function loadState() {
  try {
    state = await callBackend("state");
    renderAll();
  } catch (err) {
    const msg = String(err.message || err || "");
    if (/access-denied|not-authorized|permission|authentication|superuser/i.test(msg)) {
      showAdminBanner();
    } else {
      showToast(msg, true);
    }
  }
}

document.addEventListener("DOMContentLoaded", () => {
  // Tabs
  document.querySelectorAll(".tab").forEach(btn => {
    btn.addEventListener("click", () => {
      document.querySelectorAll(".tab").forEach(b => b.classList.remove("active"));
      document.querySelectorAll(".tab-panel").forEach(p => p.classList.remove("active"));
      btn.classList.add("active");
      document.getElementById(`tab_${btn.dataset.tab}`).classList.add("active");
    });
  });

  document.getElementById("btn_refresh").addEventListener("click", loadState);
  document.getElementById("btn_retry_admin").addEventListener("click", loadState);
  document.getElementById("btn_policy").addEventListener("click", openPolicyModal);
  document.getElementById("btn_new_user").addEventListener("click", () => openUserModal(null));
  document.getElementById("modal_close").addEventListener("click", closeModal);
  document.getElementById("modal_backdrop").addEventListener("click", e => {
    if (e.target.id === "modal_backdrop") closeModal();
  });

  // Filtros de usuarios
  ["u_search", "u_filter_ou", "u_filter_group", "u_filter_status"].forEach(id => {
    document.getElementById(id).addEventListener("input", renderUsersTable);
    document.getElementById(id).addEventListener("change", renderUsersTable);
  });

  document.getElementById("u_check_all").addEventListener("change", e => {
    const visible = getFilteredUsers().filter(u => !u.protected);
    visible.forEach(u => {
      if (e.target.checked) selectedUsers.add(u.username);
      else selectedUsers.delete(u.username);
    });
    renderUsersTable();
  });

  document.getElementById("btn_clear_sel").addEventListener("click", () => {
    selectedUsers.clear();
    document.getElementById("u_check_all").checked = false;
    renderUsersTable();
  });

  document.querySelectorAll("[data-batch]").forEach(btn => {
    btn.addEventListener("click", () => runBatchOp(btn.dataset.batch));
  });

  // Importación en lote
  document.getElementById("btn_dl_template").addEventListener("click", () => {
    const samplePw = state?.password_policy?.complexity === "off" ? "mesa24" : "Estud2026*";
    downloadCsv("plantilla-usuarios-aula-libre.csv", [
      ["usuario", "nombre", "apellido", "clave", "ou", "grupo", "estacion"],
      ["j.perez", "Juan", "Pérez", samplePw, "Estudiantes", "Grado10A", "LAB-01"],
      ["m.gomez", "María", "Gómez", "", "Estudiantes", "Grado10A", "LAB-02"],
      ["", "Carlos", "Peña", "", "Estudiantes", "Grado10A", "LAB-03"],
    ]);
  });

  document.getElementById("bulk_file").addEventListener("change", e => {
    const file = e.target.files?.[0];
    if (!file) return;
    const reader = new FileReader();
    reader.onload = () => {
      const buf = new Uint8Array(reader.result);
      let text = "";
      try {
        text = new TextDecoder("utf-8", { fatal: true }).decode(buf);
      } catch {
        text = new TextDecoder("windows-1252").decode(buf);
      }
      document.getElementById("bulk_text").value = text;
      showToast(`Archivo '${file.name}' cargado. Pulsa "Vista previa" para validar.`);
    };
    reader.readAsArrayBuffer(file);
    e.target.value = "";
  });

  document.getElementById("btn_bulk_preview").addEventListener("click", previewBulk);
  document.getElementById("btn_bulk_run").addEventListener("click", executeBulk);
  document.getElementById("btn_bulk_dl_creds").addEventListener("click", () => {
    if (!lastBulkCreds.length) return;
    downloadCsv("credenciales-creadas-ad.csv", [
      ["usuario", "nombre", "clave", "ou", "grupos", "estacion"],
      ...lastBulkCreds.map(c => [
        c.username,
        c.display_name,
        c.password,
        c.ou_rel,
        (c.groups || []).join("|"),
        (c.workstations || []).join(","),
      ]),
    ]);
  });

  // Grupos
  document.getElementById("g_show_system").addEventListener("change", renderGroupsTable);
  document.getElementById("btn_create_group").addEventListener("click", async () => {
    const name = document.getElementById("g_new_name").value.trim();
    if (!name) return showToast("Escribe un nombre para el grupo.", true);
    try {
      const res = await callBackend("create-group", {
        name,
        ou_rel: document.getElementById("g_new_ou").value,
        description: document.getElementById("g_new_desc").value.trim(),
      });
      document.getElementById("g_new_name").value = "";
      document.getElementById("g_new_desc").value = "";
      showToast(res.message);
      await loadState();
    } catch (err) {
      showToast(err.message, true);
    }
  });

  // OUs
  document.getElementById("btn_create_ou").addEventListener("click", async () => {
    const name = document.getElementById("ou_new_name").value.trim();
    if (!name) return showToast("Escribe un nombre para la Unidad Organizativa.", true);
    try {
      const res = await callBackend("create-ou", {
        name,
        parent_rel: document.getElementById("ou_new_parent").value,
        description: document.getElementById("ou_new_desc").value.trim(),
      });
      document.getElementById("ou_new_name").value = "";
      document.getElementById("ou_new_desc").value = "";
      showToast(res.message);
      await loadState();
    } catch (err) {
      showToast(err.message, true);
    }
  });

  // Auto-recarga cuando el usuario activa "Acceso administrativo" en Cockpit
  const perm = cockpit.permission({ admin: true });
  perm.addEventListener("changed", () => {
    if (perm.allowed) loadState();
    else showAdminBanner();
  });

  if (perm.allowed === false) showAdminBanner();
  else loadState();
});
