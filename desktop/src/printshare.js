'use strict';
/*
 * Printer delen: de printer van deze computer (bijv. DNP met USB) als AirPrint/IPP-printer op het wifi,
 * zodat iPads (photobooth of deelstation) erop kunnen printen.
 *
 *  - Per printprofiel een wachtrij: /ipp/print/4x6 en /ipp/print/strip
 *  - Bonjour: _ipp._tcp (+ subtype _universal voor AirPrint) met TXT pbshare=1, zodat de iPad-app hem herkent
 *  - Formaten: image/jpeg (snelle route van de iPad-app) en image/urf (gewone AirPrint-route van iOS)
 */
const http = require('http');
const os = require('os');
const crypto = require('crypto');

const PROFILES = { '4x6': '4x6 foto', strip: 'Strips (2x6)' };

// ---------------------------------------------------------------- IPP lezen
function parseIPP(buf) {
  if (buf.length < 9) throw new Error('te kort');
  const req = { major: buf[0], minor: buf[1], op: buf.readUInt16BE(2), id: buf.readUInt32BE(4), attrs: {}, data: null };
  let i = 8, last = null, depth = 0;
  while (i < buf.length) {
    const tag = buf[i++];
    if (tag === 0x03) break;                      // einde attributen
    if (tag < 0x10) continue;                     // nieuwe groep
    const nl = buf.readUInt16BE(i); i += 2;
    const name = buf.toString('utf8', i, i + nl); i += nl;
    const vl = buf.readUInt16BE(i); i += 2;
    const raw = buf.subarray(i, i + vl); i += vl;
    if (tag === 0x34) { depth++; if (nl) last = name; continue; }
    if (tag === 0x37) { depth--; continue; }
    if (depth > 0) continue;                      // inhoud van collecties negeren
    if (nl) { last = name; (req.order = req.order || []).push(name); }
    let v;
    if (tag === 0x21 || tag === 0x23) v = vl === 4 ? raw.readInt32BE(0) : 0;
    else if (tag === 0x22) v = raw[0] === 1;
    else v = raw.toString('utf8');
    (req.attrs[last] = req.attrs[last] || []).push(v);
  }
  req.data = buf.subarray(i);
  return req;
}

// ---------------------------------------------------------------- IPP schrijven
const T = { int: 0x21, bool: 0x22, enum: 0x23, range: 0x33, res: 0x32, text: 0x41, name: 0x42, keyword: 0x44, uri: 0x45,
  charset: 0x47, lang: 0x48, mime: 0x49, col: 0x34 };

class Writer {
  constructor(status, id, ver) { ver = ver || [2, 0]; this.parts = [Buffer.from([ver[0], ver[1], status >> 8, status & 0xff, id >>> 24, (id >> 16) & 0xff, (id >> 8) & 0xff, id & 0xff])]; }
  group(tag) { this.parts.push(Buffer.from([tag])); return this; }
  raw(tag, name, value) {
    const n = Buffer.from(name, 'utf8');
    const head = Buffer.alloc(3 + n.length); head[0] = tag; head.writeUInt16BE(n.length, 1); n.copy(head, 3);
    const len = Buffer.alloc(2); len.writeUInt16BE(value.length, 0);
    this.parts.push(head, len, value);
  }
  value(tag, v) {
    if (tag === T.int || tag === T.enum) { const b = Buffer.alloc(4); b.writeInt32BE(v, 0); return b; }
    if (tag === T.bool) return Buffer.from([v ? 1 : 0]);
    if (tag === T.range) { const b = Buffer.alloc(8); b.writeInt32BE(v[0], 0); b.writeInt32BE(v[1], 4); return b; }
    if (tag === T.res) { const b = Buffer.alloc(9); b.writeInt32BE(v[0], 0); b.writeInt32BE(v[1], 4); b[8] = 3; return b; }
    return Buffer.from(String(v), 'utf8');
  }
  attr(tag, name, values) {
    values = (tag === T.range || tag === T.res) ? [values] : (Array.isArray(values) ? values : [values]);
    values.forEach((v, k) => {
      if (tag === T.col) return this.collection(k === 0 ? name : '', v);
      this.raw(tag, k === 0 ? name : '', this.value(tag, v));
    });
    return this;
  }
  /** v = [[naam, tag, waarde], ...] */
  collection(name, members) {
    this.raw(0x34, name, Buffer.alloc(0));
    for (const [mn, tag, val] of members) {
      this.raw(0x4A, '', Buffer.from(mn, 'utf8'));
      const vals = Array.isArray(val) && tag !== T.range && tag !== T.res ? val : [val];
      for (const v of vals) {
        if (tag === T.col) this.collection('', v);
        else this.raw(tag, '', this.value(tag, v));
      }
    }
    this.raw(0x37, '', Buffer.alloc(0));
  }
  end() { this.parts.push(Buffer.from([0x03])); return Buffer.concat(this.parts); }
}

