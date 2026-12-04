const BACKEND = "/usr/share/cockpit/aula-wifi-tls/backend.py";
let state = null;
let toastTimer = null;

function escapeHtml(s) {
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
  toastTimer = setTimeout(() => el.classList.remove("is-visible"), 4200);
}

function spawnBackend(args) {
  return cockpit.spawn(["python3", BACKEND, ...args], { superuser: "require" })
    .then(out => JSON.parse(out));
}

function renderState(st) {
  state = st;
  document.getElementById("admin_banner").classList.add("is-hidden");
  document.getElementById("main_content").classList.remove("is-hidden");

  const badge = document.getElementById("rad_badge");
  if (!st.freeradius_installed) {
    badge.textContent = "FreeRADIUS no instalado";
    badge.className = "badge warn";
  } else if (st.freeradius_active) {
    badge.textContent = "FreeRADIUS activo";
    badge.className = "badge ok";
  } else {
    badge.textContent = "FreeRADIUS detenido";
    badge.className = "badge err";
  }

  const orgInp = document.getElementById("pki_org");
  const cnInp = document.getElementById("pki_cn");
  const pfxInp = document.getElementById("batch_prefix");
  const totInp = document.getElementById("batch_total");
  if (!orgInp.value) orgInp.value = st.school || "Aula Libre";
  if (!cnInp.value) cnInp.value = `${st.dc_hostname || "dc01"}.${st.domain || "ad.colegio.lan"}`;
  if (!pfxInp.value) pfxInp.value = st.prefix || "LAB-";
  if (!totInp.dataset.touched) {
    totInp.value = st.total_pcs || 25;
    totInp.dataset.touched = "1";
  }

  const validCount = (st.certs || []).filter(c => c.status === "valid").length;
  const revokedCount = (st.certs || []).filter(c => c.status === "revoked").length;
  const pkiBox = document.getElementById("pki_status");
  if (st.pki_ready) {
    pkiBox.innerHTML = `
      <div class="stat-box"><div class="stat-label">Estado PKI</div><div class="stat-val">✔ CA Activa (${escapeHtml(st.pki_dir)})</div></div>
      <div class="stat-box"><div class="stat-label">Vencimiento CA</div><div class="stat-val">${escapeHtml(st.ca.notafter || "N/D")}</div></div>
      <div class="stat-box"><div class="stat-label">Certificado Servidor</div><div class="stat-val">${escapeHtml(st.server.notafter || "N/D")}</div></div>
      <div class="stat-box"><div class="stat-label">Clientes</div><div class="stat-val">${validCount} válidos • ${revokedCount} revocados</div></div>
    `;
  } else {
    pkiBox.innerHTML = `
      <div class="stat-box"><div class="stat-label">Estado PKI</div><div class="stat-val">⚠ Sin inicializar — pulsa "Inicializar PKI completa"</div></div>
    `;
  }

  document.getElementById("btn_issue_one").disabled = !st.pki_ready;
  document.getElementById("btn_issue_batch").disabled = !st.pki_ready;

  const tbody = document.getElementById("cert_tbody");
  const certs = st.certs || [];
  document.getElementById("cert_count").textContent = String(certs.length);
  if (!certs.length) {
    tbody.innerHTML = `<tr><td colspan="5" class="empty">Aún no hay certificados emitidos en esta PKI.</td></tr>`;
    return;
  }

  tbody.innerHTML = "";
  certs.forEach(c => {
    const tr = document.createElement("tr");
    const statusTxt = c.status === "valid" ? "Válido" : (c.status === "revoked" ? `Revocado (${c.revoked_at || ""})` : c.status);
    tr.innerHTML = `
      <td><strong>${escapeHtml(c.cn)}</strong></td>
      <td><code>${escapeHtml(c.serial)}</code></td>
      <td>${escapeHtml(c.expires)}</td>
      <td><span class="pill ${escapeHtml(c.status)}">${escapeHtml(statusTxt)}</span></td>
      <td class="row-actions">
        ${c.status === "valid" && c.has_p12 ? `<button type="button" class="btn sm sec btn-dl" data-cn="${escapeHtml(c.cn)}">⬇ .p12</button>` : ""}
        ${c.status === "valid" ? `<button type="button" class="btn sm danger btn-rev" data-cn="${escapeHtml(c.cn)}">🚫 Revocar</button>` : ""}
      </td>
    `;
    tbody.appendChild(tr);
  });
}

function loadState() {
  spawnBackend(["state"])
    .then(renderState)
    .catch(() => {
      document.getElementById("admin_banner").classList.remove("is-hidden");
      document.getElementById("main_content").classList.add("is-hidden");
    });
}

