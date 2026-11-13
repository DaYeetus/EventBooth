'use strict';
/*
 * Camera-aansturing (hoofdproces). Drie manieren:
 *  - webcam/capturekaart: alles gebeurt in het scherm (getUserMedia); hier niets nodig
 *  - digiCamControl (Windows): Canon, Nikon en Sony via het gratis programma digiCamControl
 *    (webserver aan, poort 5513). Foto's komen rechtstreeks in onze map.
 *  - gPhoto2 (Mac): veel Canon/Nikon/Sony/Fuji-camera's via USB (installeren met: brew install gphoto2)
 * Live-weergave van de DSLR wordt als MJPEG-stream op 127.0.0.1 aangeboden aan het scherm.
 */
const fs = require('fs');
const path = require('path');
const http = require('http');
const { spawn, execFile } = require('child_process');

function wait(ms) { return new Promise(r => setTimeout(r, ms)); }

async function waitForFile(f, timeoutMs) {
  const end = Date.now() + timeoutMs;
  let last = -1;
  while (Date.now() < end) {
    try {
      const size = fs.statSync(f).size;
      if (size > 0 && size === last) return true;   // klaar met schrijven
      last = size;
    } catch (e) { /* nog niet */ }
    await wait(150);
  }
  return false;
}

// ---------------------------------------------------------------- MJPEG-server voor live view
class LiveServer {
  constructor() { this.clients = new Set(); this.server = null; this.port = 0; this.last = null; }
  async start() {
    if (this.server) return this.port;
    this.server = http.createServer((req, res) => {
      if (!req.url.startsWith('/live')) { res.writeHead(404); return res.end(); }
      res.writeHead(200, { 'Content-Type': 'multipart/x-mixed-replace; boundary=frame', 'Cache-Control': 'no-cache',
        'Access-Control-Allow-Origin': '*', Connection: 'close' });
      this.clients.add(res);
      if (this.last) this.write(res, this.last);
      req.on('close', () => this.clients.delete(res));
    });
    await new Promise(r => this.server.listen(0, '127.0.0.1', r));
    this.port = this.server.address().port;
    return this.port;
  }
  write(res, jpg) {
    try { res.write('--frame\r\nContent-Type: image/jpeg\r\nContent-Length: ' + jpg.length + '\r\n\r\n'); res.write(jpg); res.write('\r\n'); } catch (e) {}
  }
  frame(jpg) { this.last = jpg; for (const c of this.clients) this.write(c, jpg); }
  get url() { return 'http://127.0.0.1:' + this.port + '/live'; }
}

// ---------------------------------------------------------------- digiCamControl (Windows)
class DigiCam {
  constructor(store, log, live) { this.store = store; this.log = log; this.live = live; this.polling = false; }
  base() { return (this.store.get().camera.digicamUrl || 'http://127.0.0.1:5513').replace(/\/+$/, ''); }
  async cmd(q, timeout = 8000) {
    const ctrl = new AbortController();
    const t = setTimeout(() => ctrl.abort(), timeout);
    try {
      const r = await fetch(this.base() + '/' + q, { signal: ctrl.signal });
      return await r.text();
    } finally { clearTimeout(t); }
  }
  async test() {
    try { await this.cmd('?slc=get&param1=lastcaptured&param2=', 3000); return { ok: true, text: 'digiCamControl bereikbaar op ' + this.base() }; }
    catch (e) { return { ok: false, text: 'digiCamControl niet bereikbaar op ' + this.base() + '. Start digiCamControl en zet bij Instellingen › Webserver "Use web server" aan.' }; }
  }
  async startLive() {
    await this.live.start();
    try { await this.cmd('?CMD=LiveViewWnd_Show'); } catch (e) { this.log('camera', 'live view starten mislukt: ' + e.message); }
    if (this.polling) return this.live.url;
    this.polling = true;
    (async () => {
      while (this.polling) {
        try {
          const ctrl = new AbortController(); const t = setTimeout(() => ctrl.abort(), 2000);
          const r = await fetch(this.base() + '/liveview.jpg?t=' + Date.now(), { signal: ctrl.signal });
          clearTimeout(t);
          if (r.ok) this.live.frame(Buffer.from(await r.arrayBuffer()));
        } catch (e) { await wait(400); }
        await wait(50);
      }
    })();
    return this.live.url;
  }
  async stopLive() { this.polling = false; try { await this.cmd('?CMD=LiveViewWnd_Hide'); } catch (e) {} }
  async capture(file) {
    const t0 = Date.now();
    await this.cmd('?slc=capture&param1=' + encodeURIComponent(file) + '&param2=', 15000);
    if (!(await waitForFile(file, 20000))) throw new Error('Geen foto ontvangen van digiCamControl');
    this.log('camera', 'foto via digiCamControl in ' + (Date.now() - t0) + ' ms');
    return file;
  }
}