// ---------------------------------------------------------------- URF (Apple raster) -> RGBA
/** Geeft [{width, height, bgra}] terug. Ondersteunt 24-bit sRGB en 8-bit grijs. */
function decodeURF(buf) {
  if (buf.toString('latin1', 0, 7) !== 'UNIRAST') throw new Error('geen URF');
  const pages = buf.readUInt32BE(8);
  let p = 12;
  const out = [];
  for (let pg = 0; pg < pages && p + 32 <= buf.length; pg++) {
    const bpp = buf[p], width = buf.readUInt32BE(p + 12), height = buf.readUInt32BE(p + 16);
    p += 32;
    const bytes = bpp / 8;
    if (bytes !== 3 && bytes !== 1) throw new Error('URF met ' + bpp + ' bit wordt niet ondersteund');
    if (width * height > 60e6) throw new Error('URF-pagina te groot');
    const bgra = Buffer.alloc(width * height * 4, 255);
    const line = Buffer.alloc(width * 4);
    let y = 0;
    while (y < height && p < buf.length) {
      const repeat = buf[p++] + 1;
      line.fill(255);
      let x = 0;
      while (x < width && p < buf.length) {
        const code = buf[p++];
        if (code === 0x80) { x = width; break; }      // rest van de regel wit
        if (code < 0x80) {                              // 1 pixel (code+1) keer herhalen
          const n = code + 1;
          const px = readPx(buf, p, bytes); p += bytes;
          for (let k = 0; k < n && x < width; k++, x++) px.copy(line, x * 4);
        } else {                                        // (257-code) losse pixels
          const n = 257 - code;
          for (let k = 0; k < n && x < width; k++, x++) { readPx(buf, p, bytes).copy(line, x * 4); p += bytes; }
        }
      }
      for (let r = 0; r < repeat && y < height; r++, y++) line.copy(bgra, y * width * 4);
    }
    out.push({ width, height, bgra });
  }
  return out;
}
function readPx(buf, p, bytes) {
  if (bytes === 1) { const g = buf[p]; return Buffer.from([g, g, g, 255]); }
  return Buffer.from([buf[p + 2], buf[p + 1], buf[p], 255]);   // RGB -> BGRA
}

// ---------------------------------------------------------------- server
class PrintShare {
  /**
   * @param {object} o
   * @param o.store       instellingen
   * @param o.log         (tag, tekst)
   * @param o.printJPEG   async (profile, jpegBuffer, copies, jobName) -> void
   * @param o.toJPEG      ({width,height,bgra}) -> Buffer   (via nativeImage in het hoofdproces)
   * @param o.bonjour     () -> Bonjour-instantie
   */
  constructor(o) {
    Object.assign(this, o);
    this.server = null;
    this.services = [];
    this.port = 0;
    this.jobId = 0;
    this.jobs = new Map();
    this.uuid = {};
    this.started = Date.now();
    this.status = 'uit';
  }

  get enabled() { return !!(this.store.get().print.share || {}).enabled; }

  baseName() {
    const n = ((this.store.get().print.share || {}).name || '').trim();
    return n || ('Photobooth ' + os.hostname().replace(/\.local$/i, '').slice(0, 30));
  }

