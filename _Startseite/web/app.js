'use strict';

const TOKEN = document.querySelector('meta[name="api-token"]').content;
const $ = (sel, root = document) => root.querySelector(sel);

const state = {
  data: null,
  games: [],
  category: 'all',
  type: 'all',
  onlyExtras: false,
  search: '',
  sort: localStorage.getItem('gl.sort') || 'name',
  current: null,
};

/* ---------------------------------------------------------------- Hilfen */

function esc(s) {
  return String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

function fmtSize(bytes) {
  if (!bytes) return '–';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  let i = 0, n = bytes;
  while (n >= 1024 && i < units.length - 1) { n /= 1024; i++; }
  return n.toLocaleString('de-DE', { maximumFractionDigits: n < 10 && i >= 3 ? 1 : 0 }) + ' ' + units[i];
}

function hashHue(s) {
  let h = 0;
  for (const ch of s) h = (h * 31 + ch.charCodeAt(0)) >>> 0;
  return h % 360;
}

function initials(title) {
  return title.replace(/[^\p{L}\p{N} ]/gu, ' ').split(/\s+/).filter(Boolean)
    .filter(w => !/^(the|of|and|der|die|das|a)$/i.test(w)).slice(0, 2).map(w => w[0]).join('').toUpperCase();
}

const KIND = {
  installer: { short: 'EXE', label: 'Installer', action: 'Installieren' },
  msi: { short: 'MSI', label: 'Installer', action: 'Installieren' },
  archive: { short: '7Z', label: 'Archiv', action: 'Entpacken …' },
  iso: { short: 'ISO', label: 'ISO-Abbild', action: 'ISO einbinden' },
  disc: { short: 'CUE', label: 'Disc-Image (cue/bin)', action: 'Im Explorer zeigen' },
  folder: { short: 'DIR', label: 'Ordner', action: 'Ordner öffnen' },
  fix: { short: 'FIX', label: 'Fix-Dateien', action: 'Kopieren nach …' },
  doc: { short: 'PDF', label: 'Dokument', action: 'Öffnen' },
};
function kindShort(f) {
  if (f.kind === 'archive') return (f.ext || '.7z').slice(1).toUpperCase();
  return KIND[f.kind]?.short || '?';
}
// Archive nach ihrem tatsächlichen Format benennen: "7z-Archiv", "ZIP-Archiv", "RAR-Archiv"
function kindLabel(f) {
  if (f.kind === 'archive' && f.ext) return (f.ext === '.7z' ? '7z' : f.ext.slice(1).toUpperCase()) + '-Archiv';
  return KIND[f.kind]?.label || 'Datei';
}
function gameType(g) {
  if (!g.main) return 'folder';
  if (g.main.kind === 'disc') return 'iso';
  return g.main.kind === 'msi' ? 'installer' : g.main.kind;
}

async function api(path, body) {
  const opts = { headers: { 'X-Token': TOKEN } };
  if (body !== undefined) {
    opts.method = 'POST';
    opts.headers['Content-Type'] = 'application/json';
    opts.body = JSON.stringify(body);
  }
  let res;
  try { res = await fetch(path, opts); }
  catch { throw new Error('Server nicht erreichbar. Läuft „Spielebibliothek starten.bat“?'); }
  const json = await res.json().catch(() => ({}));
  if (!res.ok || json.ok === false) throw new Error(json.error || `Fehler ${res.status}`);
  return json;
}

function toast(msg, isErr = false) {
  const el = document.createElement('div');
  el.className = 'toast' + (isErr ? ' err' : '');
  el.textContent = msg;
  $('#toasts').appendChild(el);
  setTimeout(() => el.remove(), isErr ? 7000 : 4000);
}

/* ---------------------------------------------------------------- Cover */

function coverHtml(g, extraClass = '') {
  const inner = g.cover
    ? `<img class="cover-img" src="${esc(g.cover)}" alt="" loading="lazy">`
    : `<div class="placeholder" style="--h:${hashHue(g.id)}"><span class="ph-initials">${esc(initials(g.title))}</span><span class="ph-title">${esc(g.title)}</span></div>`;
  return `<div class="cover ${extraClass}">${inner}`;
}

// Querformat-Cover erkennen. Kein onload-Attribut: Die Content-Security-Policy verbietet Inline-Skripte.
// "load" steigt nicht auf, daher in der Capture-Phase am Dokument abfangen.
document.addEventListener('load', e => {
  const img = e.target;
  if (!(img instanceof HTMLImageElement) || !img.classList.contains('cover-img')) return;
  if (img.naturalWidth > img.naturalHeight) {
    const c = img.parentElement;
    c.classList.add('landscape');
    c.style.setProperty('--img', `url("${img.getAttribute('src')}")`);
  }
}, true);

/* ---------------------------------------------------------------- Liste */

function filtered() {
  const q = state.search.trim().toLowerCase();
  let list = state.games.filter(g => {
    if (state.category !== 'all' && g.category !== state.category) return false;
    if (state.type !== 'all' && gameType(g) !== state.type) return false;
    if (state.onlyExtras && !hasExtras(g)) return false;
    if (q) {
      const hay = [g.title, g.name, g.developer, g.genre, g.year].join(' ').toLowerCase();
      if (!q.split(/\s+/).every(w => hay.includes(w))) return false;
    }
    return true;
  });
  const byName = (a, b) => a.title.localeCompare(b.title, 'de', { numeric: true });
  const sorters = {
    name: byName,
    size: (a, b) => b.size - a.size,
    'year-desc': (a, b) => (b.year || 0) - (a.year || 0) || byName(a, b),
    'year-asc': (a, b) => (a.year || 9999) - (b.year || 9999) || byName(a, b),
    added: (a, b) => a.category.localeCompare(b.category) || byName(a, b),
  };
  return list.sort(sorters[state.sort] || byName);
}

function hasExtras(g) { return (g.extras?.length || 0) + (g.additional?.length || 0) > 0; }
function extrasCount(g) {
  return (g.extras || []).reduce((n, e) => n + e.items.length, 0) + (g.additional?.length || 0);
}

function renderGrid() {
  const list = filtered();
  const grid = $('#grid');
  grid.innerHTML = list.map(g => {
    const t = gameType(g);
    const n = extrasCount(g);
    const meta = [g.year, fmtSize(g.size)].filter(Boolean).join(' · ');
    return `<button class="card" data-id="${esc(g.id)}" title="${esc(g.title)}">
      ${coverHtml(g)}
        <span class="type ${t}">${esc(g.main ? kindShort(g.main) : 'DIR')}</span>
        ${n ? `<span class="extras-flag">+${n} Extra${n > 1 ? 's' : ''}</span>` : ''}
      </div>
      <p class="card-title">${esc(g.title)}</p>
      <p class="card-meta">${esc(meta)}</p>
    </button>`;
  }).join('');
  $('#empty').hidden = list.length > 0;
}

function renderChips() {
  const cats = {};
  state.games.forEach(g => { cats[g.category] = (cats[g.category] || 0) + 1; });
  const chips = [['all', 'Alle', state.games.length], ...Object.entries(cats).map(([k, v]) => [k, k, v])];
  $('#cat-chips').innerHTML = chips.map(([k, label, n]) =>
    `<button class="chip ${state.category === k ? 'active' : ''}" data-cat="${esc(k)}">${esc(label)}<span class="count">${n}</span></button>`
  ).join('');
}

function renderHeader() {
  const d = state.data;
  const total = state.games.reduce((s, g) => s + (g.size || 0), 0);
  $('#stats').textContent = `${state.games.length} Spiele · ${fmtSize(total)} · eingelesen ${d.scannedAt}`;
  $('#stats').title = d.version ? `Spielebibliothek ${d.version}` : '';
  $('#readme-text').textContent = d.readme || '';
  $('#readme-box').hidden = !d.readme;
  $('#tools').innerHTML = (d.tools || []).map(t =>
    `<button class="btn small tool-btn" data-launch="${esc(t.id)}" data-kind="${esc(t.kind)}" data-label="${esc(t.label)}" title="${esc(t.path)}">⚙ ${esc(t.label)}</button>`
  ).join('');
  $('#infobar').hidden = !d.readme && !(d.tools || []).length;
}

function applyData(data) {
  state.data = data;
  state.games = Array.isArray(data.games) ? data.games : [];
  renderHeader();
  renderChips();
  renderGrid();
  if (state.current) {
    const g = state.games.find(x => x.id === state.current);
    if (g) openGame(g.id, true); else closeDrawer();
  }
}

/* ---------------------------------------------------------------- Detail */

function fileRow(f, opts = {}) {
  const k = KIND[f.kind] || KIND.installer;
  const meta = f.kind === 'fix'
    ? (f.files?.length ? 'ersetzt: ' + f.files.join(', ') : f.name + ' · ' + fmtSize(f.size)) + ' · ins Spielverzeichnis kopieren'
    : [f.name, f.size ? fmtSize(f.size) : null, f.version ? 'Version ' + f.version : null].filter(Boolean).join(' · ');
  let action;
  if (f.kind === 'folder') {
    action = `<button class="btn small" data-reveal="${esc(f.id)}">Ordner öffnen</button>`;
  } else if (f.kind === 'fix') {
    action = `<button class="btn small primary" data-fix="${esc(f.id)}" title="In den Installationsordner des Spiels kopieren">${esc(KIND.fix.action)}</button>`;
    action += `<button class="btn small" data-reveal="${esc(f.id)}" title="Im Explorer zeigen">📁</button>`;
  } else {
    action = `<button class="btn small primary" data-launch="${esc(f.id)}" data-kind="${f.kind}" data-label="${esc(opts.label || f.label)}">${esc(k.action)}</button>`;
    if (f.kind === 'installer') action += `<button class="btn small" data-launch="${esc(f.id)}" data-admin="1" data-label="${esc(f.label)}" title="Als Administrator ausführen">Admin</button>`;
    action += `<button class="btn small" data-reveal="${esc(f.id)}" title="Im Explorer zeigen">📁</button>`;
  }
  return `<div class="row">
    <span class="ico ${f.kind}">${esc(kindShort(f))}</span>
    <div class="what"><div class="l">${esc(f.label)}</div><div class="f" title="${esc(f.path)}">${esc(meta)}</div></div>
    <div class="acts">${action}</div>
  </div>`;
}

function openGame(id, keepScroll = false) {
  const g = state.games.find(x => x.id === id);
  if (!g) return;
  state.current = id;
  const badges = [...(g.badges || [])];
  const facts = [
    g.year && `<span>Jahr <b>${esc(g.year)}</b></span>`,
    g.developer && `<span>Entwickler <b>${esc(g.developer)}</b></span>`,
    g.genre && `<span>Genre <b>${esc(g.genre)}</b></span>`,
    `<span>Größe <b>${esc(fmtSize(g.size))}</b></span>`,
    g.version && `<span>Version <b>${esc(g.version)}</b></span>`,
  ].filter(Boolean).join('');

  let mainActions = '';
  if (g.main) {
    const k = KIND[g.main.kind];
    const admin = g.runAsAdmin ? ' data-admin="1"' : '';
    mainActions += `<button class="btn primary big" data-launch="${esc(g.main.id)}" data-kind="${g.main.kind}" data-label="${esc(g.title)}"${admin}>${esc(k.action)}${g.runAsAdmin ? ' (als Admin)' : ''}</button>`;
    if (g.main.kind === 'installer' && !g.runAsAdmin) mainActions += `<button class="btn" data-launch="${esc(g.main.id)}" data-admin="1" data-label="${esc(g.title)}">Als Administrator</button>`;
    if (g.main.kind !== 'disc') mainActions += `<button class="btn" data-reveal="${esc(g.main.id)}">Im Explorer zeigen</button>`;
    else mainActions += `<span class="iso-status muted">Windows kann cue/bin nicht selbst einbinden – z. B. WinCDEmu verwenden.</span>`;
    if (g.main.kind === 'iso') mainActions += `<span class="iso-status" id="iso-status"><span class="muted">prüfe Status …</span></span>`;
  }

  const notes = (g.notes || []).map(n =>
    `<details class="note"${n.collapsed ? '' : ' open'}><summary>📄 ${esc(n.name)}</summary><pre>${esc(n.text)}</pre></details>`).join('');

  const additional = (g.additional || []).length
    ? `<div class="section"><h3>Weitere Dateien <span class="muted">im Spielordner</span></h3><div class="list">${g.additional.map(f => fileRow(f)).join('')}</div></div>` : '';

  const extras = (g.extras || []).length
    ? `<div class="section"><h3>Extras <span class="muted">DLCs, Patches, Mods & Zubehör</span></h3>${g.extras.map(e => `
        <div class="group-title">${esc(e.group)} <span class="muted">${esc(e.folder)} · ${fmtSize(e.size)}</span></div>
        <div class="list">${e.items.map(f => fileRow(f)).join('')}</div>`).join('')}</div>` : '';

  const imgVar = g.cover ? ` style="--img:url('${esc(g.cover)}')"` : '';
  const mainLabel = g.main ? kindLabel(g.main) : 'Ordner';
  $('#drawer-content').innerHTML = `
    <div class="hero">
      ${g.cover ? `<div class="hero-bg"${imgVar}></div>` : ''}
      ${coverHtml(g)}</div>
      <div class="hero-info">
        <h2 id="d-title">${esc(g.title)}</h2>
        <div class="facts">${facts}</div>
        <div class="badges">
          <span class="badge">${esc(g.category)}</span>
          <span class="badge">${esc(mainLabel)}</span>
          ${badges.map(b => `<span class="badge ${b === 'GOG' ? 'gog' : b === 'Deutsch' ? 'de' : ''}">${esc(b)}</span>`).join('')}
        </div>
        ${g.description ? `<p class="desc">${esc(g.description)}</p>` : '<p class="desc muted">Keine Beschreibung hinterlegt. Ergänzen in _Startseite\\metadata.json.</p>'}
        <div class="main-actions">${mainActions}</div>
      </div>
    </div>
    ${g.tip ? `<div class="tip">${esc(g.tip)}</div>` : ''}
    ${notes ? `<div class="section"><h3>Hinweise</h3>${notes}</div>` : ''}
    ${additional}
    ${extras}
    <div class="section"><h3>Speicherort</h3><div class="path">${esc(g.path)}</div>
      ${g.main ? `<div class="path">Haupt-Datei: ${esc(g.main.name)}</div>` : ''}</div>`;

  if ($('#overlay').hidden) {
    // Scrollposition merken; Seite dahinter sperren (Platz der Scrollleiste bleibt per CSS reserviert)
    state.savedScroll = window.scrollY;
    document.documentElement.classList.add('drawer-open');
  }
  $('#overlay').hidden = false;
  if (location.hash !== '#' + id) history.replaceState(null, '', '#' + id);
  if (!keepScroll) $('#drawer').scrollTop = 0;
  if (g.main?.kind === 'iso') refreshIsoStatus(g);
}

async function refreshIsoStatus(g) {
  try {
    const r = await api('/api/isostatus?fileId=' + encodeURIComponent(g.main.id));
    const el = $('#iso-status');
    if (!el || state.current !== g.id) return;
    el.innerHTML = r.drive
      ? `<span class="dot"></span> eingebunden als <b>${esc(r.drive)}</b> <button class="btn small" data-unmount="${esc(g.main.id)}">Auswerfen</button>`
      : '<span class="muted">nicht eingebunden</span>';
  } catch { /* egal */ }
}

function closeDrawer() {
  const wasOpen = !$('#overlay').hidden;
  const lastId = state.current;
  $('#overlay').hidden = true;
  document.documentElement.classList.remove('drawer-open');
  state.current = null;
  if (location.hash) history.replaceState(null, '', location.pathname);
  if (wasOpen) {
    // Exakt an die vorherige Stelle zurück und die angeklickte Karte wieder fokussieren (ohne zu scrollen)
    if (typeof state.savedScroll === 'number') window.scrollTo(0, state.savedScroll);
    const card = lastId && document.querySelector(`.card[data-id="${CSS.escape(lastId)}"]`);
    if (card) card.focus({ preventScroll: true });
  }
}

/* ---------------------------------------------------------------- Aktionen */

function sanitizeFolder(name) {
  return name.replace(/[<>:"/\\|?*]/g, '').replace(/\s+/g, ' ').trim().replace(/[. ]+$/, '');
}

function findFile(fileId) {
  for (const g of state.games) {
    const all = [g.main, ...(g.additional || []), ...(g.extras || []).flatMap(e => e.items)].filter(Boolean);
    const f = all.find(x => x.id === fileId);
    if (f) return { g, f };
  }
  return { g: null, f: (state.data.tools || []).find(t => t.id === fileId) };
}

// Basisordner für neue Spiele (Standard aus config.json, z. B. C:\Games).
// Liegt der gemerkte Basisordner in einem gemerkten Installationsordner eines Spiels, wird er ignoriert.
function extractBase() {
  const fallback = (state.data?.defaultExtractBase || 'C:\\Games').replace(/\\+$/, '');
  const base = (localStorage.getItem('gl.extractBase') || '').replace(/\\+$/, '');
  if (!base) return fallback;
  const b = base.toLowerCase() + '\\';
  for (let i = 0; i < localStorage.length; i++) {
    const k = localStorage.key(i);
    if (!k.startsWith('gl.installDir.')) continue;
    const dir = (localStorage.getItem(k) || '').replace(/\\+$/, '').toLowerCase() + '\\';
    if (dir.length > 4 && b.startsWith(dir)) { localStorage.removeItem('gl.extractBase'); return fallback; }
  }
  return base;
}

function askTarget(fileId, label) {
  const { g, f } = findFile(fileId);
  const base = extractBase();
  const folder = sanitizeFolder(g ? g.title : label);
  // Extras (Patches, DLCs, Mods) gehören in den Installationsordner des Spiels – gemeinsam gemerkt mit dem Fix-Dialog
  const isExtra = !!(g && f && g.main && f.id !== g.main.id);
  const installKey = g ? 'gl.installDir.' + g.id : null;
  $('#ex-file').textContent = `${f ? f.name : label}  (${fmtSize(f?.size)})`;
  $('#ex-target').value = (isExtra && localStorage.getItem(installKey)) || base.replace(/\\+$/, '') + '\\' + folder;
  $('#ex-label').textContent = isExtra ? 'Zielordner (Installationsordner des Spiels)' : 'Zielordner';
  $('#ex-tool').textContent = 'Werkzeug: ' + (state.data.extractor || '?');
  $('#ex-admin').checked = false;
  const dlg = $('#extract-dialog');
  return new Promise(resolve => {
    const form = $('#extract-form');
    const done = val => { form.onsubmit = null; $('#ex-cancel').onclick = null; $('#ex-browse').onclick = null; dlg.onclose = null; if (dlg.open) dlg.close(); resolve(val); };
    // Hauptarchiv: gewählter Ordner = Basisordner, der Unterordner mit dem Spielnamen wird angehängt (außer er wurde direkt gewählt).
    // Extra: der gewählte Ordner (Installationsordner) wird unverändert übernommen.
    $('#ex-browse').onclick = async () => {
      const btn = $('#ex-browse');
      btn.disabled = true; btn.textContent = 'Dialog offen …';
      try {
        const r = await api('/api/pickfolder', { initial: $('#ex-target').value.trim(), purpose: isExtra ? 'extract-extra' : 'extract' });
        if (r.path) {
          const picked = r.path.replace(/\\+$/, '');
          const suffix = '\\' + folder;
          $('#ex-target').value = isExtra || picked.toLowerCase().endsWith(suffix.toLowerCase()) ? picked : picked + suffix;
        }
      } catch (err) { toast(err.message, true); }
      finally { btn.disabled = false; btn.textContent = 'Durchsuchen …'; }
    };
    form.onsubmit = e => {
      e.preventDefault();
      const target = $('#ex-target').value.trim();
      if (!/^[a-zA-Z]:\\/.test(target)) { toast('Bitte einen vollständigen Pfad angeben, z. B. C:\\Games\\Spiel', true); return; }
      // Basisordner merken, wenn nur der vordere Teil geändert wurde (z. B. D:\Spiele statt C:\Games)
      const suffix = '\\' + folder;
      if (isExtra) localStorage.setItem(installKey, target);
      else if (target.toLowerCase().endsWith(suffix.toLowerCase()) && target.length > suffix.length + 2) {
        localStorage.setItem('gl.extractBase', target.slice(0, -suffix.length));
      }
      done({ target, admin: $('#ex-admin').checked });
    };
    $('#ex-cancel').onclick = () => done(null);
    dlg.onclose = () => done(null);
    dlg.showModal();
    $('#ex-target').focus();
    $('#ex-target').setSelectionRange(0, 0);
  });
}

function askFixTarget(fileId) {
  const { g, f } = findFile(fileId);
  const key = 'gl.installDir.' + (g ? g.id : fileId);
  const base = extractBase();
  $('#fx-file').textContent = `${g ? g.title : ''} – ${f ? f.name : ''}`;
  $('#fx-files').innerHTML = f?.files?.length
    ? f.files.map(n => `<li><code>${esc(n)}</code></li>`).join('')
    : `<li>Archiv – wird beim Kopieren automatisch entpackt (${esc(fmtSize(f?.size))})</li>`;
  $('#fx-target').value = localStorage.getItem(key) || base.replace(/\\+$/, '') + '\\' + sanitizeFolder(g ? g.title : '');
  const dlg = $('#fix-dialog');
  return new Promise(resolve => {
    const form = $('#fix-form');
    const done = val => { form.onsubmit = null; $('#fx-cancel').onclick = null; $('#fx-browse').onclick = null; dlg.onclose = null; if (dlg.open) dlg.close(); resolve(val); };
    form.onsubmit = e => {
      e.preventDefault();
      const target = $('#fx-target').value.trim();
      if (!/^[a-zA-Z]:\\./.test(target)) { toast('Bitte den vollständigen Installationsordner angeben, z. B. C:\\Games\\Spiel', true); return; }
      localStorage.setItem(key, target);
      done(target);
    };
    $('#fx-browse').onclick = async () => {
      const btn = $('#fx-browse');
      btn.disabled = true; btn.textContent = 'Dialog offen …';
      try {
        const r = await api('/api/pickfolder', { initial: $('#fx-target').value.trim() });
        if (r.path) $('#fx-target').value = r.path;
      } catch (err) { toast(err.message, true); }
      finally { btn.disabled = false; btn.textContent = 'Durchsuchen …'; }
    };
    $('#fx-cancel').onclick = () => done(null);
    dlg.onclose = () => done(null);
    dlg.showModal();
    $('#fx-target').focus();
  });
}

async function copyFix(btn) {
  const fileId = btn.dataset.fix;
  const target = await askFixTarget(fileId);
  if (!target) return;
  btn.disabled = true;
  try {
    let r = await api('/api/copyfix', { fileId, target });
    if (r.needConfirm) {
      const ok = confirm(`${r.message}\n\nEntweder wurde ein falscher Ordner gewählt, oder die Fix-Datei heißt anders als die Datei des Spiels (dann muss sie nach dem Kopieren noch umbenannt werden).\n\nTrotzdem direkt nach „${r.target}“ kopieren?`);
      if (!ok) return;
      r = await api('/api/copyfix', { fileId, target, force: true });
    }
    toast(r.message || 'Kopiert.');
  } catch (e) {
    toast(e.message, true);
  } finally {
    setTimeout(() => { btn.disabled = false; }, 1000);
  }
}

async function launch(btn) {
  const fileId = btn.dataset.launch;
  const kind = btn.dataset.kind;
  const label = btn.dataset.label || '';
  const body = { fileId, label, admin: btn.dataset.admin === '1' };
  if (kind === 'archive') {
    const choice = await askTarget(fileId, label);
    if (!choice) return;
    body.target = choice.target;
    body.admin = choice.admin;
  }
  btn.disabled = true;
  try {
    const r = await api('/api/launch', body);
    toast(r.message || 'Gestartet.');
    if (kind === 'archive') pollJobs();
    if (kind === 'iso') { const g = state.games.find(x => x.id === state.current); if (g) refreshIsoStatus(g); }
  } catch (e) {
    toast(e.message, true);
  } finally {
    setTimeout(() => { btn.disabled = false; }, 1500);
  }
}

let jobTimer = null;
async function pollJobs() {
  clearTimeout(jobTimer);
  try {
    const { jobs } = await api('/api/jobs');
    const box = $('#jobs');
    if (!jobs || !jobs.length) { box.hidden = true; return; }
    box.hidden = false;
    box.innerHTML = `<h4>Entpacken <button title="Liste ausblenden" id="jobs-hide">✕</button></h4>` + jobs.slice(-5).reverse().map(j => {
      const cls = j.status === 'läuft' ? 'running' : (j.status === 'fertig' || j.status.startsWith('gestartet')) ? 'done' : 'err';
      return `<div class="job" title="${esc(j.target)} · ${esc(j.tool)}"><span>${esc(j.label)}</span><span class="st ${cls}">${esc(j.status)}</span></div>`;
    }).join('');
    $('#jobs-hide').onclick = () => { box.hidden = true; };
    if (jobs.some(j => j.status === 'läuft')) jobTimer = setTimeout(pollJobs, 2000);
  } catch { /* Server weg */ }
}

/* ---------------------------------------------------------------- Ereignisse */

document.addEventListener('click', async e => {
  const t = e.target.closest('button');
  if (!t) return;
  if (t.matches('.card')) return openGame(t.dataset.id);
  if (t.dataset.launch) return launch(t);
  if (t.dataset.fix) return copyFix(t);
  if (t.dataset.reveal) {
    try { await api('/api/reveal', { fileId: t.dataset.reveal }); } catch (err) { toast(err.message, true); }
    return;
  }
  if (t.dataset.unmount) {
    try {
      const r = await api('/api/unmount', { fileId: t.dataset.unmount });
      toast(r.message);
      const g = state.games.find(x => x.id === state.current); if (g) refreshIsoStatus(g);
    } catch (err) { toast(err.message, true); }
    return;
  }
  if (t.dataset.cat) { state.category = t.dataset.cat; renderChips(); return renderGrid(); }
  if (t.dataset.type) {
    state.type = t.dataset.type;
    document.querySelectorAll('#type-chips .chip').forEach(c => c.classList.toggle('active', c === t));
    return renderGrid();
  }
  if (t.id === 'drawer-close') return closeDrawer();
});

$('#overlay').addEventListener('click', e => { if (e.target.id === 'overlay') closeDrawer(); });

$('#search').addEventListener('input', e => { state.search = e.target.value; renderGrid(); });
$('#only-extras').addEventListener('change', e => { state.onlyExtras = e.target.checked; renderGrid(); });
$('#sort').value = state.sort;
$('#sort').addEventListener('change', e => { state.sort = e.target.value; localStorage.setItem('gl.sort', state.sort); renderGrid(); });

document.addEventListener('keydown', e => {
  if (e.key === 'Escape' && !$('#overlay').hidden && !$('#extract-dialog').open && !$('#fix-dialog').open) closeDrawer();
  if (e.key === '/' && document.activeElement.tagName !== 'INPUT') { e.preventDefault(); $('#search').focus(); }
});

$('#btn-refresh').addEventListener('click', async e => {
  const b = e.currentTarget; b.disabled = true;
  try { applyData(await api('/api/refresh', {})); toast('Sammlung neu eingelesen.'); }
  catch (err) { toast(err.message, true); }
  finally { b.disabled = false; }
});

$('#btn-shutdown').addEventListener('click', async () => {
  if (!confirm('Den lokalen Server der Spielebibliothek beenden?\nLaufende Installationen und Entpack-Vorgänge laufen weiter.')) return;
  try { await api('/api/shutdown', {}); } catch { /* egal */ }
  // Laufwerk nicht fest vorgeben: USB-Laufwerke haben an anderen PCs oft einen anderen Buchstaben
  const where = state.data?.rootDir ? `auf ${esc(state.data.rootDir)}` : 'im Hauptverzeichnis des Spiele-Laufwerks';
  document.body.innerHTML = `<div class="shutdown-screen"><div><h2>Server beendet</h2><p>Zum erneuten Öffnen „Spielebibliothek starten.bat“ ${where} doppelklicken.<br>Dieser Tab kann geschlossen werden.</p></div></div>`;
});

/* ---------------------------------------------------------------- Weihnachten (nur Dezember) */
// Zum Testen außerhalb des Dezembers: http://localhost:8765/?xmas=1
(function xmas() {
  const params = new URLSearchParams(location.search);
  // ?xmas=0 schaltet die Dekoration aus (z. B. für Screenshots)
  const isDecember = params.get('xmas') !== '0' && (new Date().getMonth() === 11 || params.get('xmas') === '1');
  if (!isDecember) return;

  document.body.classList.add('xmas');
  $('#xmas-tree').hidden = false;
  $('#snow-toggle').hidden = false;

  const canvas = $('#snow');
  const ctx = canvas.getContext('2d');
  const box = $('#snow-on');
  let flakes = [], raf = 0, last = 0;

  function resize() {
    const dpr = window.devicePixelRatio || 1;
    canvas.width = innerWidth * dpr; canvas.height = innerHeight * dpr;
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    const count = Math.round(Math.min(160, innerWidth * innerHeight / 9000));
    flakes = Array.from({ length: count }, () => newFlake(true));
  }
  function newFlake(anywhere) {
    const r = 1 + Math.random() * 2.6;
    return {
      x: Math.random() * innerWidth, y: anywhere ? Math.random() * innerHeight : -5,
      r, vy: 18 + r * 14 + Math.random() * 10, phase: Math.random() * 6.28,
      sway: 10 + Math.random() * 25, a: .45 + Math.random() * .45
    };
  }
  function frame(t) {
    const dt = Math.min(.05, (t - (last || t)) / 1000); last = t;
    ctx.clearRect(0, 0, innerWidth, innerHeight);
    for (const f of flakes) {
      f.y += f.vy * dt; f.phase += dt * .9;
      const x = f.x + Math.sin(f.phase) * f.sway;
      if (f.y > innerHeight + 5) Object.assign(f, newFlake(false));
      ctx.globalAlpha = f.a;
      ctx.beginPath(); ctx.arc(x, f.y, f.r, 0, 6.283); ctx.fillStyle = '#fff'; ctx.fill();
    }
    raf = requestAnimationFrame(frame);
  }
  function setSnow(on) {
    canvas.hidden = !on;
    cancelAnimationFrame(raf); raf = 0; last = 0;
    if (on && !document.hidden) { resize(); raf = requestAnimationFrame(frame); }
  }

  const saved = localStorage.getItem('gl.snow');
  const reduced = matchMedia('(prefers-reduced-motion: reduce)').matches;
  box.checked = saved === null ? !reduced : saved === '1';
  box.addEventListener('change', () => { localStorage.setItem('gl.snow', box.checked ? '1' : '0'); setSnow(box.checked); });
  addEventListener('resize', () => { if (box.checked) resize(); });
  document.addEventListener('visibilitychange', () => setSnow(box.checked));
  setSnow(box.checked);
})();

/* ---------------------------------------------------------------- Start */

(async function init() {
  try {
    applyData(await api('/api/library'));
    pollJobs();
    const id = decodeURIComponent(location.hash.slice(1));
    if (id) openGame(id);
  } catch (e) {
    $('#stats').textContent = 'Fehler beim Laden';
    toast(e.message, true);
  }
})();
