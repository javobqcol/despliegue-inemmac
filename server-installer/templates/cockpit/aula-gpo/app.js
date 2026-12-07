const BACKEND = "/usr/share/cockpit/aula-gpo/backend.py";
const vigiaApi = cockpit.http(8765);
const wpThumbCache = new Map();
let state = { gpos: [], links: [], inventory: [], shares: [], wallpapers: [], tree: { ou: [], group: [], user: [] } };
let currentGpoId = null;
let currentSharedResources = [];
let currentLogonScripts = [];

const TREE_BY_SCOPE = {
  user: [
    {
      id: "cat_desktop",
      title: "Escritorio, Fondo de Pantalla y Paneles (Plasma 6)",
      open: true,
      items: [
        {
          key: "desktop_wallpaper",
          code: "plasma:desktop_wallpaper",
          title: "Fondo de pantalla del escritorio (KDE Plasma)",
          desc: "Aplica una imagen de /srv/samba/wallpaper como fondo de escritorio al usuario",
          pathKey: "desktop_wallpaper_path",
          pathLabel: "Imagen en /srv/samba/wallpaper",
          pathPlaceholder: "sddm-login.jpg",
          defaultPath: "sddm-login.jpg",
          isWallpaper: true
        },
        {
          key: "lockscreen_wallpaper",
          code: "kscreenlockerrc:Image",
          title: "Fondo de pantalla de bloqueo (Lock Screen)",
          desc: "Aplica una imagen de /srv/samba/wallpaper a la pantalla de bloqueo de KDE Plasma",
          pathKey: "lockscreen_wallpaper_path",
          pathLabel: "Imagen en /srv/samba/wallpaper",
          pathPlaceholder: "sddm-login.jpg",
          defaultPath: "sddm-login.jpg",
          isWallpaper: true
        },
        { key: "kiosk_unlocked_desktop", code: "plasma/plasmashell/unlockedDesktop=false", title: "Bloquear movimiento de iconos y edición de paneles", desc: "Impide arrastrar iconos del escritorio, mover widgets o alterar la barra inferior" },
        { key: "kiosk_configure_locked", code: "plasma/allow_configure_when_locked=false", title: "Ocultar ajustes cuando el escritorio está bloqueado", desc: "Suprime los botones de configuración contextual en paneles y widgets" },
        { key: "kiosk_config_desktop", code: "action/configdesktop=false", title: "Bloquear cambio de fondo de pantalla y ajustes del escritorio", desc: "Deshabilita 'Configurar escritorio y fondo' en el menú contextual" }
      ]
    },
    {
      id: "cat_menus",
      title: "Menús y Barras de Herramientas",
      open: false,
      items: [
        { key: "kiosk_menuedit", code: "action/menuedit=false", title: "Impedir editar el menú de aplicaciones (KMenuEdit)", desc: "Bloquea la modificación de entradas y favoritos del lanzador" },
        { key: "kiosk_movable_toolbars", code: "movable_toolbars=false", title: "Fijar posición de barras de herramientas", desc: "Impide arrastrar o desacoplar barras en Dolphin y aplicaciones KDE" },
        { key: "kiosk_editable_toolbars", code: "editable_toolbars=false", title: "Impedir añadir o quitar botones de las barras", desc: "Congela los iconos visibles en las barras de herramientas" },
        { key: "kiosk_config_toolbars", code: "action/options_configure_toolbars=false", title: "Ocultar diálogo 'Configurar barras de herramientas'", desc: "Elimina la opción de personalización en el menú Preferencias" },
        { key: "kiosk_config_keybinding", code: "action/options_configure_keybinding=false", title: "Ocultar diálogo 'Configurar atajos de teclado'", desc: "Impide reasignar combinaciones de teclas en las aplicaciones" },
        { key: "kiosk_show_menubar", code: "action/options_show_menubar=false", title: "Impedir ocultar la barra de menús (Ctrl+M)", desc: "Mantiene siempre visible la barra superior Archivo/Editar/Ver" }
      ]
    },
    {
      id: "cat_exec",
      title: "Ejecución Rápida y Consola",
      open: false,
      items: [
        { key: "kiosk_run_command", code: "action/run_command=false", title: "Deshabilitar KRunner (Alt+Espacio / Alt+F2)", desc: "Bloquea el lanzador rápido de comandos y rutas" },
        { key: "kiosk_shell_access", code: "action/shell_access=false", title: "Bloquear terminal integrada en aplicaciones KDE", desc: "Desactiva el panel de terminal F4 en Dolphin y llamadas a consola" },
        { key: "block_terminal_apps", code: "xdg:hide-konsole/terminals", title: "Ocultar y bloquear aplicaciones de terminal (Konsole / XTerm)", desc: "Oculta Konsole, XTerm, Kitty y GNOME Terminal del menú Inicio y lanzadores para este perfil (sin afectar a Docentes)" }
      ]
    },
    {
      id: "cat_session",
      title: "Sesión, Bloqueo, Limpieza y Consolas TTY",
      open: false,
      items: [
        { key: "kiosk_lock_screen", code: "lock_screen=false", title: "Impedir bloqueo manual de pantalla (Meta+L / Menú)", desc: "Quita el botón Bloquear y anula Meta+L para que un alumno no bloquee el equipo a propósito" },
        {
          key: "screen_lock_autolock",
          code: "kscreenlockerrc:Autolock/Timeout",
          title: "Bloqueo automático de pantalla por inactividad",
          desc: "Controla si la sesión se bloquea sola tras un tiempo sin uso (en aulas escolares suele ir desactivado; en docentes u oficinas conviene activar 10-15 min)",
          trueLabel: "Bloquear automáticamente tras...",
          falseLabel: "Desactivado (nunca bloquear por tiempo)",
          numFields: [
            { key: "screen_lock_timeout_minutes", label: "Minutos de inactividad", defaultVal: 10, min: 1, max: 480 }
          ],
          showNumWhen: "true"
        },
        { key: "kiosk_user_switching", code: "user_switching=false", title: "Ocultar 'Cambiar de usuario' en el menú Inicio", desc: "Obliga a cerrar sesión para que entre otro estudiante" },
        { key: "kiosk_start_new_session", code: "start_new_session=false", title: "Impedir abrir una segunda sesión gráfica paralela", desc: "Mantiene una única sesión activa por portátil" },
        { key: "disable_chvt", code: "polkit:org.freedesktop.login1.chvt", title: "Bloquear salto a consolas Ctrl+Alt+F2..F12", desc: "Anula el cambio de terminal virtual en KWin Wayland" },
        { key: "clean_downloads_on_login", code: "pam:clean-downloads-trash", title: "Limpiar Descargas y Papelera al iniciar sesión", desc: "Vacía ~/Descargas, ~/Downloads y la Papelera una sola vez al abrir sesión (nunca borra archivos durante la clase)" }
      ]
    },
    {
      id: "cat_kcm",
      title: "Módulos de Preferencias del Sistema (System Settings)",
      open: false,
      items: [
        { key: "block_systemsettings", code: "xdg:hide-systemsettings", title: "Ocultar Preferencias del Sistema (System Settings)", desc: "Oculta por completo la app de Preferencias del Sistema del menú y lanzadores para este perfil (reversible, sin afectar a Docentes)" },
        { key: "kcm_networkmanagement", code: "kcm_networkmanagement=false", title: "Ocultar configuración de Red y Wi-Fi", desc: "Evita que desconecten o cambien la red del laboratorio" },
        { key: "kcm_kscreen", code: "kcm_kscreen=false", title: "Ocultar configuración de Pantallas y Proyector", desc: "Impide rotar o desactivar la pantalla del portátil" },
        { key: "kcm_powerdevil", code: "kcm_powerdevilprofilesconfig=false", title: "Ocultar gestión de Energía y Suspensión", desc: "Evita cambios en tiempos de apagado o suspensión" },
        { key: "kcm_users", code: "kcm_users=false", title: "Ocultar módulo de Usuarios", desc: "Bloquea el acceso a cuentas y avatares del sistema" },
        { key: "kcm_keys", code: "kcm_keys=false", title: "Ocultar Atajos Globales de Plasma", desc: "Impide alterar atajos del gestor de ventanas" },
        { key: "kcm_autostart", code: "kcm_autostart=false", title: "Ocultar Autoarranque de aplicaciones", desc: "Evita que agreguen scripts al inicio de sesión" },
        { key: "disable_discover", code: "xdg:hide-discover/kdeconnect", title: "Ocultar tienda Discover y avisos de actualización", desc: "Oculta Discover y KDE Connect solo para este perfil sin desinstalar ni borrar archivos del sistema (reversible)" }
      ]
    },
    {
      id: "cat_chrome",
      title: "Navegadores Web (Google Chrome, Chromium y Firefox)",
      open: false,
      items: [
        { key: "block_incognito", code: "Incognito / PrivateBrowsing", title: "Bloquear ventanas de incógnito / privadas", desc: "Deshabilita la navegación privada en Chrome, Chromium y Firefox" },
        { key: "block_devtools", code: "DeveloperTools=off", title: "Bloquear herramientas de desarrollador (F12)", desc: "Impide inspeccionar o alterar código de evaluaciones web" },
        { key: "block_add_person", code: "BrowserAddPersonEnabled=false", title: "Impedir añadir perfiles personales", desc: "Evita iniciar sesión con cuentas externas o importar perfiles" },
        { key: "safe_search", code: "ForceGoogleSafeSearch=true", title: "Forzar Google SafeSearch y YouTube Restringido", desc: "Activa el filtro estricto de contenido en búsquedas y YouTube" },
        { key: "disable_doh", code: "DnsOverHttpsMode=off", title: "Desactivar DNS sobre HTTPS (DoH)", desc: "Obliga a los navegadores a usar el DNS de Samba AD y Pi-hole (impide saltarse filtros DNS)" },
        { key: "block_extensions", code: "ExtensionInstallBlocklist=*", title: "Bloquear instalación de extensiones / VPNs", desc: "Impide instalar extensiones VPN o proxies en Chrome, Chromium y Firefox" },
        {
          key: "browser_url_blocklist",
          code: "URLBlocklist / WebsiteFilter",
          title: "Bloquear / permitir sitios web (Lista negra o Modo Examen)",
          desc: "Bloquea dominios concretos (ej. youtube.com, tiktok.com) o escribe * para bloquear todo internet y dejar solo las excepciones permitidas",
          showTextWhen: "true",
          textFields: [
            { key: "browser_url_blocklist_list", label: "Sitios bloqueados (uno por línea o separados por coma; * = bloquear todo)", placeholder: "youtube.com\ntiktok.com\npoki.com", multiline: true },
            { key: "browser_url_allowlist_list", label: "Excepciones permitidas (opcional, ej. plataforma de examen)", placeholder: "classroom.google.com\nmoodle.colegio.edu", multiline: true }
          ]
        },
        {
          key: "browser_homepage",
          code: "HomepageLocation + ManagedBookmarks",
          title: "Página de inicio y barra de marcadores gestionados",
          desc: "Define la página inicial y fija enlaces institucionales en la barra de marcadores de Chrome, Chromium y Firefox",
          showTextWhen: "true",
          textFields: [
            { key: "browser_homepage_url", label: "URL de inicio", placeholder: "https://classroom.google.com", multiline: false },
            { key: "browser_bookmarks_list", label: "Marcadores (uno por línea: Nombre | https://url)", placeholder: "Classroom | https://classroom.google.com\nGeoGebra | https://www.geogebra.org", multiline: true }
          ]
        }
      ]
    }
  ],
  machine: [
    {
      id: "cat_m_sys",
      title: "Consolas, USB, Bluetooth, Energía y Apagado Programado",
      open: true,
      items: [
        {
          key: "disable_faillock",
          code: "pam_faillock:deny/unlock_time",
          title: "Bloqueo de login por intentos fallidos (faillock)",
          desc: "Controla si el equipo bloquea al usuario al equivocarse en la contraseña y por cuánto tiempo",
          trueLabel: "Sin bloqueo (recomendado aula)",
          falseLabel: "Bloquear tras intentos fallidos",
          numFields: [
            { key: "faillock_deny", label: "Intentos permitidos", defaultVal: 3, min: 1, max: 50 },
            { key: "faillock_unlock_time", label: "Bloqueo (segundos)", defaultVal: 60, min: 0, max: 86400 }
          ],
          showNumWhen: "false"
        },
        {
          key: "disable_sleep",
          code: "systemd+powerdevil:no-sleep",
          title: "Evitar suspensión e hibernación automática (mantener red y dominio)",
          desc: "Impide que el equipo se duerma por inactividad y se desconecte de Samba AD / Aula Vigía (solo apaga pantalla si se indica)",
          trueLabel: "Nunca suspender (recomendado aula)",
          falseLabel: "Permitir suspensión normal",
          numFields: [
            { key: "screen_off_minutes", label: "Apagar pantalla tras (min, 0=nunca)", defaultVal: 15, min: 0, max: 480 }
          ],
          showNumWhen: "true"
        },
        {
          key: "block_usb_storage",
          code: "polkit:udisks2-block-usb",
          title: "Bloquear memorias USB de almacenamiento (pendrives / discos)",
          desc: "Impide montar memorias USB a estudiantes sin afectar teclado, ratón, audífonos ni cuentas Docentes/Admin"
        },
        {
          key: "disable_bluetooth",
          code: "systemd+rfkill:bluetooth=off",
          title: "Desactivar Bluetooth en los equipos",
          desc: "Bloquea radio y servicio Bluetooth (ahorra batería/RAM y evita emparejar celulares o parlantes en clase)"
        },
        {
          key: "scheduled_shutdown",
          code: "systemd.timer:auto-poweroff",
          title: "Apagado automático diario programado",
          desc: "Apaga los equipos que queden encendidos a una hora fija cada día (no apaga equipos al encenderlos al día siguiente)",
          showTextWhen: "true",
          textFields: [
            { key: "scheduled_shutdown_time", label: "Hora de apagado (24h, ej. 18:30)", placeholder: "18:30", defaultVal: "18:30", inputType: "time" }
          ]
        },
        { key: "disable_tty", code: "logind:NAutoVTs=0", title: "Deshabilitar consolas TTY de texto", desc: "Impide abrir terminales virtuales en tty2..tty6" },
        { key: "disable_baloo", code: "baloofilerc:Indexing-Enabled=false", title: "Apagar indexador de archivos Baloo", desc: "Reduce uso de CPU y disco en los portátiles Celeron" }
      ]
    },
    {
      id: "cat_m_perf",
      title: "Rendimiento Gráfico, Fondos y Notificaciones",
      open: true,
      items: [
        { key: "disable_discover", code: "xdg:hide-discover/kdeconnect", title: "Ocultar Discover y KDE Connect por defecto en el equipo", desc: "Oculta la tienda Discover y avisos de actualización sin borrar archivos del sistema (puede habilitarse por GPO de usuario, ej. Docentes)" },
        { key: "kwin_low_effects", code: "kwinrc:Plugins=false", title: "Modo ligero del compositor KWin", desc: "Desactiva desenfoques y animaciones pesadas" },
        {
          key: "sddm_login_wallpaper",
          code: "sddm:login_wallpaper",
          title: "Fondo de pantalla de inicio de sesión (SDDM)",
          desc: "Sincroniza el fondo de inicio de sesión SDDM desde el recurso compartido wallpaper (/srv/samba/wallpaper)",
          pathKey: "sddm_login_wallpaper_path",
          pathLabel: "Archivo en /srv/samba/wallpaper",
          pathPlaceholder: "sddm-login.jpg",
          defaultPath: "sddm-login.jpg",
          isWallpaper: true
        },
        {
          key: "desktop_wallpaper",
          code: "plasma:desktop_wallpaper",
          title: "Fondo de pantalla predeterminado del escritorio (KDE Plasma)",
          desc: "Fondo base para los equipos del laboratorio (puede sobreescribirse por GPO de usuario/grupo)",
          pathKey: "desktop_wallpaper_path",
          pathLabel: "Imagen en /srv/samba/wallpaper",
          pathPlaceholder: "sddm-login.jpg",
          defaultPath: "sddm-login.jpg",
          isWallpaper: true
        },
        {
          key: "lockscreen_wallpaper",
          code: "kscreenlockerrc:Image",
          title: "Fondo predeterminado de pantalla de bloqueo (Lock Screen)",
          desc: "Define el fondo de la pantalla de bloqueo para todo el equipo (puede sobreescribirse por GPO de usuario)",
          pathKey: "lockscreen_wallpaper_path",
          pathLabel: "Imagen en /srv/samba/wallpaper",
          pathPlaceholder: "sddm-login.jpg",
          defaultPath: "sddm-login.jpg",
          isWallpaper: true
        }
      ]
    }
  ]
};