  queues() {
    // Alleen profielen waarvoor op deze computer een printer gekozen is
    const s = this.store.get().print;
    return Object.keys(PROFILES).filter(p => s.mode === 'network' ? !!s.network[p] : !!s.system[p]);
  }

  async apply() {
    await this.stop();
    if (!this.enabled) { this.status = 'uit'; return; }
    const queues = this.queues();
    if (!queues.length) { this.status = 'Kies eerst een printer (hierboven) om te delen.'; return; }
    try {
      await this.listen(parseInt((this.store.get().print.share || {}).port, 10) || 8632);
    } catch (e) {
      try { await this.listen(0); } catch (e2) { this.status = 'Starten mislukt: ' + e2.message; this.log('delen', this.status); return; }
    }
    const b = this.bonjour();
    for (const q of queues) {
      const name = this.baseName() + ' ' + (q === 'strip' ? 'strips' : '4x6');
      const uuid = this.uuidFor(q);
      const txt = {
        txtvers: '1', qtotal: '1', rp: 'ipp/print/' + q, ty: name, product: '(Photobooth DSLR)',
        note: 'Photobooth', pdl: 'image/jpeg,image/urf', URF: 'V1.4,W8,SRGB24,CP1,RS300,IS1,MT1-12',
        Color: 'T', Duplex: 'F', Copies: 'T', kind: 'photo', PaperMax: '<legal-A4', 'printer-state': '3',
        'printer-type': '0x900E', UUID: uuid, Transparent: 'T', Binary: 'T', pbshare: '1', pbprofile: q
      };
      try {
        this.services.push(b.publish({ name, type: 'ipp', port: this.port, txt, subtypes: ['universal', 'print'] }));
      } catch (e) { this.log('delen', 'Bonjour mislukt: ' + e.message); }
    }
    this.status = 'Gedeeld op poort ' + this.port + ': ' + queues.map(q => this.baseName() + ' ' + (q === 'strip' ? 'strips' : '4x6')).join(', ');
    this.log('delen', this.status);
  }

  uuidFor(q) {
    if (!this.uuid[q]) {
      const h = crypto.createHash('sha1').update(os.hostname() + '|' + q).digest('hex');
      this.uuid[q] = h.slice(0, 8) + '-' + h.slice(8, 12) + '-5' + h.slice(13, 16) + '-a' + h.slice(17, 20) + '-' + h.slice(20, 32);
    }
    return this.uuid[q];
  }

  listen(port) {
    return new Promise((resolve, reject) => {
      const srv = http.createServer((req, res) => this.handle(req, res));
      srv.keepAliveTimeout = 30000;
      srv.once('error', reject);
      srv.listen(port, '0.0.0.0', () => { this.server = srv; this.port = srv.address().port; resolve(); });
    });
  }

  async stop() {
    for (const s of this.services) { try { s.stop(); } catch (e) {} }
    this.services = [];
    if (this.server) { const s = this.server; this.server = null; await new Promise(r => s.close(() => r())); }
  }

  handle(req, res) {
    const path = (req.url || '/').split('?')[0];
    if (req.method !== 'POST') {
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
      return res.end('<h1>' + this.baseName() + '</h1><p>Gedeelde printer van de Photobooth DSLR-app.</p>');
    }
    const chunks = []; let size = 0;
    req.on('data', (c) => { size += c.length; if (size > 80e6) req.destroy(); else chunks.push(c); });
    req.on('end', async () => {
      let out;
      try {
        const ipp = parseIPP(Buffer.concat(chunks));
        out = await this.operation(ipp, path, req.headers.host);
      } catch (e) {
        this.log('delen', 'ongeldig verzoek: ' + e.message);
        out = new Writer(0x0400, 0).group(0x01).attr(T.charset, 'attributes-charset', 'utf-8').attr(T.lang, 'attributes-natural-language', 'en').end();
      }
      res.writeHead(200, { 'Content-Type': 'application/ipp', 'Content-Length': out.length });
      res.end(out);
    });
  }

  profileFor(path) { return /strip/i.test(path) ? 'strip' : '4x6'; }

