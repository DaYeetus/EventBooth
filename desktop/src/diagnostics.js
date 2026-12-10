'use strict';
/*
 * Diagnose op afstand: stuurt elke minuut (en meteen bij een nieuwe storing) de status van deze
 * computer naar de website: event, printer, camera, uploads, LED, printer delen, schijfruimte,
 * de storingen die de app ziet en de nieuwe logregels. Op de website: Apparaten › Diagnose.
 */
const os = require('os');
const fs = require('fs');
const { execFile } = require('child_process');

/** Naam van het wifi-netwerk (best effort; leeg als het niet lukt of de computer via een kabel werkt) */
function readWifi() {
  const run = (cmd, args) => new Promise((resolve) => {
    execFile(cmd, args, { timeout: 5000, windowsHide: true }, (err, out) => resolve(err ? '' : String(out || '')));
  });
  const clean = (s) => { s = (s || '').trim(); return s && !/redacted/i.test(s) ? s.slice(0, 64) : ''; };
  if (process.platform === 'win32') {
    return run('netsh', ['wlan', 'show', 'interfaces']).then((o) => clean((o.match(/^\s*SSID\s*:\s*(.+)$/m) || [])[1]));
  }
  if (process.platform === 'darwin') {
    return run('/usr/sbin/ipconfig', ['getsummary', 'en0']).then((o) => clean((o.match(/^\s*SSID : (.+)$/m) || [])[1]))
      .then((s) => s || run('/usr/sbin/networksetup', ['-getairportnetwork', 'en0']).then((o) => clean((o.match(/Network: (.+)$/m) || [])[1])));
  }
  return run('nmcli', ['-t', '-f', 'active,ssid', 'dev', 'wifi']).then((o) => clean((o.match(/^yes:(.+)$/m) || [])[1]));
}

class Diagnostics {
  /**
   * o: { app, store, api, sync, uploads, printer, share, logLines: () => {lines, seq}, fullLog: () => string,
   *      dataDir, state: {lastPrint, camera, led, renderer} }
   */
  constructor(o) {
    Object.assign(this, o);
    this.sentSeq = 0;
    this.lastSent = 0;
    this.lastKey = '';
    this.sendFull = false;
    this.timer = null;
    this.started = Date.now();
  }

  /** Wifi-naam, elke minuut op de achtergrond bijgewerkt */
  wifiName() {
    if (!this.wifiAt || Date.now() - this.wifiAt > 60000) {
      this.wifiAt = Date.now();
      readWifi().then((n) => { this.wifi = n; }).catch(() => {});
    }
    return this.wifi || '';
  }

  start() {
    if (this.timer) return;
    setTimeout(() => this.tick(), 8000);
    this.timer = setInterval(() => this.tick(), 10000);
  }

  async tick() {
    if (!this.api.configured || this.busy) return;
    const issues = this.issues();
    const key = JSON.stringify(issues);
    if (key === this.lastKey && Date.now() - this.lastSent < 60000) return;
    this.busy = true;
    try { await this.send(issues, key); } finally { this.busy = false; }
  }

