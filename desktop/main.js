'use strict';
/* Photobooth DSLR – hoofdproces (Electron). Windows en Mac. */
const { app, BrowserWindow, ipcMain, protocol, net, session, globalShortcut, nativeImage, dialog } = require('electron');
const path = require('path');
const fs = require('fs');
const crypto = require('crypto');
const { pathToFileURL } = require('url');
const { Store } = require('./src/store');
const { API } = require('./src/api');
const { EventSync } = require('./src/sync');
const { UploadQueue } = require('./src/uploads');
const { NetworkPrinter, discover, printSystem, getBonjour } = require('./src/printing');
const { PrintShare } = require('./src/printshare');
const { Diagnostics } = require('./src/diagnostics');
const { CameraHub } = require('./src/camera');

protocol.registerSchemesAsPrivileged([
  { scheme: 'pbapp', privileges: { standard: true, secure: true, supportFetchAPI: true, stream: true, corsEnabled: true } }
]);

// Testen/ontwikkelen: eigen gegevensmap en nep-camera
if (process.env.PB_DATA) app.setPath('userData', process.env.PB_DATA);
if (process.env.PB_FAKECAM) { app.commandLine.appendSwitch('use-fake-device-for-media-stream'); app.commandLine.appendSwitch('use-fake-ui-for-media-stream'); }

let win = null;
let store, api, sync, uploads, printer, camera, share;
const DATA = () => app.getPath('userData');

// ---------------------------------------------------------------- crashes
// Vastlopers worden in crash.txt gezet en bij de volgende start naar het crashlogboek op de website gestuurd
const CRASH_FILE = () => path.join(DATA(), 'crash.txt');
function recordCrash(text) {
  try { fs.writeFileSync(CRASH_FILE(), new Date().toISOString() + '\nApp ' + app.getVersion() + ' (' + process.platform + ')\n' + text); } catch (e) { /* niets aan te doen */ }
}
process.on('uncaughtException', (e) => { recordCrash('uncaughtException: ' + (e && e.stack || e)); });
process.on('unhandledRejection', (e) => { recordCrash('unhandledRejection: ' + (e && e.stack || e)); });
app.on('render-process-gone', (ev, wc, details) => { recordCrash('Scherm vastgelopen: ' + JSON.stringify(details)); });
app.on('child-process-gone', (ev, details) => { if (details.reason !== 'clean-exit') recordCrash('Onderdeel vastgelopen: ' + JSON.stringify(details)); });
async function sendPendingCrash() {
  let text;
  try { text = fs.readFileSync(CRASH_FILE(), 'utf8'); } catch (e) { return; }
  if (!text || !api || !api.configured) return;
  try {
    await api.request('api/v1/crash', { method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ crash: text, app: 'dslr', app_version: app.getVersion() }), timeout: 15000 });
    fs.unlinkSync(CRASH_FILE());
  } catch (e) { /* volgende keer opnieuw */ }
}

// ---------------------------------------------------------------- log
const logLines = [];
let logSeq = 0;
// Status voor de diagnose op afstand
const diagState = { lastPrint: null, camera: null, led: null, systemPrinters: null };
function log(tag, text) {
  const t = new Date();
  const line = t.toTimeString().slice(0, 8) + '.' + String(t.getMilliseconds()).padStart(3, '0') + '  [' + tag + '] ' + text;
  logLines.push(line);
  logSeq++;
  if (logLines.length > 1500) logLines.splice(0, logLines.length - 1500);
  try { fs.appendFileSync(path.join(DATA(), 'log.txt'), line + '\n'); } catch (e) {}
}

// ---------------------------------------------------------------- venster
function createWindow() {
  const s = store.get();
  win = new BrowserWindow({
    width: 1280, height: 800, backgroundColor: '#000000', show: false,
    fullscreen: !!s.kiosk, kiosk: !!s.kiosk, autoHideMenuBar: true,
    title: 'Photobooth DSLR',
    webPreferences: { preload: path.join(__dirname, 'preload.js'), contextIsolation: true, nodeIntegration: false, backgroundThrottling: false }
  });
  win.once('ready-to-show', () => win.show());
  win.loadURL('pbapp://app/index.html');
  win.webContents.on('before-input-event', (e, input) => {
    if (input.type === 'keyDown' && input.control && input.shift && input.key.toLowerCase() === 'i') win.webContents.toggleDevTools();
  });

  // Bluetooth (LED-ring): apparaat kiezen. Bekend apparaat = automatisch, anders lijst naar het beheerscherm.
  let btCallback = null;
  win.webContents.on('select-bluetooth-device', (event, devices, callback) => {
    event.preventDefault();
    btCallback = callback;
    const want = store.get().led.deviceId;
    const known = want && devices.find(d => d.deviceId === want);
    if (known) { btCallback = null; return callback(known.deviceId); }
    win.webContents.send('bt:devices', devices.map(d => ({ id: d.deviceId, name: d.deviceName || '(zonder naam)' })));
  });
  ipcMain.removeHandler('bt:choose');
  ipcMain.handle('bt:choose', (e, id) => { if (btCallback) { const cb = btCallback; btCallback = null; cb(id || ''); } return true; });
}