  async operation(r, path, host) {
    const q = this.profileFor(path);
    const ver = [r.major === 1 ? 1 : 2, r.major === 1 ? r.minor : 0];
    const ok = (status) => new Writer(status, r.id, ver).group(0x01)
      .attr(T.charset, 'attributes-charset', 'utf-8').attr(T.lang, 'attributes-natural-language', 'en');
    if (r.major < 1 || r.major > 2) return new Writer(0x0503, r.id, [2, 0]).group(0x01)
      .attr(T.charset, 'attributes-charset', 'utf-8').attr(T.lang, 'attributes-natural-language', 'en').end();
    const order = r.order || [];
    if (!r.id || order[0] !== 'attributes-charset' || order[1] !== 'attributes-natural-language' || (!r.attrs['printer-uri'] && !r.attrs['job-uri'])) return ok(0x0400).end();
    switch (r.op) {
      case 0x000B: { // Get-Printer-Attributes
        const w = ok(0x0000).group(0x04);
        const req = r.attrs['requested-attributes'] || ['all'];
        const groups = ['all', 'printer-description', 'job-template'];
        const want = (n) => req.some(x => groups.includes(x)) || req.includes(n);
        // Alleen de gevraagde attributen teruggeven
        const filt = { attr: (tag, n, v) => { if (want(n)) w.attr(tag, n, v); return filt; } };
        this.printerAttributes(filt, q, host);
        return w.end();
      }
      case 0x0004: // Validate-Job
        return ok(0x0000).end();
      case 0x0002: { // Print-Job
        const fmt = (r.attrs['document-format'] || [''])[0];
        const copies = Math.max(1, Math.min(10, (r.attrs.copies || [1])[0] || 1));
        const id = ++this.jobId;
        const jobName = (r.attrs['job-name'] || ['iPad'])[0];
        let pages;
        try { pages = this.toJPEGs(r.data, fmt); }
        catch (e) {
          this.log('delen', 'opdracht ' + id + ' geweigerd: ' + e.message);
          return ok(0x040A).end();
        }
        const user = (r.attrs['requesting-user-name'] || ['iPad'])[0];
        const created = Date.now();
        this.jobs.set(id, { state: 5, name: jobName, user, created, at: created });
        this.log('delen', 'opdracht ' + id + ' van iPad (' + (fmt || 'automatisch') + ', ' + Math.round(r.data.length / 1024) + ' KB, ' + copies + '×) naar ' + q);
        // Meteen antwoorden (snel voor de iPad), daarna printen
        setImmediate(async () => {
          try {
            for (const jpg of pages) await this.printJPEG(q, jpg, copies, jobName);
            this.jobs.set(id, { state: 9, name: jobName, user, created, at: Date.now() });
          } catch (e) {
            this.log('delen', 'opdracht ' + id + ' MISLUKT: ' + e.message);
            this.jobs.set(id, { state: 8, name: jobName, user, created, at: Date.now() });
          }
          if (this.jobs.size > 50) this.jobs.delete(this.jobs.keys().next().value);
        });
        return this.jobAttrs(ok(0x0000), id, q, host, 5).end();
      }
      case 0x0009: { // Get-Job-Attributes
        const id = (r.attrs['job-id'] || [0])[0];
        const j = this.jobs.get(id);
        if (!j) return ok(0x0406).end();
        return this.jobAttrs(ok(0x0000), id, q, host, j.state).end();
      }
      case 0x000A: { // Get-Jobs
        const which = (r.attrs['which-jobs'] || ['not-completed'])[0];
        const w = ok(0x0000);
        for (const [id, j] of this.jobs) {
          const done = j.state >= 7;
          if ((which === 'completed') !== done) continue;
          const req = r.attrs['requested-attributes'] || [];
          if (req.length) this.jobAttrs(w, id, q, host, j.state);
          else w.group(0x02).attr(T.int, 'job-id', id).attr(T.uri, 'job-uri', this.uri(q, host) + '/' + id);
        }
        return w.end();
      }
      case 0x0008: { // Cancel-Job
        const j = this.jobs.get((r.attrs['job-id'] || [0])[0]);
        if (!j) return ok(0x0406).end();
        return ok(j.state >= 7 ? 0x0404 : 0x0000).end();
      }
      default:
        return ok(0x0501).end();
    }
  }

