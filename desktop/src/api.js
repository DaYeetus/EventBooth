'use strict';
/* Praat met de website (zelfde API als de iPad-app). */

class API {
  constructor(store) {
    this.store = store;
    this.onCode = () => {};   // (ok, melding) — de code is (niet meer) geldig
    if (!store.get().installId) store.set({ installId: require('crypto').randomUUID() });
  }

  get configured() {
    const s = this.store.get();
    return !!(s.serverURL && s.deviceKey && s.deviceKey.trim().length >= 16);
  }

  installName() {
    const os = require('os');
    const name = os.hostname().replace(/\.local$/i, '') + ' (' + ({ darwin: 'Mac', win32: 'Windows', linux: 'Linux' }[process.platform] || process.platform) + ', DSLR-app)';
    return name.normalize('NFD').replace(/[^\x20-\x7e]/g, '').slice(0, 150);
  }

  url(p) {
    const base = this.store.get().serverURL.replace(/\/+$/, '');
    return base + '/' + p.replace(/^\/+/, '');
  }

  headers(extra) {
    const s = this.store.get();
    return Object.assign({ Authorization: 'Bearer ' + s.deviceKey.trim(), Accept: 'application/json',
      'User-Agent': 'PhotoboothDSLR/0.7', 'X-Install-Id': s.installId, 'X-Install-Name': this.installName() }, extra || {});
  }

  async request(p, opts = {}) {
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), opts.timeout || 30000);
    try {
      const r = await fetch(this.url(p), { ...opts, headers: this.headers(opts.headers), signal: ctrl.signal });
      const text = await r.text();
      let json = null;
      try { json = text ? JSON.parse(text) : null; } catch (e) { /* geen JSON */ }
      if (r.ok) this.onCode(true);
      // Pincode van het account (website › Instellingen) geldt voor alle booths
      if (r.ok && json && json.booth && typeof json.booth.admin_pin === 'string' && /^\d{4,8}$/.test(json.booth.admin_pin)
          && json.booth.admin_pin !== this.store.get().adminPin) {
        this.store.set({ adminPin: json.booth.admin_pin });
      }
      else if ([401, 403, 409].includes(r.status) && json && ['invalid_code', 'account_disabled', 'in_use'].includes(json.code)) this.onCode(false, json.error);
      if (!r.ok) {
        const msg = (json && json.error) || (r.status === 404 ? 'Niet gevonden (404). Klopt het server-adres? Of is de website nog niet bijgewerkt?' :
          r.status === 401 ? 'Sleutel van deze computer klopt niet (401).' : 'Server gaf ' + r.status);
        const err = new Error(msg); err.status = r.status; throw err;
      }
      return json;
    } finally { clearTimeout(timer); }
  }

  ping() { return this.request('api/v1/ping', { timeout: 8000 }); }
  release() { return this.request('api/v1/release', { method: 'POST', timeout: 8000 }); }
  events(all) { return this.request('api/v1/events' + (all ? '?all=1' : '')); }
  event(id) { return this.request('api/v1/events/' + id); }
  version(id) { return this.request('api/v1/events/' + id + '/version', { timeout: 8000 }); }

  async download(url, dest) {
    const fs = require('fs');
    const r = await fetch(url, { headers: this.headers() });
    if (!r.ok) throw new Error('Download mislukt (' + r.status + ')');
    const buf = Buffer.from(await r.arrayBuffer());
    fs.writeFileSync(dest + '.part', buf);
    fs.renameSync(dest + '.part', dest);
  }

  /** Sessie uploaden: zelfde velden als de iPad (strip, losse foto's, token, tijd, prints). */
  async uploadSession(item, files) {
    const fs = require('fs');
    const form = new FormData();
    form.append('token', item.token);
    form.append('taken_at', item.takenAt);
    form.append('print_count', String(item.printCount || 0));
    form.append('kind', item.kind || 'photo');
    if (files.strip) form.append('strip', new Blob([fs.readFileSync(files.strip)], { type: 'image/jpeg' }), 'strip.jpg');
    (files.photos || []).forEach((p, i) => form.append('photos[]', new Blob([fs.readFileSync(p)], { type: 'image/jpeg' }), 'photo_' + (i + 1) + '.jpg'));
    return this.request('api/v1/events/' + item.eventId + '/sessions', { method: 'POST', body: form, timeout: 180000 });
  }

  /** Aantal prints bijwerken (zelfde sessie-endpoint; bestaande sessie wordt aangevuld). */
  updatePrintCount(eventId, token, count) {
    const form = new FormData();
    form.append('token', token);
    form.append('print_count', String(count));
    return this.request('api/v1/events/' + eventId + '/sessions', { method: 'POST', body: form });
  }

  verify(eventId, tokens) {
    return this.request('api/v1/events/' + eventId + '/verify', {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ tokens })
    });
  }

  status(body) {
    return this.request('api/v1/status', {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body), timeout: 20000
    });
  }

  devlog(text) {
    return this.request('api/v1/devlog', {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ printlog: text })
    });
  }
}

module.exports = { API };