// ---------------------------------------------------------------- hulpfuncties
function cacheUrl(abs) {
  // Zelfde "origin" als de app (pbapp://app), zodat het scherm foto's in een canvas mag verwerken
  const rel = path.relative(DATA(), abs).split(path.sep).map(encodeURIComponent).join('/');
  return 'pbapp://app/__cache/' + rel;
}

// ---------------------------------------------------------------- demostand
// Zonder (geldige) code: ingebouwd demo-event, geen printen, delen of uploaden.
const DEMO_EVENT = JSON.parse(fs.readFileSync(path.join(__dirname, 'src', 'demo-event.json'), 'utf8'));
const CONTACT_EMAIL = 'bram01vd@outlook.com';
// Ingebouwde achtergrond en fotostrip van de demo (renderer/demo)
const DEMO_ASSET_URLS = { 900001: 'pbapp://app/demo/start.jpg', 900002: 'pbapp://app/demo/strip.png' };
// Volgorde: eigen keuze op deze computer (demo-own) > van de website (demo-srv, door de developer) > ingebouwd
const DEMO_DIRS = { own: () => path.join(DATA(), 'demo-own'), srv: () => path.join(DATA(), 'demo-srv') };
function readDemoInfo(which) {
  try { return JSON.parse(fs.readFileSync(path.join(DEMO_DIRS[which](), 'info.json'), 'utf8')); } catch (e) { return {}; }
}
function writeDemoInfo(which, info) {
  fs.mkdirSync(DEMO_DIRS[which](), { recursive: true });
  fs.writeFileSync(path.join(DEMO_DIRS[which](), 'info.json'), JSON.stringify(info));
}
/** Demo-event met de juiste achtergrond en printje, plus de links naar die bestanden */
function buildDemo() {
  const cfg = JSON.parse(JSON.stringify(DEMO_EVENT));
  const urls = Object.assign({}, DEMO_ASSET_URLS);
  for (const which of ['srv', 'own']) {
    const info = readDemoInfo(which);
    const st = info.start, sp = info.strip;
    if (st && st.file && fs.existsSync(path.join(DEMO_DIRS[which](), st.file))) {
      const a = cfg.assets.find(x => x.id === 900001);
      a.mime = st.mime; a.version = which + st.file;
      urls[900001] = cacheUrl(path.join(DEMO_DIRS[which](), st.file));
      cfg.settings.start.text_color = st.text_color || '#ffffff';
      cfg.settings.start.show_overlay = st.show_overlay !== false;
    }
    if (sp && sp.file && sp.layout && fs.existsSync(path.join(DEMO_DIRS[which](), sp.file))) {
      const a = cfg.assets.find(x => x.id === 900002);
      a.width = sp.width || a.width; a.height = sp.height || a.height; a.version = which + sp.file;
      urls[900002] = cacheUrl(path.join(DEMO_DIRS[which](), sp.file));
      Object.assign(cfg.layout, { format: sp.layout.format, orientation: sp.layout.orientation, width: sp.layout.width, height: sp.layout.height, photos: sp.layout.photos });
      cfg.shots = Math.max(...sp.layout.photos.map(p => p.shot || 1));
    }
  }
  cfg.version = 'demo-' + JSON.stringify(urls).length + '-' + Object.values(urls).join('').length;
  return { config: cfg, assetFiles: {}, assetUrls: urls };
}
/** Demo-ontwerp van de website ophalen (werkt zonder code) */
let demoFetching = false;
async function fetchServerDemo() {
  if (demoFetching || !isDemo()) return;
  const base = (store.get().serverURL || '').replace(/\/+$/, '');
  if (!base) return;
  demoFetching = true;
  try {
    const r = await fetch(base + '/api/v1/demo', { headers: { Accept: 'application/json' } });
    if (!r.ok) return;
    const j = await r.json();
    const cur = readDemoInfo('srv');
    if (cur.version === j.version) return;
    const dir = DEMO_DIRS.srv();
    fs.rmSync(dir, { recursive: true, force: true }); fs.mkdirSync(dir, { recursive: true });
    const info = { version: j.version };
    for (const kind of ['start', 'strip']) {
      const it = j[kind];
      if (!it) continue;
      const res = await fetch(it.url);
      if (!res.ok) throw new Error(kind + ': ' + res.status);
      const file = kind + '-' + j.version + ({ 'video/mp4': '.mp4', 'image/png': '.png' }[it.mime] || '.jpg');
      fs.writeFileSync(path.join(dir, file), Buffer.from(await res.arrayBuffer()));
      info[kind] = Object.assign({ file }, it, { url: undefined });
    }
    writeDemoInfo('srv', info);
    log('demo', 'demo-ontwerp van de website bijgewerkt');
    if (isDemo()) { applyDemo(); send('event:changed', stateForRenderer()); }
  } catch (e) { log('demo', 'ophalen mislukt: ' + e.message); }
  finally { demoFetching = false; }
}
function isDemo() { const s = store.get(); return !s.deviceKey || !s.deviceKey.trim() || !!s.codeRejected; }
function applyDemo() {
  if (isDemo()) {
    sync.current = buildDemo();
    setTimeout(fetchServerDemo, 0);
  } else if (!sync.current || !sync.current.config.id) {
    const id = store.get().eventId;
    sync.current = null;
    if (id) { sync.loadCached(id); if (api.configured) sync.sync(id).then(() => send('event:changed', stateForRenderer())).catch(e => log('sync', e.message)); }
  }
}
function onCodeStatus(ok, msg) {
  const s = store.get();
  if (ok && s.codeRejected) {
    store.set({ codeRejected: false, codeMessage: '' });
    log('code', 'code geaccepteerd');
    applyDemo(); send('event:changed', stateForRenderer());
  } else if (!ok && (!s.codeRejected || s.codeMessage !== msg)) {
    store.set({ codeRejected: true, codeMessage: msg || 'De code is niet (meer) geldig.' });
    log('code', 'demostand: ' + (msg || ''));
    applyDemo(); send('event:changed', stateForRenderer());
  }
}