  jobAttrs(w, id, q, host, state) {
    w.group(0x02)
      .attr(T.int, 'job-id', id)
      .attr(T.uri, 'job-uri', this.uri(q, host) + '/' + id)
      .attr(T.enum, 'job-state', state)
      .attr(T.keyword, 'job-state-reasons', state === 9 ? 'job-completed-successfully' : state === 8 ? 'aborted-by-system' : 'job-printing');
    const j = this.jobs.get(id) || {};
    const up = (t) => Math.max(1, Math.floor(((t || Date.now()) - this.started) / 1000) + 1);
    w.attr(T.uri, 'job-printer-uri', this.uri(q, host))
      .attr(T.name, 'job-name', j.name || 'Photobooth')
      .attr(T.name, 'job-originating-user-name', j.user || 'iPad')
      .attr(T.int, 'time-at-creation', up(j.created))
      .attr(T.int, 'time-at-processing', up(j.created))
      .attr(T.int, 'time-at-completed', up(j.at))
      .attr(T.int, 'job-printer-up-time', up());
    return w;
  }

  uri(q, host) {
    const h = host || (this.firstIP() + ':' + this.port);
    return 'ipp://' + h + '/ipp/print/' + q;
  }

  firstIP() {
    for (const list of Object.values(os.networkInterfaces())) for (const a of list || []) if (a.family === 'IPv4' && !a.internal) return a.address;
    return '127.0.0.1';
  }

