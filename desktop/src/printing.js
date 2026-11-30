'use strict';
/*
 * Printen, twee manieren:
 *  - netwerk: rechtstreeks als IPP-opdracht naar de WCM Plus / AirPrint-printer (zelfde snelle methode
 *    als de iPad: vast IP-adres, juiste Host-header automatisch uitzoeken, verbinding warm houden)
 *  - systeem: via de printer van Windows/Mac (bijv. DNP met USB), stil zonder printvenster
 */
const http = require('http');
const https = require('https');
const dns = require('dns').promises;

// ---------------------------------------------------------------- IPP-berichten
function ippRequest(op, printerURI, jobName, withDocument) {
  const parts = [Buffer.from([0x02, 0x00, op >> 8, op & 0xff, 0, 0, 0, 1, 0x01])];
  const attr = (tag, name, value) => {
    const n = Buffer.from(name, 'utf8'), v = Buffer.from(value, 'utf8');
    const b = Buffer.alloc(5 + n.length + v.length);
    b[0] = tag; b.writeUInt16BE(n.length, 1); n.copy(b, 3); b.writeUInt16BE(v.length, 3 + n.length); v.copy(b, 5 + n.length);
    parts.push(b);
  };
  attr(0x47, 'attributes-charset', 'utf-8');
  attr(0x48, 'attributes-natural-language', 'en');
  attr(0x45, 'printer-uri', printerURI);
  attr(0x42, 'requesting-user-name', 'Photobooth');
  if (withDocument) {
    attr(0x42, 'job-name', String(jobName || 'Photobooth').slice(0, 60));
    attr(0x49, 'document-format', 'image/jpeg');
  } else {
    attr(0x44, 'requested-attributes', 'printer-state');
  }
  parts.push(Buffer.from([0x03]));
  return Buffer.concat(parts);
}

/** Eén IPP-verzoek. waitForReply=false: klaar zodra alles verstuurd is; het antwoord gaat naar onReply. */
function ippExchange(t, op, jobName, doc, { timeout = 8000, waitForReply = true, onReply } = {}) {
  return new Promise((resolve, reject) => {
    const uriHost = t.hostHeader || (t.ip + ':' + t.port);
    const uri = (t.tls ? 'ipps' : 'ipp') + '://' + (uriHost.includes(':') ? uriHost : uriHost + ':' + t.port) + '/' + t.resource;
    const body = Buffer.concat([ippRequest(op, uri, jobName, !!doc), doc || Buffer.alloc(0)]);
    const lib = t.tls ? https : http;
    let settled = false, replied = false;
    const done = (err) => { if (settled) return false; settled = true; err ? reject(err) : resolve(); return true; };
    const reply = (err) => {
      if (replied) return; replied = true;
      const first = done(err);
      if (!waitForReply && !first && onReply) onReply(err);
    };
    const req = lib.request({
      host: t.ip, port: t.port, method: 'POST', path: '/' + t.resource,
      headers: { Host: t.hostHeader || (t.ip + ':' + t.port), 'Content-Type': 'application/ipp', 'Content-Length': body.length, Connection: 'close' },
      rejectUnauthorized: false, servername: t.sniName || undefined, family: 4
    }, (res) => {
      const chunks = [];
      res.on('data', c => chunks.push(c));
      res.on('end', () => {
        const buf = Buffer.concat(chunks);
        if (res.statusCode !== 200) {
          const text = buf.toString('utf8').replace(/<[^>]+>/g, ' ').replace(/\s+/g, ' ').trim().slice(0, 140);
          const e = new Error('Printserver gaf HTTP ' + res.statusCode + (text ? ' – ' + text : '')); e.rejected = true;
          return reply(e);
        }
        const status = buf.length >= 4 ? buf.readUInt16BE(2) : 0xffff;
        if (status < 0x0100) return reply(null);
        const e = new Error('Printserver weigerde de opdracht (IPP-status 0x' + status.toString(16) + ')'); e.rejected = true;
        reply(e);
      });
    });
    req.on('error', (e) => reply(e));
    req.setTimeout(waitForReply ? timeout : 60000, () => { req.destroy(new Error('Printserver antwoordt niet')); });
    const t0 = setTimeout(() => { if (!settled) { req.destroy(); done(new Error('Printserver antwoordt niet')); } }, timeout);
    req.end(body, () => { clearTimeout(t0); if (!waitForReply) done(null); });
  });
}

// ---------------------------------------------------------------- Printers zoeken (Bonjour)
let bonjour = null;
function getBonjour() {
  if (!bonjour) { const { Bonjour } = require('bonjour-service'); bonjour = new Bonjour(); }
  return bonjour;
}

function discover(ms = 3500) {
  return new Promise((resolve) => {
    const found = new Map();
    const b = getBonjour();
    const browsers = ['ipp', 'ipps'].map((type) => b.find({ type }, (s) => {
      if (s.txt && s.txt.pbshare === '1') return;   // onze eigen gedeelde printer niet tonen
      const rp = (s.txt && s.txt.rp) || 'ipp/print';
      const tls = type === 'ipps';
      const key = s.name + '|' + rp;
      const prev = found.get(key);
      if (prev && !prev.tls) return;        // voorkeur voor ipp (sneller)
      found.set(key, {
        name: s.name, host: s.host, port: s.port, tls, resource: rp,
        addresses: (s.addresses || []).filter(a => /^\d+\.\d+\.\d+\.\d+$/.test(a)),
        pdl: (s.txt && s.txt.pdl) || '',
        url: (tls ? 'ipps' : 'ipp') + '://' + s.host + ':' + s.port + '/' + rp
      });
    }));
    setTimeout(() => { browsers.forEach(br => br.stop()); resolve([...found.values()]); }, ms);
  });
}