let toastTimer = null;
function showToast(msg) {
  const t = document.getElementById("toast");
  t.textContent = msg;
  t.classList.add("is-visible");
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { t.classList.remove("is-visible"); }, 2800);
}

function escapeHtml(val) {
  return String(val ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function bytesToBase64(bytes) {
  let bin = "";
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    bin += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
  }
  return btoa(bin);
}

function detectImageMime(bytes) {
  if (bytes.length >= 4 && bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e && bytes[3] === 0x47) {
    return "image/png";
  }
  if (bytes.length >= 12 && bytes[0] === 0x52 && bytes[1] === 0x49 && bytes[2] === 0x46 && bytes[3] === 0x46) {
    return "image/webp";
  }
  return "image/jpeg";
}

async function renderWallpaperPreview(filename, boxEl, metaEl) {
  const clean = String(filename || "").trim();
  if (!clean) {
    boxEl.textContent = "Sin imagen";
    if (metaEl) metaEl.textContent = "";
    return;
  }
  if (wpThumbCache.has(clean)) {
    const cached = wpThumbCache.get(clean);
    boxEl.innerHTML = `<img class="wp-preview-img" src="${cached}" alt="${escapeHtml(clean)}">`;
    if (metaEl) metaEl.textContent = clean;
    return;
  }
  boxEl.textContent = "Cargando vista previa...";
  if (metaEl) metaEl.textContent = clean;
  try {
    const raw = await vigiaApi.request({
      path: `/api/wallpaper?file=${encodeURIComponent(clean)}&thumb=1`,
      method: "GET",
      body: "",
      binary: true
    });
    const bytes = new Uint8Array(raw);
    if (!bytes.length) throw new Error("empty");
    const mime = detectImageMime(bytes);
    const dataUrl = `data:${mime};base64,${bytesToBase64(bytes)}`;
    wpThumbCache.set(clean, dataUrl);
    boxEl.innerHTML = `<img class="wp-preview-img" src="${dataUrl}" alt="${escapeHtml(clean)}">`;
  } catch {
    boxEl.textContent = "Sin vista previa";
  }
}

function uploadWallpaperToServer(file) {
  return new Promise((resolve, reject) => {
    if (!file) return reject(new Error("No se seleccionó ningún archivo."));
    if (!/\.(jpe?g|png|webp)$/i.test(file.name)) {
      return reject(new Error("Formato no admitido. Usa imágenes JPG, PNG o WebP."));
    }
    if (file.size > 12 * 1024 * 1024) {
      return reject(new Error("La imagen supera el límite de 12 MB."));
    }
    const reader = new FileReader();
    reader.onerror = () => reject(new Error("No se pudo leer el archivo seleccionado."));
    reader.onload = () => {
      const bytes = new Uint8Array(reader.result);
      const b64 = bytesToBase64(bytes);
      const mime = detectImageMime(bytes);
      const localDataUrl = `data:${mime};base64,${b64}`;

      let outBuf = "";
      const proc = cockpit.spawn(["python3", BACKEND, "upload_wallpaper"], { superuser: "require", err: "out" });
      proc.stream(chunk => { outBuf += chunk; });
      proc.input(JSON.stringify({ filename: file.name, data_b64: b64 }), false);
      proc.then(
        out => {
          const raw = (outBuf || out || "").trim();
          let res;
          try { res = JSON.parse(raw); } catch { return reject(new Error(raw || "Respuesta inválida del servidor")); }
          if (!res.ok) return reject(new Error(res.error || "Error subiendo imagen"));
          res.localDataUrl = localDataUrl;
          resolve(res);
        },
        (err, data) => {
          const raw = (outBuf || (typeof data === "string" ? data : "") || (err && (err.message || err.problem || String(err))) || "Error subiendo imagen").trim();
          reject(new Error(raw));
        }
      );
    };
    reader.readAsArrayBuffer(file);
  });
}

function refreshAllWallpaperSelects(activeSelect, selectedFilename) {
  const wps = state.wallpapers || [];
  document.querySelectorAll("#rules_container select.wp-select").forEach(sel => {
    const prevVal = (sel === activeSelect) ? selectedFilename : sel.value;
    const isKnown = wps.includes(prevVal);
    sel.innerHTML =
      wps.map(fn => `<option value="${escapeHtml(fn)}" ${fn === prevVal ? "selected" : ""}>${escapeHtml(fn)}</option>`).join("") +
      `<option value="__custom__" ${!isKnown ? "selected" : ""}>Otra imagen...</option>`;
    if (sel === activeSelect && isKnown) {
      sel.value = selectedFilename;
    }
  });
}

function populateWallpaperDatalist() {
  const dl = document.getElementById("wallpaper_datalist");
  if (!dl) return;
  dl.innerHTML = "";
  (state.wallpapers || []).forEach(fn => {
    const opt = document.createElement("option");
    opt.value = fn;
    dl.appendChild(opt);
  });
}

function updateCategoryState(catEl) {
  const chk = catEl.querySelector(".cat-chk");
  const badge = catEl.querySelector(".cat-badge");
  if (!chk || !badge) return;
  const selects = Array.from(catEl.querySelectorAll(".cat-body > .row > select"));
  const total = selects.length;
  const activeCount = selects.filter(s => s.value === "true").length;
  const configuredCount = selects.filter(s => s.value !== "unset").length;

  if (configuredCount === 0) {
    chk.checked = false;
    chk.indeterminate = false;
  } else if (activeCount === total) {
    chk.checked = true;
    chk.indeterminate = false;
  } else {
    chk.checked = false;
    chk.indeterminate = true;
  }
  badge.textContent = `${activeCount} / ${total} activadas`;
}

function renderSharedResourcesList(listEl, badgeEl) {
  badgeEl.textContent = `${currentSharedResources.length} ${currentSharedResources.length === 1 ? "recurso" : "recursos"}`;
  if (!currentSharedResources.length) {
    listEl.innerHTML = `<div class="share-empty">No hay recursos compartidos asignados en este GPO. Selecciona uno arriba y pulsa "+ Agregar recurso".</div>`;
    return;
  }

  listEl.innerHTML = "";
  currentSharedResources.forEach((sr, idx) => {
    const item = document.createElement("div");
    item.className = "share-item";
    const protoBadge = sr.protocol === "nfs" ? "badge-nfs" : "badge-smb";
    const modeBadge = sr.mode === "rw" ? "badge-rw" : "badge-ro";
    const modeLabel = sr.mode === "rw" ? "Lectura/Escritura (rw)" : "Solo lectura (ro)";
    item.innerHTML = `
      <div class="share-item-info">
        <div class="share-item-title">
          <span class="badge ${protoBadge}">${escapeHtml(sr.protocol.toUpperCase())}</span>
          <span>${escapeHtml(sr.name)}</span>
          <span class="badge ${modeBadge}">${escapeHtml(modeLabel)}</span>
        </div>
        <div class="share-item-src">${escapeHtml(sr.source)} &rarr; ~/Compartidos/${escapeHtml(sr.name)}</div>
      </div>
      <div class="share-item-actions">
        <select class="sr-row-mode" data-idx="${idx}">
          <option value="ro" ${sr.mode === "ro" ? "selected" : ""}>Solo lectura (ro)</option>
          <option value="rw" ${sr.mode === "rw" ? "selected" : ""}>Lectura/Escritura (rw)</option>
        </select>
        <button type="button" class="danger sm sr-row-del" data-idx="${idx}">Quitar</button>
      </div>
    `;
    item.querySelector(".sr-row-mode").addEventListener("change", (ev) => {
      currentSharedResources[idx].mode = ev.target.value;
      renderSharedResourcesList(listEl, badgeEl);
    });
    item.querySelector(".sr-row-del").addEventListener("click", () => {
      currentSharedResources.splice(idx, 1);
      renderSharedResourcesList(listEl, badgeEl);
    });
    listEl.appendChild(item);
  });
}

function buildSharedResourcesSection(initialShares) {
  currentSharedResources = Array.isArray(initialShares)
    ? initialShares.map(s => ({
        protocol: s.protocol === "nfs" ? "nfs" : "smb",
        name: String(s.name || ""),
        source: String(s.source || ""),
        mode: s.mode === "rw" ? "rw" : "ro",
        enabled: s.enabled !== false
      }))
    : [];

  const details = document.createElement("details");
  details.className = "cat";
  details.open = true;

  const summary = document.createElement("summary");
  summary.innerHTML = `
    <div class="cat-left">
      <span class="cat-arrow">&#9654;</span>
      <span>Recursos Compartidos de Red (Samba / NFS)</span>
    </div>
    <span class="badge sr-badge">0 recursos</span>
  `;

  const body = document.createElement("div");
  body.className = "cat-body-wide share-box";

  const detected = state.shares || [];
  const detectedKeys = new Set(detected.map(sh => `${sh.protocol}:${sh.source.toLowerCase()}`));
  const badgeEl = summary.querySelector(".sr-badge");

  const detectedBox = document.createElement("div");
  detectedBox.className = "share-list";

  const customBox = document.createElement("div");
  customBox.className = "share-divider";

  function updateBadge() {
    const activeCount = currentSharedResources.filter(x => x.enabled !== false).length;
    const totalCount = currentSharedResources.length;
    if (totalCount === 0) {
      badgeEl.textContent = "0 recursos";
    } else if (activeCount === totalCount) {
      badgeEl.textContent = `${totalCount} ${totalCount === 1 ? "recurso" : "recursos"}`;
    } else {
      badgeEl.textContent = `${activeCount}/${totalCount} activos`;
    }
  }

  function findResourceIndex(proto, source) {
    return currentSharedResources.findIndex(
      x => x.protocol === proto && x.source.toLowerCase() === source.toLowerCase()
    );
  }

  function renderDetectedRows() {
    detectedBox.innerHTML = "";
    if (!detected.length) {
      detectedBox.innerHTML = `<div class="share-empty">No se detectaron recursos en /etc/samba/smb.conf ni /etc/exports. Puedes agregar uno personalizado abajo.</div>`;
      return;
    }

    const head = document.createElement("div");
    head.className = "share-subhead";
    head.textContent = "Recursos detectados en el servidor (marca para incluir; puedes pausar o quitar cada recurso individualmente y luego pulsar Guardar GPO):";
    detectedBox.appendChild(head);

    detected.forEach(sh => {
      const idx = findResourceIndex(sh.protocol, sh.source);
      const isSelected = idx >= 0;
      const curItem = isSelected ? currentSharedResources[idx] : null;
      const isEnabled = curItem ? curItem.enabled !== false : true;
      const curMode = curItem ? curItem.mode : "ro";
      const curName = curItem ? curItem.name : sh.name;
      const srvLabel = sh.server_mode === "rw" ? "Servidor: R/W" : "Servidor: Solo lectura";
      const protoBadge = sh.protocol === "nfs" ? "badge-nfs" : "badge-smb";

      const row = document.createElement("div");
      row.className = "share-item" + (isSelected ? (isEnabled ? " is-active" : " is-paused") : "");
      const pausedBadge = (isSelected && !isEnabled) ? `<span class="badge badge-paused">Inactivo</span>` : "";
      const rowBtns = isSelected
        ? `<button type="button" class="sec sm sr-det-toggle">${isEnabled ? "Pausar" : "Activar"}</button>
           <button type="button" class="danger sm sr-det-remove">Quitar</button>`
        : "";
      row.innerHTML = `
        <div class="share-item-check">
          <input type="checkbox" class="sr-det-chk" ${isSelected ? "checked" : ""}>
          <div class="share-item-info">
            <div class="share-item-title">
              <span class="badge ${protoBadge}">${escapeHtml(sh.protocol.toUpperCase())}</span>
              <span>${escapeHtml(sh.name)}</span>
              <span class="badge ${sh.server_mode === "rw" ? "badge-rw" : "badge-ro"}">${srvLabel}</span>
              ${pausedBadge}
            </div>
            <div class="share-item-src">${escapeHtml(sh.source)}${sh.comment ? ` — ${escapeHtml(sh.comment)}` : ""}</div>
          </div>
        </div>
        <div class="share-item-actions">
          <select class="sr-det-mode" title="Permiso en los equipos">
            <option value="ro" ${curMode === "ro" ? "selected" : ""}>Solo lectura (ro)</option>
            <option value="rw" ${curMode === "rw" ? "selected" : ""}>Lectura/Escritura (rw)</option>
          </select>
          <input type="text" class="share-name-input sr-det-name" value="${escapeHtml(curName)}" placeholder="Carpeta visible" title="Nombre en ~/Compartidos/">
          ${rowBtns}
        </div>
      `;

      const chk = row.querySelector(".sr-det-chk");
      const modeSel = row.querySelector(".sr-det-mode");
      const nameInp = row.querySelector(".sr-det-name");

      function syncRowToState(rerender = false) {
        const curIdx = findResourceIndex(sh.protocol, sh.source);
        if (chk.checked) {
          const prevEnabled = curIdx >= 0 ? currentSharedResources[curIdx].enabled !== false : true;
          const entry = {
            protocol: sh.protocol,
            name: nameInp.value.trim() || sh.name,
            source: sh.source,
            mode: modeSel.value === "rw" ? "rw" : "ro",
            enabled: prevEnabled
          };
          if (curIdx >= 0) currentSharedResources[curIdx] = entry;
          else currentSharedResources.push(entry);
        } else {
          if (curIdx >= 0) currentSharedResources.splice(curIdx, 1);
        }
        updateBadge();
        if (rerender) renderDetectedRows();
      }

      chk.addEventListener("change", () => syncRowToState(true));
      modeSel.addEventListener("change", () => {
        if (!chk.checked) chk.checked = true;
        syncRowToState(true);
      });
      nameInp.addEventListener("input", () => {
        if (chk.checked) syncRowToState(false);
      });

      const toggleBtn = row.querySelector(".sr-det-toggle");
      if (toggleBtn) {
        toggleBtn.addEventListener("click", () => {
          const curIdx = findResourceIndex(sh.protocol, sh.source);
          if (curIdx >= 0) {
            currentSharedResources[curIdx].enabled = !(currentSharedResources[curIdx].enabled !== false);
            updateBadge();
            renderDetectedRows();
          }
        });
      }
      const removeBtn = row.querySelector(".sr-det-remove");
      if (removeBtn) {
        removeBtn.addEventListener("click", () => {
          const curIdx = findResourceIndex(sh.protocol, sh.source);
          if (curIdx >= 0) {
            currentSharedResources.splice(curIdx, 1);
            updateBadge();
            renderDetectedRows();
          }
        });
      }

      detectedBox.appendChild(row);
    });
  }

  customBox.innerHTML = `
    <div class="share-subhead">Recursos personalizados adicionales (otro servidor SMB o NFS):</div>
    <div id="sr_custom_list" class="share-list"></div>
    <div class="toolbar">
      <div class="field field-sm">
        <label for="sr_custom_proto">Protocolo</label>
        <select id="sr_custom_proto">
          <option value="smb">Samba (SMB)</option>
          <option value="nfs">NFS</option>
        </select>
      </div>
      <div class="field">
        <label for="sr_custom_src">Ruta de red</label>
        <input type="text" id="sr_custom_src" placeholder="//servidor/recurso o servidor:/srv/nfs">
      </div>
      <div class="field field-sm">
        <label for="sr_custom_mode">Permiso</label>
        <select id="sr_custom_mode">
          <option value="ro" selected>Solo lectura (ro)</option>
          <option value="rw">Lectura/Escritura (rw)</option>
        </select>
      </div>
      <div class="field field-sm">
        <label for="sr_custom_name">Carpeta visible</label>
        <input type="text" id="sr_custom_name" placeholder="Ej: Biblioteca">
      </div>
      <button type="button" id="sr_add_custom_btn" class="sec">+ Agregar</button>
    </div>
  `;

  const customListEl = customBox.querySelector("#sr_custom_list");
  const customProto = customBox.querySelector("#sr_custom_proto");
  const customSrc = customBox.querySelector("#sr_custom_src");
  const customMode = customBox.querySelector("#sr_custom_mode");
  const customName = customBox.querySelector("#sr_custom_name");

  function renderCustomRows() {
    customListEl.innerHTML = "";
    const customItems = currentSharedResources.filter(
      x => !detectedKeys.has(`${x.protocol}:${x.source.toLowerCase()}`)
    );
    customItems.forEach(sr => {
      const isEnabled = sr.enabled !== false;
      const item = document.createElement("div");
      item.className = "share-item " + (isEnabled ? "is-active" : "is-paused");
      const protoBadge = sr.protocol === "nfs" ? "badge-nfs" : "badge-smb";
      const pausedBadge = !isEnabled ? `<span class="badge badge-paused">Inactivo</span>` : "";
      item.innerHTML = `
        <div class="share-item-info">
          <div class="share-item-title">
            <span class="badge ${protoBadge}">${escapeHtml(sr.protocol.toUpperCase())}</span>
            <span>${escapeHtml(sr.name)}</span>
            ${pausedBadge}
          </div>
          <div class="share-item-src">${escapeHtml(sr.source)} &rarr; ~/Compartidos/${escapeHtml(sr.name)}</div>
        </div>
        <div class="share-item-actions">
          <select class="sr-row-mode">
            <option value="ro" ${sr.mode === "ro" ? "selected" : ""}>Solo lectura (ro)</option>
            <option value="rw" ${sr.mode === "rw" ? "selected" : ""}>Lectura/Escritura (rw)</option>
          </select>
          <button type="button" class="sec sm sr-row-toggle">${isEnabled ? "Pausar" : "Activar"}</button>
          <button type="button" class="danger sm sr-row-del">Quitar</button>
        </div>
      `;
      item.querySelector(".sr-row-mode").addEventListener("change", (ev) => {
        const curIdx = findResourceIndex(sr.protocol, sr.source);
        if (curIdx >= 0) currentSharedResources[curIdx].mode = ev.target.value === "rw" ? "rw" : "ro";
      });
      item.querySelector(".sr-row-toggle").addEventListener("click", () => {
        const curIdx = findResourceIndex(sr.protocol, sr.source);
        if (curIdx >= 0) {
          currentSharedResources[curIdx].enabled = !(currentSharedResources[curIdx].enabled !== false);
          renderCustomRows();
          updateBadge();
        }
      });
      item.querySelector(".sr-row-del").addEventListener("click", () => {
        const curIdx = findResourceIndex(sr.protocol, sr.source);
        if (curIdx >= 0) currentSharedResources.splice(curIdx, 1);
        renderCustomRows();
        updateBadge();
      });
      customListEl.appendChild(item);
    });
  }

  customBox.querySelector("#sr_add_custom_btn").addEventListener("click", () => {
    const protocol = customProto.value;
    const source = customSrc.value.trim();
    if (!source) return alert("Escribe la ruta de red del recurso.");
    if (protocol === "smb" && !source.startsWith("//")) return alert("Las rutas Samba deben empezar por //servidor/recurso");
    if (protocol === "nfs" && !source.includes(":")) return alert("Las rutas NFS deben tener el formato servidor:/ruta");
    const name = customName.value.trim() || source.replace(/\/+$/, "").split("/").pop() || "recurso";
    const mode = customMode.value === "rw" ? "rw" : "ro";
    const curIdx = findResourceIndex(protocol, source);
    const entry = { protocol, name, source, mode, enabled: true };
    if (curIdx >= 0) currentSharedResources[curIdx] = entry;
    else currentSharedResources.push(entry);
    customSrc.value = "";
    customName.value = "";
    customMode.value = "ro";
    renderDetectedRows();
    renderCustomRows();
    updateBadge();
  });

  body.appendChild(detectedBox);
  body.appendChild(customBox);
  details.appendChild(summary);
  details.appendChild(body);

  renderDetectedRows();
  renderCustomRows();
  updateBadge();
  return details;
}

function renderRuleInputs(scope, rules) {
  const container = document.getElementById("rules_container");
  container.innerHTML = "";
  const categories = TREE_BY_SCOPE[scope] || [];

  categories.forEach(cat => {
    const details = document.createElement("details");
    details.className = "cat";
    if (cat.open) details.open = true;

    const summary = document.createElement("summary");
    summary.innerHTML = `
      <div class="cat-left">
        <span class="cat-arrow">&#9654;</span>
        <input type="checkbox" class="cat-chk" title="Activar o limpiar todo el grupo">
        <span>${escapeHtml(cat.title)}</span>
      </div>
      <span class="badge cat-badge">0 / ${cat.items.length}</span>
    `;

    const masterChk = summary.querySelector(".cat-chk");
    masterChk.addEventListener("click", (ev) => {
      ev.stopPropagation();
      const targetVal = masterChk.checked ? "true" : "unset";
      details.querySelectorAll(".cat-body > .row > select[data-key]").forEach(s => {
        s.value = targetVal;
        s.dispatchEvent(new Event("change"));
      });
      updateCategoryState(details);
    });

    const body = document.createElement("div");
    body.className = "cat-body";

    cat.items.forEach(r => {
      const val = rules[r.key];
      const strVal = (val === true) ? "true" : (val === false ? "false" : "unset");
      const row = document.createElement("div");
      row.className = "row";
      const curPath = String(rules[r.pathKey] ?? r.defaultPath ?? "");
      let pathHtml = "";
      if (r.pathKey && r.isWallpaper) {
        const wps = state.wallpapers || [];
        const isKnown = wps.includes(curPath);
        const wpOpts = wps.map(fn => `<option value="${escapeHtml(fn)}" ${fn === curPath ? "selected" : ""}>${escapeHtml(fn)}</option>`).join("");
        pathHtml = `
          <div class="path-row">
            <label class="path-label">${escapeHtml(r.pathLabel || "Imagen en servidor")}:</label>
            <select class="wp-select">
              ${wpOpts}
              <option value="__custom__" ${!isKnown ? "selected" : ""}>Otra imagen...</option>
            </select>
            <input type="text"
                   class="path-input${isKnown ? " is-hidden" : ""}"
                   data-path-key="${escapeHtml(r.pathKey)}"
                   value="${escapeHtml(curPath)}"
                   placeholder="${escapeHtml(r.pathPlaceholder || "sddm-login.jpg")}">
            <label class="wp-upload-btn" title="Subir imagen JPG, PNG o WebP a /srv/samba/wallpaper">
              📤 Subir imagen
              <input type="file" class="wp-file-input" accept=".jpg,.jpeg,.png,.webp,image/jpeg,image/png,image/webp">
            </label>
          </div>
          <div class="wp-preview-wrap">
            <div class="wp-preview-box wp-dropzone" title="Arrastra aquí una imagen JPG, PNG o WebP para subirla al servidor">Arrastra imagen aquí</div>
            <div class="wp-preview-meta"></div>
          </div>
        `;
      } else if (r.pathKey) {
        pathHtml = `
          <div class="path-row">
            <label class="path-label">${escapeHtml(r.pathLabel || "Archivo en servidor")}:</label>
            <input type="text"
                   class="path-input"
                   data-path-key="${escapeHtml(r.pathKey)}"
                   value="${escapeHtml(curPath)}"
                   placeholder="${escapeHtml(r.pathPlaceholder || "sddm-login.jpg")}">
          </div>
        `;
      }
      let numHtml = "";
      if (Array.isArray(r.numFields) && r.numFields.length) {
        const showNums = !r.showNumWhen || strVal === r.showNumWhen;
        const fieldsHtml = r.numFields.map(nf => {
          const nv = (rules[nf.key] !== undefined && rules[nf.key] !== null) ? rules[nf.key] : nf.defaultVal;
          return `
            <label class="num-group">
              <span class="path-label">${escapeHtml(nf.label)}:</span>
              <input type="number" class="num-input" data-num-key="${escapeHtml(nf.key)}" value="${escapeHtml(nv)}" min="${nf.min}" max="${nf.max}">
            </label>
          `;
        }).join("");
        numHtml = `<div class="num-row${showNums ? "" : " is-hidden"}">${fieldsHtml}</div>`;
      }
      let textHtml = "";
      if (Array.isArray(r.textFields) && r.textFields.length) {
        const showTexts = !r.showTextWhen || strVal === r.showTextWhen;
        const fieldsHtml = r.textFields.map(tf => {
          const tv = String(rules[tf.key] ?? tf.defaultVal ?? "");
          if (tf.multiline) {
            return `
              <label class="text-group">
                <span class="path-label">${escapeHtml(tf.label)}:</span>
                <textarea class="gpo-textarea" rows="3" data-text-key="${escapeHtml(tf.key)}" placeholder="${escapeHtml(tf.placeholder || "")}">${escapeHtml(tv)}</textarea>
              </label>
            `;
          }
          const inpType = tf.inputType || "text";
          return `
            <label class="text-group">
              <span class="path-label">${escapeHtml(tf.label)}:</span>
              <input type="${escapeHtml(inpType)}" class="gpo-text-input" data-text-key="${escapeHtml(tf.key)}" value="${escapeHtml(tv)}" placeholder="${escapeHtml(tf.placeholder || "")}">
            </label>
          `;
        }).join("");
        textHtml = `<div class="text-row${showTexts ? "" : " is-hidden"}">${fieldsHtml}</div>`;
      }
      const trueLbl = r.trueLabel || "Activada";
      const falseLbl = r.falseLabel || "Desactivada";
      row.innerHTML = `
        <div>
          <span>${escapeHtml(r.title)}</span> <code>${escapeHtml(r.code)}</code>
          <small>${escapeHtml(r.desc)}</small>
          ${pathHtml}
          ${numHtml}
          ${textHtml}
        </div>
        <select data-key="${escapeHtml(r.key)}">
          <option value="unset" ${strVal === "unset" ? "selected" : ""}>No configurada</option>
          <option value="true" ${strVal === "true" ? "selected" : ""}>${escapeHtml(trueLbl)}</option>
          <option value="false" ${strVal === "false" ? "selected" : ""}>${escapeHtml(falseLbl)}</option>
        </select>
      `;
      const wpSel = row.querySelector(".wp-select");
      const previewBox = row.querySelector(".wp-preview-box");
      const previewMeta = row.querySelector(".wp-preview-meta");
      const keySel = row.querySelector("select[data-key]");
      if (wpSel) {
        const wpInp = row.querySelector("input[data-path-key]");
        const wpFile = row.querySelector(".wp-file-input");
        if (previewBox) renderWallpaperPreview(wpInp.value, previewBox, previewMeta);
        wpSel.addEventListener("change", () => {
          if (wpSel.value === "__custom__") {
            wpInp.classList.remove("is-hidden");
            wpInp.focus();
          } else {
            wpInp.value = wpSel.value;
            wpInp.classList.add("is-hidden");
            if (previewBox) renderWallpaperPreview(wpInp.value, previewBox, previewMeta);
            if (wpSel.value && keySel && keySel.value === "unset") {
              keySel.value = "true";
              keySel.dispatchEvent(new Event("change"));
            }
          }
        });
        wpInp.addEventListener("change", () => {
          if (previewBox) renderWallpaperPreview(wpInp.value, previewBox, previewMeta);
        });

        const handleFileUpload = async (file) => {
          if (!file) return;
          if (previewMeta) previewMeta.textContent = `Subiendo ${file.name}...`;
          try {
            const res = await uploadWallpaperToServer(file);
            state.wallpapers = res.wallpapers || state.wallpapers;
            wpThumbCache.set(res.filename, res.localDataUrl);
            refreshAllWallpaperSelects(wpSel, res.filename);
            wpInp.value = res.filename;
            wpInp.classList.add("is-hidden");
            if (previewBox) {
              previewBox.innerHTML = `<img class="wp-preview-img" src="${res.localDataUrl}" alt="${escapeHtml(res.filename)}">`;
            }
            if (previewMeta) previewMeta.textContent = `${res.filename} (${Math.round((res.size || 0) / 1024)} KB)`;
            if (keySel && keySel.value === "unset") {
              keySel.value = "true";
              keySel.dispatchEvent(new Event("change"));
            }
            showToast(`Imagen "${res.filename}" subida a /srv/samba/wallpaper (pulsa Guardar GPO)`);
          } catch (err) {
            if (previewMeta) previewMeta.textContent = wpInp.value || "";
            alert("No se pudo subir la imagen: " + (err.message || err));
          }
        };

        if (wpFile) {
          wpFile.addEventListener("change", () => {
            const f = wpFile.files && wpFile.files[0];
            wpFile.value = "";
            handleFileUpload(f);
          });
        }
        if (previewBox) {
          previewBox.addEventListener("dragover", (ev) => {
            ev.preventDefault();
            previewBox.classList.add("is-dragover");
          });
          previewBox.addEventListener("dragleave", () => {
            previewBox.classList.remove("is-dragover");
          });
          previewBox.addEventListener("drop", (ev) => {
            ev.preventDefault();
            previewBox.classList.remove("is-dragover");
            const f = ev.dataTransfer && ev.dataTransfer.files && ev.dataTransfer.files[0];
            handleFileUpload(f);
          });
        }
      }
      const numRowEl = row.querySelector(".num-row");
      const textRowEl = row.querySelector(".text-row");
      keySel.addEventListener("change", () => {
        if (numRowEl && r.showNumWhen) {
          numRowEl.classList.toggle("is-hidden", keySel.value !== r.showNumWhen);
        }
        if (textRowEl && r.showTextWhen) {
          textRowEl.classList.toggle("is-hidden", keySel.value !== r.showTextWhen);
        }
        updateCategoryState(details);
      });
      body.appendChild(row);
    });

    details.appendChild(summary);
    details.appendChild(body);
    container.appendChild(details);
    updateCategoryState(details);
  });

  container.appendChild(buildSharedResourcesSection(rules.shared_resources));

  if (scope === "user") {
    container.appendChild(buildLogonScriptsSection(rules.logon_scripts, rules.logon_scripts_enabled));
    const tip = document.createElement("div");
    tip.className = "gpo-tip";
    tip.textContent = "Consejo: las acciones temporales de clase (Modo Evaluación sin internet/USB, bloqueo ¡Atención!, silenciar o apagar equipos) se controlan en tiempo real desde el panel Aula Vigía v2.";
    container.appendChild(tip);
  } else {
    currentLogonScripts = [];
  }
}

function _scriptStateOf(s) {
  if (s && (s.state === "enabled" || s.state === "disabled" || s.state === "unset")) {
    return s.state;
  }
  return s && s.enabled === false ? "disabled" : "enabled";
}

function buildLogonScriptsSection(existingScripts, masterEnabled) {
  currentLogonScripts = Array.isArray(existingScripts)
    ? existingScripts.map(s => {
        const st = _scriptStateOf(s);
        return {
          name: String(s.name || "").trim(),
          code: String(s.code || ""),
          state: st,
          enabled: st === "enabled"
        };
      }).filter(s => s.name)
    : [];

  let initialMaster = "unset";
  if (masterEnabled === true) initialMaster = "true";
  else if (masterEnabled === false) initialMaster = "false";
  else if (currentLogonScripts.length > 0) initialMaster = "true";

  const details = document.createElement("details");
  details.className = "cat";
  details.open = currentLogonScripts.length > 0 || initialMaster !== "unset";

  const summary = document.createElement("summary");
  summary.innerHTML = `
    <span class="cat-left"><span class="cat-arrow">▶</span> Scripts de inicio de sesión (Autostart / Usuario)</span>
    <span class="badge" id="ls_count_badge">No configurada</span>
  `;

  const body = document.createElement("div");
  body.className = "cat-body-wide";

  const masterRow = document.createElement("div");
  masterRow.className = "row ls-master-row";
  masterRow.innerHTML = `
    <div>
      <span>Ejecutar scripts de inicio de sesión</span> <code>logon_scripts_enabled</code>
      <small>Interruptor general de esta sección. Al desactivarlo se detienen todos los scripts sin alterar el estado individual (Activado / Desactivado / No configurado) de cada uno.</small>
    </div>
    <select data-key="logon_scripts_enabled" id="ls_master_select">
      <option value="unset" ${initialMaster === "unset" ? "selected" : ""}>No configurada</option>
      <option value="true" ${initialMaster === "true" ? "selected" : ""}>Activada</option>
      <option value="false" ${initialMaster === "false" ? "selected" : ""}>Desactivada</option>
    </select>
  `;
  const masterSel = masterRow.querySelector("#ls_master_select");

  const masterNotice = document.createElement("div");
  masterNotice.className = "ls-master-notice is-hidden";
  masterNotice.textContent = "Política desactivada globalmente: ningún script se ejecutará, pero sus estados individuales se conservan intactos para cuando vuelvas a activarla.";

  const intro = document.createElement("div");
  intro.className = "share-subhead";
  intro.textContent = "Se ejecutan en segundo plano al iniciar sesión (sin privilegios root y con prioridad mínima nice/ionice). Se acumulan según precedencia de GPO.";

  const listEl = document.createElement("div");
  listEl.className = "ls-list";

  const addBar = document.createElement("div");
  addBar.className = "toolbar";
  addBar.innerHTML = `
    <div class="field">
      <label for="ls_new_name">Nombre del script</label>
      <input type="text" id="ls_new_name" placeholder="ej. mi_script_sesion">
    </div>
    <button type="button" id="ls_add_btn" class="sec">+ Agregar script</button>
  `;

  function updateBadge() {
    const badge = summary.querySelector("#ls_count_badge");
    const activeCount = currentLogonScripts.filter(s => _scriptStateOf(s) === "enabled").length;
    const disabledCount = currentLogonScripts.filter(s => _scriptStateOf(s) === "disabled").length;
    const unsetCount = currentLogonScripts.length - activeCount - disabledCount;
    const mVal = masterSel.value;

    masterNotice.classList.toggle("is-hidden", mVal !== "false");
    listEl.classList.toggle("is-master-off", mVal === "false");

    const parts = [];
    if (activeCount > 0) parts.push(`${activeCount} ${activeCount === 1 ? "activo" : "activos"}`);
    if (disabledCount > 0) parts.push(`${disabledCount} desactivado${disabledCount === 1 ? "" : "s"}`);
    if (unsetCount > 0) parts.push(`${unsetCount} sin config.`);

    if (mVal === "false") {
      badge.textContent = parts.length ? `Desactivada (${parts.join(" · ")})` : "Desactivada";
      badge.className = "badge badge-paused";
      return;
    }
    if (mVal === "unset" && currentLogonScripts.length === 0) {
      badge.textContent = "No configurada";
      badge.className = "badge badge-ro";
      return;
    }
    badge.textContent = parts.length ? parts.join(" · ") : "0 scripts";
    badge.className = "badge " + (mVal === "true" && activeCount > 0 ? "badge-nfs" : "badge-ro");
  }

  masterSel.addEventListener("change", () => {
    updateBadge();
  });

  function renderScriptRows() {
    listEl.innerHTML = "";
    if (!currentLogonScripts.length) {
      listEl.innerHTML = `<div class="share-empty">Sin scripts configurados en este GPO.</div>`;
      updateBadge();
      return;
    }
    currentLogonScripts.forEach((sc, idx) => {
      const st = _scriptStateOf(sc);
      const badgeClass = st === "enabled" ? "badge-nfs" : (st === "disabled" ? "badge-paused" : "badge-ro");
      const badgeLabel = st === "enabled" ? "Activado" : (st === "disabled" ? "Desactivado" : "No configurado");
      const cardClass = st === "enabled" ? "is-active" : (st === "disabled" ? "is-paused" : "is-unset");
      const card = document.createElement("div");
      card.className = `ls-item ${cardClass}`;
      card.innerHTML = `
        <div class="ls-head">
          <div class="ls-head-left">
            <span class="badge ${badgeClass}">${badgeLabel}</span>
            <input type="text" class="ls-name" value="${escapeHtml(sc.name)}" placeholder="nombre_del_script">
          </div>
          <div class="share-item-actions">
            <select class="ls-state" aria-label="Estado del script">
              <option value="unset" ${st === "unset" ? "selected" : ""}>No configurado</option>
              <option value="enabled" ${st === "enabled" ? "selected" : ""}>Activado</option>
              <option value="disabled" ${st === "disabled" ? "selected" : ""}>Desactivado</option>
            </select>
            <button type="button" class="danger sm ls-del">Quitar</button>
          </div>
        </div>
        <textarea class="ls-code" rows="6" spellcheck="false" placeholder="#!/usr/bin/env bash&#10;# Comandos a ejecutar al iniciar sesión..."></textarea>
      `;
      const nameInp = card.querySelector(".ls-name");
      const codeArea = card.querySelector(".ls-code");
      const stateSel = card.querySelector(".ls-state");
      codeArea.value = sc.code || "";
      nameInp.addEventListener("input", () => {
        currentLogonScripts[idx].name = nameInp.value.trim();
      });
      codeArea.addEventListener("input", () => {
        currentLogonScripts[idx].code = codeArea.value;
      });
      stateSel.addEventListener("change", () => {
        currentLogonScripts[idx].state = stateSel.value;
        currentLogonScripts[idx].enabled = stateSel.value === "enabled";
        renderScriptRows();
      });
      card.querySelector(".ls-del").addEventListener("click", () => {
        currentLogonScripts.splice(idx, 1);
        renderScriptRows();
      });
      listEl.appendChild(card);
    });
    updateBadge();
  }

  const newNameInp = addBar.querySelector("#ls_new_name");
  addBar.querySelector("#ls_add_btn").addEventListener("click", () => {
    const raw = (newNameInp.value || "").trim() || `script_${currentLogonScripts.length + 1}`;
    const cleanName = raw.replace(/[^A-Za-z0-9._-]+/g, "_").replace(/^[._-]+|[._-]+$/g, "").slice(0, 48) || `script_${currentLogonScripts.length + 1}`;
    if (currentLogonScripts.some(s => s.name.toLowerCase() === cleanName.toLowerCase())) {
      alert(`Ya existe un script llamado "${cleanName}" en este GPO.`);
      return;
    }
    currentLogonScripts.push({
      name: cleanName,
      code: "#!/usr/bin/env bash\n",
      state: "enabled",
      enabled: true
    });
    if (masterSel.value === "unset") {
      masterSel.value = "true";
    }
    newNameInp.value = "";
    details.open = true;
    renderScriptRows();
  });

  body.appendChild(masterRow);
  body.appendChild(masterNotice);
  body.appendChild(intro);
  body.appendChild(listEl);
  body.appendChild(addBar);
  details.appendChild(summary);
  details.appendChild(body);
  renderScriptRows();
  return details;
}

function renderGpoList() {
  const box = document.getElementById("gpo_list");
  box.innerHTML = "";
  state.gpos.forEach(g => {
    const div = document.createElement("div");
    div.className = "gpo-item" + (g.id === currentGpoId ? " active" : "");
    div.innerHTML = `<div><strong>${escapeHtml(g.name)}</strong></div><span class="badge">${g.scope === "machine" ? "Equipo" : "Usuario"}</span>`;
    div.addEventListener("click", () => openGpoEditor(g));
    box.appendChild(div);
  });

  const linkSel = document.getElementById("link_gpo");
  linkSel.innerHTML = "";
  state.gpos.forEach(g => {
    const opt = document.createElement("option");
    opt.value = g.id;
    opt.textContent = `${g.name} (${g.scope === "machine" ? "Equipo" : "Usuario"})`;
    linkSel.appendChild(opt);
  });
}

function openGpoEditor(gpo) {
  currentGpoId = gpo ? gpo.id : null;
  document.getElementById("gpo_name").value = gpo ? gpo.name : "";
  const scopeSel = document.getElementById("gpo_scope");
  scopeSel.value = gpo ? gpo.scope : "user";
  scopeSel.disabled = Boolean(gpo);
  document.getElementById("btn_del_gpo").classList.toggle("is-hidden", !gpo);
  renderRuleInputs(scopeSel.value, gpo ? gpo.rules : {});
  renderGpoList();
}

function saveGpo() {
  const name = document.getElementById("gpo_name").value.trim();
  if (!name) return alert("Escribe un nombre para el GPO");
  const scope = document.getElementById("gpo_scope").value;
  const rules = {};
  document.querySelectorAll("#rules_container select[data-key]").forEach(sel => {
    rules[sel.dataset.key] = (sel.value === "true") ? true : (sel.value === "false" ? false : null);
  });
  document.querySelectorAll("#rules_container input[data-path-key]").forEach(inp => {
    const row = inp.closest(".row");
    const parentSel = row ? row.querySelector("select[data-key]") : null;
    if (parentSel && parentSel.value !== "true") {
      return;
    }
    rules[inp.dataset.pathKey] = inp.value.trim();
  });
  document.querySelectorAll("#rules_container input[data-num-key]").forEach(inp => {
    const numRow = inp.closest(".num-row");
    if (numRow && numRow.classList.contains("is-hidden")) {
      return;
    }
    const val = parseInt(inp.value, 10);
    if (!Number.isNaN(val)) {
      rules[inp.dataset.numKey] = val;
    }
  });
  document.querySelectorAll("#rules_container [data-text-key]").forEach(inp => {
    const textRow = inp.closest(".text-row");
    if (textRow && textRow.classList.contains("is-hidden")) {
      return;
    }
    const val = inp.value.trim();
    if (val) {
      rules[inp.dataset.textKey] = val;
    }
  });
  if (currentSharedResources.length > 0) {
    rules.shared_resources = currentSharedResources;
  }
  if (scope === "user" && currentLogonScripts.length > 0) {
    rules.logon_scripts = currentLogonScripts
      .map(s => {
        const st = _scriptStateOf(s);
        return {
          name: String(s.name || "").trim(),
          code: String(s.code || ""),
          state: st,
          enabled: st === "enabled"
        };
      })
      .filter(s => s.name && (s.state !== "enabled" || s.code.trim()));
  }

  cockpit.spawn(["python3", BACKEND, "save_gpo", JSON.stringify({ id: currentGpoId, name, scope, rules })], { superuser: "require" })
    .then(out => {
      currentGpoId = JSON.parse(out).id;
      showToast(`GPO "${name}" guardado en SYSVOL`);
      loadState();
    })
    .catch(err => alert("Error guardando GPO: " + err));
}

function deleteGpo() {
  if (!currentGpoId) return;
  if (!confirm("¿Eliminar este GPO y quitar todos sus vínculos en el dominio?")) return;
  cockpit.spawn(["python3", BACKEND, "delete_gpo", currentGpoId], { superuser: "require" })
    .then(() => {
      currentGpoId = null;
      showToast("GPO y vínculos eliminados");
      loadState(true);
    })
    .catch(err => alert("Error eliminando GPO: " + err));
}

function populateLinkTargets() {
  const type = document.getElementById("link_type").value;
  const sel = document.getElementById("link_target");
  sel.innerHTML = "";
  (state.tree[type] || []).forEach(it => {
    const opt = document.createElement("option");
    opt.value = it.id;
    opt.textContent = it.label;
    sel.appendChild(opt);
  });
}

function renderInventory() {
  const tbody = document.getElementById("inventory_body");
  if (!tbody) return;
  tbody.innerHTML = "";
  const items = state.inventory || [];
  if (!items.length) {
    tbody.innerHTML = `<tr><td colspan="5">Sin reportes de equipos todavía.</td></tr>`;
    return;
  }
  items.forEach(it => {
    const tr = document.createElement("tr");
    const ok = Boolean(it.ok);
    const invUser = it.user || it.last_user || "";
    const invPolicy = it.policy || it.last_mode || "";
    const modeInfo = invUser
      ? `${invUser}${invPolicy ? ` (${invPolicy})` : ""}`
      : (invPolicy || "-");
    const statusText = ok ? "OK" : `Error: ${it.error || "fallo"}`;
    tr.innerHTML = `
      <td><strong>${escapeHtml(it.host || "-")}</strong></td>
      <td><span class="badge">v${escapeHtml(it.version || "?")}</span></td>
      <td>${escapeHtml(modeInfo)}</td>
      <td>${escapeHtml(it.timestamp || "-")}</td>
      <td><span class="${ok ? "status-on" : "status-off"}">${escapeHtml(statusText)}</span></td>
    `;
    tbody.appendChild(tr);
  });
}

function renderLinks() {
  const tbody = document.getElementById("links_body");
  tbody.innerHTML = "";
  const gpoMap = Object.fromEntries(state.gpos.map(g => [g.id, g.name]));
  if (!state.links.length) {
    tbody.innerHTML = `<tr><td colspan="4">No hay vínculos creados todavía.</td></tr>`;
    return;
  }
  state.links.forEach(l => {
    const tr = document.createElement("tr");
    tr.innerHTML = `
      <td><strong>${escapeHtml(l.target_label)}</strong></td>
      <td>${escapeHtml(gpoMap[l.gpo_id] || l.gpo_id)}</td>
      <td><span class="${l.enabled ? "status-on" : "status-off"}">${l.enabled ? "Habilitado" : "Deshabilitado"}</span></td>
      <td>
        <button class="sec sm" data-act="toggle" data-id="${escapeHtml(l.id)}">${l.enabled ? "Pausar" : "Activar"}</button>
        <button class="danger sm" data-act="del" data-id="${escapeHtml(l.id)}">Quitar</button>
      </td>
    `;
    tbody.appendChild(tr);
  });

  tbody.querySelectorAll("button").forEach(btn => {
    btn.addEventListener("click", () => {
      const cmd = btn.dataset.act === "toggle" ? "toggle_link" : "remove_link";
      cockpit.spawn(["python3", BACKEND, cmd, btn.dataset.id], { superuser: "require" })
        .then(() => { showToast("Vínculo actualizado"); loadState(); });
    });
  });
}

function addLink() {
  const tSel = document.getElementById("link_target");
  const gpoId = document.getElementById("link_gpo").value;
  if (!tSel.value || !gpoId) return;
  const payload = {
    target_type: document.getElementById("link_type").value,
    target_id: tSel.value,
    target_label: tSel.options[tSel.selectedIndex].textContent,
    gpo_id: gpoId
  };
  cockpit.spawn(["python3", BACKEND, "add_link", JSON.stringify(payload)], { superuser: "require" })
    .then(() => { showToast("Vínculo aplicado en SYSVOL"); loadState(); });
}

function renderAdminRequiredNotice(errText) {
  const box = document.getElementById("gpo_list");
  if (!box) return;
  box.innerHTML = "";
  const div = document.createElement("div");
  div.className = "admin-notice";
  const msg = document.createElement("p");
  msg.textContent = "Activa 'Acceso administrativo' en la barra superior de Cockpit para leer y gestionar las políticas de Active Directory.";
  const detail = document.createElement("small");
  detail.textContent = errText ? String(errText) : "";
  const btn = document.createElement("button");
  btn.type = "button";
  btn.className = "sec sm";
  btn.textContent = "Reintentar ahora";
  btn.addEventListener("click", () => loadState(true));
  div.appendChild(msg);
  if (errText) div.appendChild(detail);
  div.appendChild(btn);
  box.appendChild(div);
}

function loadState(resetEditor) {
  cockpit.spawn(["python3", BACKEND, "state"], { superuser: "require" })
    .then(out => {
      state = JSON.parse(out);
      const titleEl = document.getElementById("gpo_page_title");
      if (titleEl && state.domain) {
        titleEl.textContent = `Consola de Directivas de Grupo Linux — ${String(state.domain).toUpperCase()}`;
      }
      populateWallpaperDatalist();
      populateLinkTargets();
      renderLinks();
      renderInventory();
      if (resetEditor || (!currentGpoId && state.gpos.length)) {
        openGpoEditor(state.gpos[0]);
      } else {
        const cur = state.gpos.find(g => g.id === currentGpoId);
        if (cur) {
          openGpoEditor(cur);
        } else {
          renderGpoList();
        }
      }
    })
    .catch(err => renderAdminRequiredNotice(err && err.message ? err.message : err));
}

document.addEventListener("DOMContentLoaded", () => {
  document.getElementById("btn_new_gpo").addEventListener("click", () => openGpoEditor(null));
  document.getElementById("gpo_scope").addEventListener("change", e => renderRuleInputs(e.target.value, {}));
  document.getElementById("btn_save_gpo").addEventListener("click", saveGpo);
  document.getElementById("btn_del_gpo").addEventListener("click", deleteGpo);
  document.getElementById("link_type").addEventListener("change", populateLinkTargets);
  document.getElementById("btn_add_link").addEventListener("click", addLink);
  document.getElementById("btn_refresh_inv").addEventListener("click", () => { loadState(); showToast("Inventario actualizado"); });
  if (typeof cockpit !== "undefined" && cockpit.permission) {
    const adminPerm = cockpit.permission({ admin: true });
    adminPerm.addEventListener("changed", () => {
      if (adminPerm.allowed) loadState(true);
    });
  }
  loadState(true);
});