function downloadBase64(filename, b64) {
  const bin = atob(b64);
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  const blob = new Blob([bytes], { type: "application/x-pkcs12" });
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

document.addEventListener("DOMContentLoaded", () => {
  document.getElementById("btn_refresh").addEventListener("click", loadState);
  document.getElementById("btn_retry").addEventListener("click", loadState);

  document.getElementById("btn_init_pki").addEventListener("click", async () => {
    const days = Number(document.getElementById("pki_days").value || 3650);
    const msg = state && state.pki_ready
      ? "Esto creará una nueva CA y respaldará la anterior. Los equipos que ya usaban certificados de la CA anterior deberán volver a recibir su certificado. ¿Continuar?"
      : "Se creará la CA raíz, el certificado del servidor RADIUS y la CRL, y se configurará FreeRADIUS con EAP-TLS + PEAP en paralelo. ¿Continuar?";
    if (!window.confirm(msg)) return;
    const btn = document.getElementById("btn_init_pki");
    btn.disabled = true;
    try {
      const res = await spawnBackend(["init_pki", JSON.stringify({
        org: document.getElementById("pki_org").value.trim(),
        server_cn: document.getElementById("pki_cn").value.trim(),
        ca_days: days,
        server_days: days,
        configure_eap: true
      })]);
      if (res.ok) {
        showToast(`PKI creada (${days} días). FreeRADIUS: ${res.radius_ok ? "activo" : res.radius_msg}`, !res.radius_ok);
        loadState();
      } else {
        showToast(res.error || "Error inicializando PKI", true);
      }
    } catch (e) {
      showToast(`Error: ${e}`, true);
    } finally {
      btn.disabled = false;
    }
  });

  document.getElementById("btn_issue_one").addEventListener("click", async () => {
    const cn = document.getElementById("issue_cn").value.trim();
    if (!cn) { showToast("Escribe un nombre (CN), por ejemplo ARCH-19.", true); return; }
    const btn = document.getElementById("btn_issue_one");
    btn.disabled = true;
    try {
      const res = await spawnBackend(["issue", JSON.stringify({
        cn,
        days: Number(document.getElementById("issue_days").value || 3650),
        p12_pass: document.getElementById("issue_p12_pass").value
      })]);
      if (res.ok) {
        document.getElementById("issue_cn").value = "";
        showToast(`Certificado emitido para ${res.cn}`);
        loadState();
      } else {
        showToast(res.error || "No se pudo emitir el certificado", true);
      }
    } catch (e) {
      showToast(`Error: ${e}`, true);
    } finally {
      btn.disabled = false;
    }
  });

  document.getElementById("btn_issue_batch").addEventListener("click", async () => {
    const prefix = document.getElementById("batch_prefix").value.trim().toUpperCase();
    const total = Number(document.getElementById("batch_total").value || 25);
    const days = Number(document.getElementById("batch_days").value || 3650);
    if (!window.confirm(`¿Generar certificados faltantes para ${prefix}01 .. ${prefix}${String(total).padStart(2, "0")} (${days} días)?`)) return;
    const btn = document.getElementById("btn_issue_batch");
    btn.disabled = true;
    try {
      const res = await spawnBackend(["issue_batch", JSON.stringify({ prefix, total, days, overwrite: false })]);
      showToast(`Lote listo: ${res.created.length} creados, ${res.skipped.length} existentes.`);
      loadState();
    } catch (e) {
      showToast(`Error: ${e}`, true);
    } finally {
      btn.disabled = false;
    }
  });

  document.getElementById("cert_tbody").addEventListener("click", async (ev) => {
    const dlBtn = ev.target.closest(".btn-dl");
    if (dlBtn) {
      const cn = dlBtn.dataset.cn;
      try {
        const res = await spawnBackend(["export_p12", cn]);
        if (res.ok) downloadBase64(res.filename, res.b64);
        else showToast(res.error || "No se pudo descargar", true);
      } catch (e) {
        showToast(`Error: ${e}`, true);
      }
      return;
    }
    const revBtn = ev.target.closest(".btn-rev");
    if (revBtn) {
      const cn = revBtn.dataset.cn;
      if (!window.confirm(`¿Revocar el certificado de "${cn}"? Dejará de poder conectarse al Wi-Fi inmediatamente.`)) return;
      try {
        const res = await spawnBackend(["revoke", cn]);
        if (res.ok) {
          showToast(`Certificado de ${cn} revocado y CRL actualizada.`);
          loadState();
        } else {
          showToast(res.error || "No se pudo revocar", true);
        }
      } catch (e) {
        showToast(`Error: ${e}`, true);
      }
    }
  });

  if (typeof cockpit !== "undefined" && cockpit.permission) {
    const perm = cockpit.permission({ admin: true });
    perm.addEventListener("changed", () => { if (perm.allowed) loadState(); });
  }
  loadState();
});