// ---------------------------------------------------------------- gPhoto2 (Mac)
class GPhoto {
  constructor(store, log, live) { this.store = store; this.log = log; this.live = live; this.proc = null; this.wantLive = false; }
  bin() {
    const own = this.store.get().camera.gphotoPath;
    const list = [own, '/opt/homebrew/bin/gphoto2', '/usr/local/bin/gphoto2', '/usr/bin/gphoto2'].filter(Boolean);
    return list.find(p => { try { fs.accessSync(p, fs.constants.X_OK); return true; } catch (e) { return false; } }) || 'gphoto2';
  }
  /** macOS start zelf een programma dat de camera "inpikt"; dat even stoppen. */
  freeCamera() {
    return new Promise(r => execFile('killall', ['-9', 'ptpcamerad', 'PTPCamera'], () => r()));
  }
  run(args, timeout = 30000) {
    return new Promise((resolve, reject) => {
      execFile(this.bin(), args, { timeout, maxBuffer: 8 * 1024 * 1024 }, (err, stdout, stderr) => {
        if (err) reject(new Error((stderr || err.message || '').toString().trim().split('\n').pop()));
        else resolve(stdout.toString());
      });
    });
  }
  async test() {
    try {
      await this.freeCamera();
      const out = await this.run(['--auto-detect'], 10000);
      const lines = out.split('\n').slice(2).filter(l => l.trim());
      return lines.length ? { ok: true, text: 'Gevonden: ' + lines.join(', ') } : { ok: false, text: 'gPhoto2 werkt, maar ziet geen camera. Staat de camera aan en met USB aangesloten?' };
    } catch (e) {
      return { ok: false, text: 'gPhoto2 niet gevonden. Installeer met: brew install gphoto2 (' + e.message + ')' };
    }
  }
  async startLive() {
    await this.live.start();
    this.wantLive = true;
    if (this.proc) return this.live.url;
    await this.freeCamera();
    this.spawnLive();
    return this.live.url;
  }
  spawnLive() {
    const p = spawn(this.bin(), ['--capture-movie', '--stdout'], { stdio: ['ignore', 'pipe', 'ignore'] });
    this.proc = p;
    let buf = Buffer.alloc(0);
    p.stdout.on('data', (d) => {
      buf = Buffer.concat([buf, d]);
      // Losse JPEG-beelden uit de stroom halen (FFD8 ... FFD9)
      for (;;) {
        const s = buf.indexOf(Buffer.from([0xff, 0xd8]));
        if (s < 0) { buf = Buffer.alloc(0); break; }
        const e = buf.indexOf(Buffer.from([0xff, 0xd9]), s + 2);
        if (e < 0) { if (s > 0) buf = buf.subarray(s); break; }
        this.live.frame(Buffer.from(buf.subarray(s, e + 2)));
        buf = buf.subarray(e + 2);
      }
      if (buf.length > 8 * 1024 * 1024) buf = Buffer.alloc(0);
    });
    p.on('exit', () => {
      if (this.proc === p) this.proc = null;
      if (this.wantLive && !this.capturing) setTimeout(() => { if (this.wantLive && !this.proc && !this.capturing) this.spawnLive(); }, 800);
    });
  }
  async stopLive() {
    this.wantLive = false;
    if (this.proc) { const p = this.proc; this.proc = null; p.kill('SIGINT'); await wait(400); }
  }
  async capture(file) {
    const t0 = Date.now();
    const hadLive = this.wantLive;
    this.capturing = true;
    try {
      if (this.proc) { const p = this.proc; this.proc = null; p.kill('SIGINT'); await wait(350); }
      await this.run(['--capture-image-and-download', '--filename', file, '--force-overwrite'], 30000);
      if (!(await waitForFile(file, 5000))) throw new Error('Geen foto ontvangen van de camera');
      this.log('camera', 'foto via gPhoto2 in ' + (Date.now() - t0) + ' ms');
      return file;
    } finally {
      this.capturing = false;
      if (hadLive && this.wantLive) this.spawnLive();
    }
  }
}

class CameraHub {
  constructor(store, log) {
    this.store = store;
    this.log = log;
    this.live = new LiveServer();
    this.digicam = new DigiCam(store, log, this.live);
    this.gphoto = new GPhoto(store, log, this.live);
  }
  driver() {
    const c = this.store.get().camera.capture;
    return c === 'digicamcontrol' ? this.digicam : c === 'gphoto2' ? this.gphoto : null;
  }
  async test() { const d = this.driver(); return d ? d.test() : { ok: true, text: 'Webcam/capturekaart: test in het scherm.' }; }
  async startLive() { const d = this.driver(); return d ? d.startLive() : null; }
  async stopLive() { const d = this.driver(); if (d) await d.stopLive(); }
  async capture(file) {
    const d = this.driver();
    if (!d) throw new Error('Geen DSLR-driver gekozen');
    fs.mkdirSync(path.dirname(file), { recursive: true });
    return d.capture(file);
  }
}

module.exports = { CameraHub };