  printerAttributes(w, q, host) {
    const name = this.baseName() + ' ' + (q === 'strip' ? 'strips' : '4x6');
    const size = [['x-dimension', T.int, 10160], ['y-dimension', T.int, 15240]];
    const mediaCol = [['media-size', T.col, [size]], ['media-top-margin', T.int, 0], ['media-bottom-margin', T.int, 0],
      ['media-left-margin', T.int, 0], ['media-right-margin', T.int, 0], ['media-source', T.keyword, 'main'], ['media-type', T.keyword, 'photographic']];
    w.attr(T.uri, 'printer-uri-supported', this.uri(q, host))
      .attr(T.keyword, 'uri-security-supported', 'none')
      .attr(T.keyword, 'uri-authentication-supported', 'none')
      .attr(T.name, 'printer-name', name)
      .attr(T.text, 'printer-info', name)
      .attr(T.text, 'printer-location', 'Photobooth')
      .attr(T.text, 'printer-make-and-model', 'Photobooth DSLR gedeelde printer')
      .attr(T.text, 'printer-dns-sd-name', name)
      .attr(T.uri, 'printer-uuid', 'urn:uuid:' + this.uuidFor(q))
      .attr(T.uri, 'printer-more-info', 'http://' + (host || this.firstIP() + ':' + this.port) + '/')
      .attr(T.enum, 'printer-state', 3)
      .attr(T.keyword, 'printer-state-reasons', 'none')
      .attr(T.bool, 'printer-is-accepting-jobs', true)
      .attr(T.int, 'printer-up-time', Math.floor((Date.now() - this.started) / 1000) + 1)
      .attr(T.int, 'queued-job-count', 0)
      .attr(T.keyword, 'ipp-versions-supported', ['1.1', '2.0'])
      .attr(T.keyword, 'ipp-features-supported', ['airprint-1.4'])
      .attr(T.enum, 'operations-supported', [0x0002, 0x0004, 0x0008, 0x0009, 0x000A, 0x000B])
      .attr(T.charset, 'charset-configured', 'utf-8')
      .attr(T.charset, 'charset-supported', 'utf-8')
      .attr(T.lang, 'natural-language-configured', 'en')
      .attr(T.lang, 'generated-natural-language-supported', 'en')
      .attr(T.mime, 'document-format-default', 'image/jpeg')
      .attr(T.mime, 'document-format-supported', ['image/jpeg', 'image/urf'])
      .attr(T.keyword, 'urf-supported', ['V1.4', 'W8', 'SRGB24', 'CP1', 'RS300', 'IS1', 'MT1-12'])
      .attr(T.keyword, 'pdl-override-supported', 'attempted')
      .attr(T.keyword, 'compression-supported', 'none')
      .attr(T.bool, 'color-supported', true)
      .attr(T.keyword, 'print-color-mode-default', 'color')
      .attr(T.keyword, 'print-color-mode-supported', ['color', 'monochrome'])
      .attr(T.keyword, 'sides-default', 'one-sided')
      .attr(T.keyword, 'sides-supported', 'one-sided')
      .attr(T.enum, 'print-quality-default', 5)
      .attr(T.enum, 'print-quality-supported', [4, 5])
      .attr(T.res, 'printer-resolution-default', [300, 300])
      .attr(T.res, 'printer-resolution-supported', [300, 300])
      .attr(T.int, 'copies-default', 1)
      .attr(T.range, 'copies-supported', [1, 10])
      .attr(T.enum, 'orientation-requested-default', 3)
      .attr(T.enum, 'orientation-requested-supported', [3, 4])
      .attr(T.keyword, 'print-scaling-default', 'fill')
      .attr(T.keyword, 'print-scaling-supported', ['auto', 'fill', 'fit', 'none'])
      .attr(T.keyword, 'media-default', 'na_index-4x6_4x6in')
      .attr(T.keyword, 'media-supported', 'na_index-4x6_4x6in')
      .attr(T.keyword, 'media-ready', 'na_index-4x6_4x6in')
      .attr(T.keyword, 'media-source-supported', 'main')
      .attr(T.keyword, 'media-type-supported', 'photographic')
      .attr(T.int, 'media-top-margin-supported', 0)
      .attr(T.int, 'media-bottom-margin-supported', 0)
      .attr(T.int, 'media-left-margin-supported', 0)
      .attr(T.int, 'media-right-margin-supported', 0)
      .attr(T.col, 'media-col-default', [mediaCol])
      .attr(T.col, 'media-col-ready', [mediaCol])
      .attr(T.col, 'media-col-database', [mediaCol])
      .attr(T.col, 'media-size-supported', [size])
      .attr(T.keyword, 'media-col-supported', ['media-size', 'media-top-margin', 'media-bottom-margin', 'media-left-margin', 'media-right-margin', 'media-source', 'media-type'])
      .attr(T.keyword, 'job-creation-attributes-supported', ['copies', 'media', 'media-col', 'print-color-mode', 'print-quality', 'print-scaling', 'orientation-requested', 'sides'])
      .attr(T.bool, 'multiple-document-jobs-supported', false)
      .attr(T.keyword, 'which-jobs-supported', ['completed', 'not-completed'])
      .attr(T.keyword, 'printer-kind', 'photo')
      .attr(T.enum, 'finishings-default', 3)
      .attr(T.enum, 'finishings-supported', 3)
      .attr(T.keyword, 'output-bin-default', 'face-up')
      .attr(T.keyword, 'output-bin-supported', 'face-up')
      .attr(T.int, 'pages-per-minute', 4)
      .attr(T.int, 'pages-per-minute-color', 4)
      .attr(T.text, 'printer-device-id', 'MFG:Photobooth;MDL:DSLR gedeelde printer;CMD:URF,JPEG;')
      .attr(T.keyword, 'identify-actions-supported', 'display')
      .attr(T.keyword, 'job-ids-supported', 'none');
  }

  /** Document omzetten naar JPEG('s) voor de printer van deze computer */
  toJPEGs(data, fmt) {
    if (!data || !data.length) throw new Error('lege opdracht');
    const isJPEG = data[0] === 0xFF && data[1] === 0xD8;
    const isURF = data.toString('latin1', 0, 7) === 'UNIRAST';
    if (isJPEG) return [data];
    if (isURF) return decodeURF(data).map(p => this.toJPEG(p));
    throw new Error('formaat ' + (fmt || 'onbekend') + ' wordt niet ondersteund');
  }
}

module.exports = { PrintShare, parseIPP, decodeURF, Writer };