// ---------------------------------------------------------------- Netwerkprinter
class NetworkPrinter {
  constructor(store, log) {
    this.store = store;
    this.log = log;
    this.timer = null;
  }

  parse(url) {
    const u = new URL(url);
    return { host: u.hostname.replace(/\.$/, ''), port: parseInt(u.port || '631', 10), tls: u.protocol === 'ipps:',
      resource: u.pathname.replace(/^\//, '') || 'ipp/print' };   // pad blijft gecodeerd (%20 e.d.)
  }

  async resolveIP(host, hint) {
    if (/^\d+\.\d+\.\d+\.\d+$/.test(host)) return host;
    if (hint && hint.length) return hint[0];
    try { const r = await dns.lookup(host, { family: 4 }); return r.address; } catch (e) { /* .local werkt niet altijd via DNS */ }
    const list = await discover(3000);
    const m = list.find(p => p.host.replace(/\.$/, '') === host && p.addresses.length);
    if (m) return m.addresses[0];
    throw new Error('Printer ' + host + ' niet gevonden op het netwerk');
  }

  /** Zoekt uit welke combinatie de printserver accepteert en onthoudt die (IP-adres, ipp/ipps, Host). */
  async calibrate(url, addresses) {
    const p = this.parse(url);
    const ip = await this.resolveIP(p.host, addresses);
    const hosts = [null, p.host + ':' + p.port, p.host, 'localhost:' + p.port, 'localhost'];
    for (const tls of [p.tls, !p.tls]) {
      for (const h of hosts) {
        const t = { ip, port: p.port, tls, resource: p.resource, hostHeader: h, sniName: p.host };
        const t0 = Date.now();
        try {
          await ippExchange(t, 0x000b, '', null, { timeout: 4000 });
          this.log('kalibratie', 'werkt: ' + (tls ? 'ipps' : 'ipp') + ', Host ' + (h || 'IP-adres') + ', ' + ip + ' (' + (Date.now() - t0) + ' ms)');
          const pinned = this.store.get().print.pinned || {};
          pinned[url] = t;
          this.store.set({ print: { pinned } });
          return t;
        } catch (e) { /* volgende variant */ }
      }
    }
    throw new Error('Printserver accepteert geen enkele variant (zie log)');
  }

  async target(url, addresses, refresh) {
    const pinned = (this.store.get().print.pinned || {})[url];
    if (pinned && !refresh) return pinned;
    return this.calibrate(url, addresses);
  }

  async print(url, addresses, jpeg, jobName, copies, onLateFailure) {
    const t0 = Date.now();
    for (let attempt = 0; attempt < 2; attempt++) {
      let t;
      try { t = await this.target(url, addresses, attempt > 0); } catch (e) { if (attempt) throw e; continue; }
      try {
        for (let i = 0; i < copies; i++) {
          await ippExchange(t, 0x0002, jobName, jpeg, {
            timeout: attempt ? 10000 : 5000, waitForReply: false,
            onReply: (err) => { if (err && err.rejected && onLateFailure) onLateFailure(err); }
          });
        }
        this.log('print', 'verstuurd naar ' + t.ip + ' in ' + (Date.now() - t0) + ' ms (' + Math.round(jpeg.length / 1024) + ' KB, ' + copies + '×)');
        return;
      } catch (e) {
        this.log('print', 'poging ' + (attempt + 1) + ' mislukt: ' + e.message);
        if (attempt) throw e;
      }
    }
  }

  /** Elke 20 s een kleine ping: houdt de printserver en het netwerk wakker. */
  startKeepWarm() {
    if (this.timer) return;
    this.contact = this.contact || {};
    this.timer = setInterval(async () => {
      const s = this.store.get().print;
      if (s.mode !== 'network') return;
      for (const url of Object.values(s.network).filter(Boolean)) {
        const t = (s.pinned || {})[url];
        if (!t) continue;
        const t0 = Date.now();
        try { await ippExchange(t, 0x000b, '', null, { timeout: 5000 }); this.contact[url] = Date.now(); this.log('ping', t.ip + ' ok in ' + (Date.now() - t0) + ' ms'); }
        catch (e) { this.log('ping', t.ip + ' MISLUKT: ' + e.message); }
      }
    }, 20000);
  }
}

// ---------------------------------------------------------------- Printer van het systeem (USB)
async function printSystem(BrowserWindow, jpeg, deviceName, landscape) {
  const win = new BrowserWindow({ show: false, webPreferences: { offscreen: false } });
  const w = landscape ? '6in' : '4in', h = landscape ? '4in' : '6in';
  const html = '<!doctype html><html><head><style>@page{size:' + w + ' ' + h + ';margin:0}html,body{margin:0;padding:0;background:#fff}' +
    'img{display:block;width:' + w + ';height:' + h + ';object-fit:cover}</style></head><body><img src="data:image/jpeg;base64,' +
    jpeg.toString('base64') + '"></body></html>';
  await win.loadURL('data:text/html;charset=utf-8,' + encodeURIComponent(html));
  return new Promise((resolve, reject) => {
    win.webContents.print({
      silent: true, deviceName, printBackground: true, landscape: !!landscape,
      margins: { marginType: 'none' },
      pageSize: landscape ? { width: 152400, height: 101600 } : { width: 101600, height: 152400 }
    }, (ok, reason) => {
      win.destroy();
      ok ? resolve() : reject(new Error('Printen mislukt: ' + (reason || 'onbekend')));
    });
  });
}

module.exports = { NetworkPrinter, discover, printSystem, getBonjour };