  issues() {
    const out = [];
    const add = (code, level, text) => out.push({ code, level, text });
    const s = this.store.get();
    const cur = this.sync.current;
    const cfg = cur && cur.config;
    if (!cfg) add('no_event', 'warning', 'Geen event gekozen');
    const st = this.sync.status || '';
    if (/mislukt|fout/i.test(st) || (/^Automatisch bijwerken: /.test(st) && !/: aan \(/.test(st))) add('sync', 'warning', st);

    // Printer
    if (cfg && cfg.settings.print.enabled) {
      const profile = (cfg.layout.format === '4x6') ? '4x6' : 'strip';
      if (s.print.mode === 'network') {
        const url = s.print.network[profile];
        if (!url) add('printer_missing', 'error', 'Geen netwerkprinter ingesteld voor ' + profile);
        else {
          const t = (this.printer.contact || {})[url];
          if ((t ? Date.now() - t > 120000 : Date.now() - this.started > 90000)) add('printer_offline', 'error', (s.print.networkNames[profile] || url.replace(/^ipps?:\/\/([^/]+).*$/, 'Printer $1')) + ' reageert niet' + (t ? ' (al ' + Math.round((Date.now() - t) / 60000) + ' min)' : ''));
        }
      } else {
        const name = s.print.system[profile];
        if (!name) add('printer_missing', 'error', 'Geen printer ingesteld voor ' + profile);
        else if (this.state.systemPrinters && !this.state.systemPrinters.includes(name)) add('printer_offline', 'error', 'Printer "' + name + '" niet gevonden op deze computer (kabel/stroom?)');
      }
      const lp = this.state.lastPrint;
      if (lp && !lp.ok && Date.now() - lp.at < 1800000) add('print_failed', 'error', lp.text);
    }
    // Camera
    const cam = this.state.camera;
    if (cam && !cam.ok && Date.now() - cam.at < 1800000) add('camera', 'error', cam.text);
    // LED-ring (meldt het scherm)
    const led = this.state.led;
    if (s.led.enabled && s.flash === 'led' && led && !led.connected) add('led', 'warning', 'LED-ring niet verbonden');
    // Uploads
    const pending = this.uploads.pending().length;
    if (pending > 0 && this.uploads.lastError) add('uploads', 'warning', pending + ' wachten op upload: ' + this.uploads.lastError);
    else if (pending >= 15) add('uploads', 'warning', pending + " foto's wachten op upload");
    // Printer delen
    if (s.print.share && s.print.share.enabled && /mislukt|Kies eerst/i.test(this.share.status || '')) add('share', 'warning', 'Printer delen: ' + this.share.status);
    // Schijfruimte
    const free = this.freeSpace();
    if (free >= 0 && free < 3e9) add('storage', free < 1e9 ? 'error' : 'warning', 'Schijf bijna vol: nog ' + (free / 1e9).toFixed(1) + ' GB vrij');
    return out;
  }

  freeSpace() {
    try { const st = fs.statfsSync(this.dataDir); return st.bavail * st.bsize; } catch (e) { return -1; }
  }

  payload(issues) {
    const s = this.store.get();
    const cur = this.sync.current;
    const cfg = cur && cur.config;
    const p = {
      app: 'dslr',
      version: this.app.getVersion(),
      os: os.type() + ' ' + os.release() + ' (' + process.platform + ')',
      model: os.hostname(),
      mode: s.camera.alwaysLive ? 'booth (altijd live)' : 'booth',
      battery: -1, charging: true,
      storage_free: this.freeSpace(),
      wifi: this.wifiName(),
      issues,
      printers: [],
      uploads: { pending: this.uploads.pending().length, error: this.uploads.lastError || '', online: true },
      camera: { capture: s.camera.capture, live: s.camera.live, error: this.state.camera && !this.state.camera.ok ? this.state.camera.text : '' },
      led: { enabled: !!s.led.enabled, state: this.state.led ? (this.state.led.connected ? 'Verbonden' : 'Niet verbonden') : '?', name: s.led.deviceName || '' },
      share: s.print.share && s.print.share.enabled ? this.share.status : 'uit'
    };
    if (cfg) p.event = { id: cfg.id, name: cfg.name };
    for (const profile of ['strip', '4x6']) {
      const name = s.print.mode === 'network' ? (s.print.networkNames[profile] || s.print.network[profile]) : s.print.system[profile];
      if (!name) continue;
      const d = { profile, name, url: s.print.mode === 'network' ? s.print.network[profile] : 'systeemprinter (USB)' };
      const t = s.print.mode === 'network' && (this.printer.contact || {})[s.print.network[profile]];
      if (t) d.contact_age = Math.round((Date.now() - t) / 1000);
      p.printers.push(d);
    }
    const lp = this.state.lastPrint;
    if (lp) p.last_print = { ok: lp.ok, ago: Math.round((Date.now() - lp.at) / 1000), text: lp.text };
    let next;
    if (this.sendFull) { p.log_full = this.fullLog(); next = this.logLines(Infinity).seq; }
    else { const l = this.logLines(this.sentSeq); p.log = l.lines; next = l.seq; }
    return { p, next };
  }

  async send(issues, key) {
    const { p, next } = this.payload(issues);
    try {
      const r = await this.api.status(p);
      this.sentSeq = next;
      this.lastSent = Date.now();
      this.lastKey = key;
      if (p.log_full) this.sendFull = false;
      if (r && r.command === 'full_log') { this.sendFull = true; this.lastSent = 0; this.lastKey = ''; }
      if (r && r.command === 'sync' && this.sync && this.sync.current && this.sync.current.config) {
        // Synchronisatie op afstand (website › Apparaten)
        this.sync.sync(this.sync.current.config.id).catch(() => {});
      }
    } catch (e) {
      this.lastSent = Date.now();   // later opnieuw; regels blijven bewaard
    }
  }
}

module.exports = { Diagnostics };