function stateForRenderer() {
  const cur = sync.current;
  let event = null;
  if (cur) {
    const assetUrl = {};
    for (const [id, f] of Object.entries(cur.assetFiles)) assetUrl[id] = cacheUrl(f);
    Object.assign(assetUrl, cur.assetUrls || {});
    event = { config: cur.config, assetUrl };
  }
  const ownDemo = readDemoInfo('own');
  return {
    settings: store.get(), event, version: app.getVersion(), platform: process.platform,
    demoOwn: { start: !!ownDemo.start, strip: !!ownDemo.strip },
    pendingUploads: uploads.pending().length, uploadError: uploads.lastError, syncStatus: sync.status,
    configured: api.configured, demo: isDemo(), codeMessage: store.get().codeMessage || '', contactEmail: CONTACT_EMAIL
  };
}

/** Eén printopdracht (van het scherm of van een iPad via printer delen) naar de gekozen printer */
async function printJPEG(profile, buf, copies, landscape, jobName) {
  const s = store.get().print;
  const t0 = Date.now();
  log('print', 'start: ' + copies + '× ' + profile + ' via ' + (s.mode === 'network' ? 'netwerk' : 'systeemprinter'));
  try {
    if (s.mode === 'network') {
      const url = s.network[profile];
      if (!url) throw new Error('Geen netwerkprinter gekozen voor ' + profile);
      await printer.print(url, null, buf, jobName, copies, (err) => {
        diagState.lastPrint = { ok: false, at: Date.now(), text: 'Printer meldde achteraf: ' + err.message };
        send('print:late-error', err.message);
      });
      (printer.contact = printer.contact || {})[url] = Date.now();
    } else {
      const name = s.system[profile];
      if (!name) throw new Error('Geen printer gekozen voor ' + profile);
      for (let i = 0; i < copies; i++) await printSystem(BrowserWindow, buf, name, landscape);
      log('print', 'naar ' + name + ' gestuurd in ' + (Date.now() - t0) + ' ms');
    }
    diagState.lastPrint = { ok: true, at: Date.now(), text: copies + '× ' + profile };
  } catch (err) {
    diagState.lastPrint = { ok: false, at: Date.now(), text: 'Printen mislukt: ' + err.message };
    throw err;
  }
}

function send(ch, data) { if (win && !win.isDestroyed()) win.webContents.send(ch, data); }

// ---------------------------------------------------------------- IPC
function setupIPC() {
  ipcMain.handle('state:get', () => stateForRenderer());
  ipcMain.handle('settings:set', (e, patch) => {
    const before = store.get().kiosk;
    // Server-adres: alleen https, en de bestaande code nooit automatisch naar een ander adres sturen
    if (patch && typeof patch.serverURL === 'string' && patch.serverURL.trim() !== store.get().serverURL) {
      patch.serverURL = patch.serverURL.trim();
      if (!/^https:\/\/[^\s/]+/i.test(patch.serverURL)) { delete patch.serverURL; }
      else if (!('deviceKey' in patch) || !String(patch.deviceKey || '').trim()) { patch.deviceKey = ''; }
    }
    if (patch && 'deviceKey' in patch && patch.deviceKey !== store.get().deviceKey) Object.assign(patch, { codeRejected: false, codeMessage: '' });
    const s = store.set(patch);
    if (win && patch && 'kiosk' in patch && patch.kiosk !== before) { win.setKiosk(!!s.kiosk); win.setFullScreen(!!s.kiosk); }
    if (patch && patch.print && share) share.apply().catch(err => log('delen', err.message));
    return s;
  });
  ipcMain.handle('api:ping', async () => {
    try {
      const r = await api.ping();
      onCodeStatus(true);
      applyDemo();                                   // net een code ingevuld: uit de demostand
      send('event:changed', stateForRenderer());
      return { ok: true, name: (r.device || '') + (r.account ? ' · ' + r.account : '') };
    } catch (e) { return { ok: false, error: e.message }; }
  });
  // Eigen demo-ontwerp op deze computer (voor testers zonder code)
  ipcMain.handle('demo:own', async (e, d) => {
    const info = readDemoInfo('own');
    if (d.reset) {
      if (info[d.kind]) { try { fs.unlinkSync(path.join(DEMO_DIRS.own(), info[d.kind].file)); } catch (er) { /* al weg */ } }
      delete info[d.kind];
    } else {
      if (!['start', 'strip'].includes(d.kind) || !d.bytes) throw new Error('Ongeldig bestand');
      const ext = d.kind === 'strip' ? '.png' : ({ 'video/mp4': '.mp4', 'image/png': '.png' }[d.mime] || '.jpg');
      if (info[d.kind]) { try { fs.unlinkSync(path.join(DEMO_DIRS.own(), info[d.kind].file)); } catch (er) { /* al weg */ } }
      const file = d.kind + '-' + Date.now() + ext;
      fs.mkdirSync(DEMO_DIRS.own(), { recursive: true });
      fs.writeFileSync(path.join(DEMO_DIRS.own(), file), Buffer.from(d.bytes));
      info[d.kind] = d.kind === 'strip' ? { file, width: d.width, height: d.height, layout: d.layout }
        : { file, mime: d.mime || 'image/jpeg', text_color: d.text_color || '#ffffff', show_overlay: d.show_overlay !== false };
    }
    writeDemoInfo('own', info);
    applyDemo(); send('event:changed', stateForRenderer());
    return stateForRenderer();
  });
  // Code uit deze computer halen (vrijgeven voor een ander apparaat) → demostand
  ipcMain.handle('code:remove', async () => {
    try { if (api.configured) await api.release(); } catch (e) { log('code', 'vrijgeven: ' + e.message); }
    store.set({ deviceKey: '', codeRejected: false, codeMessage: '' });
    log('code', 'code verwijderd van deze computer');
    applyDemo();
    send('event:changed', stateForRenderer());
    return stateForRenderer();
  });
  ipcMain.handle('events:list', async (e, all) => (await api.events(all)).events);
  ipcMain.handle('event:select', async (e, id) => {
    if (isDemo()) throw new Error('Vul eerst een geldige code in.');
    store.set({ eventId: id });
    await sync.sync(id);
    return stateForRenderer();
  });
  ipcMain.handle('event:sync', async () => { const id = store.get().eventId; if (id) await sync.sync(id); return stateForRenderer(); });
  ipcMain.on('booth:busy', (e, busy) => { boothBusy = !!busy; });

  ipcMain.handle('session:save', async (e, s) => {
    const cfg = sync.current && sync.current.config;
    if (isDemo() || !cfg || !cfg.id) return false;   // demo: niets online zetten
    const item = {
      token: s.token, eventId: cfg.id, eventName: cfg.name, eventDate: cfg.event_end_date || cfg.event_date,
      takenAt: s.takenAt, printCount: s.printCount || 0, kind: 'photo'
    };
    uploads.add(item, Buffer.from(s.strip), (s.photos || []).map(p => Buffer.from(p)), s.originals || []);
    return true;
  });
  ipcMain.handle('session:delete', async (e, s) => {
    const cfg = sync.current && sync.current.config;
    if (isDemo() || !cfg || !cfg.id) return false;
    uploads.remove({ token: s.token, eventId: cfg.id, eventName: cfg.name, takenAt: s.takenAt });
    return true;
  });
  ipcMain.handle('session:prints', async (e, { token, count }) => {
    if (uploads.setPrintCount(token, count)) return true;
    const cfg = sync.current && sync.current.config;
    try { await api.updatePrintCount(cfg.id, token, count); } catch (err) { log('upload', 'printaantal bijwerken mislukt: ' + err.message); }
    return true;
  });

  ipcMain.handle('print', async (e, { jpeg, profile, copies, landscape, jobName }) => {
    if (isDemo()) return { ok: false, error: 'Printen staat uit in de demostand. Vul een code in.' };
    try {
      await printJPEG(profile, Buffer.from(jpeg), copies, landscape, jobName);
      return { ok: true };
    } catch (err) {
      log('print', 'MISLUKT: ' + err.message);
      return { ok: false, error: err.message };
    }
  });
  ipcMain.on('diag:state', (e, d) => { if (d && 'led' in d) diagState.led = { connected: !!d.led, at: Date.now() }; });
  ipcMain.handle('share:status', () => share.status);
  ipcMain.handle('sound:choose', async (e, slot) => {
    const r = await dialog.showOpenDialog(win, { title: 'Geluid kiezen', properties: ['openFile'],
      filters: [{ name: 'Geluid', extensions: ['mp3', 'wav', 'm4a', 'aac', 'ogg', 'flac'] }] });
    if (r.canceled || !r.filePaths[0]) return null;
    const src = r.filePaths[0];
    const dir = path.join(DATA(), 'geluiden');
    fs.mkdirSync(dir, { recursive: true });
    const name = slot.replace(/[^a-z]/g, '') + '-' + Date.now() + path.extname(src).toLowerCase();
    fs.copyFileSync(src, path.join(dir, name));
    log('geluid', slot + ': ' + path.basename(src));
    return { file: 'geluiden/' + name, label: path.basename(src) };
  });
  ipcMain.handle('printers:discover', async () => discover(3500));
  ipcMain.handle('printers:system', async () => (await win.webContents.getPrintersAsync()).map(p => ({ name: p.name, displayName: p.displayName || p.name, isDefault: p.isDefault })));
  ipcMain.handle('printers:calibrate', async (e, url) => {
    try { const t = await printer.calibrate(url); return { ok: true, text: 'Werkt: ' + (t.tls ? 'ipps' : 'ipp') + ' via ' + t.ip + ', Host ' + (t.hostHeader || 'IP-adres') }; }
    catch (err) { return { ok: false, text: err.message }; }
  });

  ipcMain.handle('camera:test', () => camera.test());
  ipcMain.handle('camera:startLive', async () => { try { return await camera.startLive(); } catch (e) { log('camera', 'live view: ' + e.message); return null; } });
  ipcMain.handle('camera:stopLive', () => camera.stopLive());
  ipcMain.handle('camera:capture', async (e, token, n) => {
    const f = path.join(DATA(), 'opnames', token, 'shot-' + n + '.jpg');
    try { await camera.capture(f); diagState.camera = { ok: true, at: Date.now() }; return { ok: true, path: f, url: cacheUrl(f) }; }
    catch (err) {
      log('camera', 'foto mislukt: ' + err.message);
      diagState.camera = { ok: false, at: Date.now(), text: 'Foto mislukt: ' + err.message };
      return { ok: false, error: err.message };
    }
  });

  ipcMain.handle('log:add', (e, tag, text) => log(tag, text));
  ipcMain.handle('log:get', () => logLines.join('\n'));
  ipcMain.handle('log:upload', async () => { try { await api.devlog(logLines.join('\n')); return 'Online gezet.'; } catch (e) { return 'Mislukt: ' + e.message; } });
  ipcMain.handle('cleanup:run', () => uploads.cleanup());
  ipcMain.handle('app:quit', () => app.quit());
  ipcMain.handle('token:new', () => crypto.randomBytes(16).toString('hex'));
}

let boothBusy = false;

// ---------------------------------------------------------------- start
app.whenReady().then(async () => {
  store = new Store(DATA());
  api = new API(store);
  setTimeout(() => sendPendingCrash(), 8000);
  sync = new EventSync(DATA(), api, log);
  uploads = new UploadQueue(DATA(), api, log);
  printer = new NetworkPrinter(store, log);
  camera = new CameraHub(store, log);
  share = new PrintShare({
    store, log, bonjour: getBonjour,
    printJPEG: (profile, jpg, copies, jobName) => {
      const size = nativeImage.createFromBuffer(jpg).getSize();
      return printJPEG(profile, jpg, copies, size.width > size.height, 'iPad: ' + jobName);
    },
    toJPEG: (p) => nativeImage.createFromBitmap(p.bgra, { width: p.width, height: p.height }).toJPEG(93)
  });
  log('app', 'gestart (versie ' + app.getVersion() + ', ' + process.platform + ')');

  // pbapp://app/...          -> bestanden van de app
  // pbapp://app/__cache/...  -> bestanden in de gebruikersmap (event-bestanden, opnames)
  protocol.handle('pbapp', (req) => {
    const u = new URL(req.url);
    let rel = decodeURIComponent(u.pathname).replace(/^\/+/, '');
    const isCache = rel.startsWith('__cache/');
    if (isCache) rel = rel.slice('__cache/'.length);
    const root = isCache ? DATA() : path.join(__dirname, 'renderer');
    const abs = path.normalize(path.join(root, rel));
    if (!abs.startsWith(path.normalize(root))) return new Response('Nee', { status: 403 });
    return net.fetch(pathToFileURL(abs).toString());
  });

  // Camera (webcam/capturekaart) en Bluetooth zonder extra vragen toestaan
  session.defaultSession.setPermissionRequestHandler((wc, perm, cb) => cb(['media', 'bluetooth', 'fullscreen'].includes(perm)));
  session.defaultSession.setPermissionCheckHandler(() => true);

  setupIPC();
  sync.isBusy = () => boothBusy;
  sync.onChange = () => send('event:changed', stateForRenderer());
  uploads.onStatus = (n) => send('uploads:status', { pending: n, error: uploads.lastError });

  api.onCode = onCodeStatus;
  sync.isDemo = isDemo;
  const id = store.get().eventId;
  if (isDemo()) applyDemo(); else if (id) sync.loadCached(id);
  createWindow();
  if (id && api.configured && !isDemo()) sync.sync(id).catch(e => log('sync', e.message));
  if (store.get().codeRejected && api.configured) api.ping().catch(() => {});   // misschien weer geldig
  sync.startAutoRefresh();
  printer.startKeepWarm();
  share.apply().catch(e => log('delen', e.message));

  // Diagnose op afstand
  const diag = new Diagnostics({
    app, store, api, sync, uploads, printer, share, dataDir: DATA(), state: diagState,
    logLines: (after) => {
      const fresh = Math.max(0, Math.min(logSeq - after, logLines.length));
      return { lines: logLines.slice(logLines.length - fresh).slice(-400), seq: logSeq };
    },
    fullLog: () => logLines.join('\n')
  });
  const refreshPrinters = async () => {
    if (store.get().print.mode !== 'system' || !win || win.isDestroyed()) { diagState.systemPrinters = null; return; }
    try { diagState.systemPrinters = (await win.webContents.getPrintersAsync()).map(p => p.name); } catch (e) {}
  };
  setTimeout(refreshPrinters, 5000);
  setInterval(refreshPrinters, 60000);
  fetchServerDemo(); setInterval(fetchServerDemo, 60000);   // demo-ontwerp van de website (alleen in de demostand)
  diag.start();
  uploads.kick();
  setInterval(() => uploads.kick(), 60000);
  setTimeout(() => uploads.cleanup().then(t => log('opruimen', t)), 60000);
  setInterval(() => uploads.cleanup().then(t => log('opruimen', t)), 6 * 3600 * 1000);
  setInterval(() => { if (api.configured) api.devlog(logLines.join('\n')).catch(() => {}); }, 120000);

  // Noodknop: Ctrl/Cmd+Shift+Q sluit de app af (ook in kioskmodus)
  globalShortcut.register('CommandOrControl+Shift+Q', () => app.quit());
});

app.on('window-all-closed', () => app.quit());
app.on('will-quit', () => { globalShortcut.unregisterAll(); if (share) share.stop(); });
