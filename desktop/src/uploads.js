'use strict';
/*
 * Uploadwachtrij (blijft bewaard bij herstarten) + archief van de originele foto's.
 * Het archief wordt 1 dag na het event opgeruimd, maar alleen als de server bevestigt dat alles er staat.
 */
const fs = require('fs');
const path = require('path');

class UploadQueue {
  constructor(dir, api, log) {
    this.qdir = path.join(dir, 'wachtrij');
    this.adir = path.join(dir, 'archief');
    fs.mkdirSync(this.qdir, { recursive: true });
    fs.mkdirSync(this.adir, { recursive: true });
    this.api = api;
    this.log = log;
    this.running = false;
    this.lastError = '';
    this.onStatus = () => {};
  }

  pending() {
    return fs.readdirSync(this.qdir).filter(d => fs.existsSync(path.join(this.qdir, d, 'item.json')))
      .map(d => { try { return JSON.parse(fs.readFileSync(path.join(this.qdir, d, 'item.json'), 'utf8')); } catch (e) { return null; } })
      .filter(Boolean).sort((a, b) => a.takenAt < b.takenAt ? -1 : 1);
  }

  /** Nieuwe sessie: bestanden (Buffers) wegschrijven, archiveren en in de wachtrij zetten. */
  add(item, strip, photos, originals) {
    const d = path.join(this.qdir, item.token);
    fs.mkdirSync(d, { recursive: true });
    fs.writeFileSync(path.join(d, 'strip.jpg'), strip);
    photos.forEach((p, i) => fs.writeFileSync(path.join(d, 'photo_' + (i + 1) + '.jpg'), p));
    item.photoCount = photos.length;
    fs.writeFileSync(path.join(d, 'item.json'), JSON.stringify(item));

    // Archief per event (originelen van de camera + de strip)
    const ad = path.join(this.adir, item.eventId + '-' + String(item.eventName || '').replace(/[^\w\- ]+/g, '').slice(0, 40));
    fs.mkdirSync(ad, { recursive: true });
    const stamp = item.takenAt.replace(/[:T]/g, '-').slice(0, 19);
    fs.writeFileSync(path.join(ad, stamp + '-print.jpg'), strip);
    (originals || []).forEach((f, i) => { try { fs.copyFileSync(f, path.join(ad, stamp + '-' + (i + 1) + path.extname(f))); } catch (e) {} });
    const infoF = path.join(ad, '.sessies.json');
    let info = { eventId: item.eventId, eventDate: item.eventDate || null, tokens: [] };
    try { info = JSON.parse(fs.readFileSync(infoF, 'utf8')); } catch (e) {}
    if (item.eventDate) info.eventDate = item.eventDate;
    if (!info.tokens.includes(item.token)) info.tokens.push(item.token);
    fs.writeFileSync(infoF, JSON.stringify(info));
    this.kick();
  }

  /** Gast wil de foto niet digitaal bewaren: uit wachtrij en archief halen en op de server verwijderen. */
  remove(item) {
    const d = path.join(this.qdir, item.token);
    fs.rmSync(d, { recursive: true, force: true });
    fs.mkdirSync(d, { recursive: true });
    fs.writeFileSync(path.join(d, 'item.json'), JSON.stringify({ token: item.token, eventId: item.eventId, takenAt: item.takenAt, deleted: true }));
    const ad = path.join(this.adir, item.eventId + '-' + String(item.eventName || '').replace(/[^\w\- ]+/g, '').slice(0, 40));
    const stamp = String(item.takenAt).replace(/[:T]/g, '-').slice(0, 19);
    try {
      for (const f of fs.readdirSync(ad)) if (f.startsWith(stamp + '-')) fs.rmSync(path.join(ad, f), { force: true });
      const infoF = path.join(ad, '.sessies.json');
      const info = JSON.parse(fs.readFileSync(infoF, 'utf8'));
      info.tokens = (info.tokens || []).filter(t => t !== item.token);
      fs.writeFileSync(infoF, JSON.stringify(info));
    } catch (e) { /* geen archief */ }
    this.log('booth', 'sessie ' + item.token.slice(0, 6) + ' verwijderd op verzoek van de gast');
    this.kick();
  }

  setPrintCount(token, count) {
    const f = path.join(this.qdir, token, 'item.json');
    if (fs.existsSync(f)) {
      const it = JSON.parse(fs.readFileSync(f, 'utf8'));
      it.printCount = count;
      fs.writeFileSync(f, JSON.stringify(it));
      return true;
    }
    return false;
  }

  async kick() {
    if (this.running || !this.api.configured) return;
    this.running = true;
    try {
      for (;;) {
        const items = this.pending();
        this.onStatus(items.length);
        if (!items.length) break;
        const it = items[0];
        const d = path.join(this.qdir, it.token);
        try {
          if (it.deleted) {
            try {
              await this.api.request('api/v1/events/' + it.eventId + '/sessions/' + it.token + '/delete', { method: 'POST', timeout: 15000 });
            } catch (e) { if (e.status !== 404) throw e; }
            fs.rmSync(d, { recursive: true, force: true });
            this.lastError = '';
            continue;
          }
          const photos = [];
          for (let i = 1; i <= (it.photoCount || 0); i++) photos.push(path.join(d, 'photo_' + i + '.jpg'));
          await this.api.uploadSession(it, { strip: path.join(d, 'strip.jpg'), photos });
          fs.rmSync(d, { recursive: true, force: true });
          this.lastError = '';
          this.log('upload', 'sessie ' + it.token.slice(0, 6) + ' geüpload');
        } catch (e) {
          this.lastError = e.message;
          this.log('upload', 'mislukt: ' + e.message + ' (opnieuw over 15 s)');
          setTimeout(() => this.kick(), 15000);
          break;
        }
      }
    } finally { this.running = false; }
  }

  /** Archief opruimen: 1 dag na het (laatste dag van het) event, als niets meer in de wachtrij staat en de server alles heeft. */
  async cleanup() {
    if (!this.api.configured) return 'Geen server ingesteld.';
    const pendingEvents = new Set(this.pending().map(i => i.eventId));
    let removed = 0, kept = 0;
    for (const name of fs.readdirSync(this.adir)) {
      const d = path.join(this.adir, name);
      const eventId = parseInt(name, 10);
      if (!eventId || !fs.statSync(d).isDirectory()) continue;
      let info = null;
      try { info = JSON.parse(fs.readFileSync(path.join(d, '.sessies.json'), 'utf8')); } catch (e) {}
      const files = fs.readdirSync(d).filter(f => !f.startsWith('.'));
      const lastMs = files.reduce((m, f) => Math.max(m, fs.statSync(path.join(d, f)).mtimeMs), 0);
      let base = new Date(lastMs || Date.now()); base.setHours(0, 0, 0, 0);
      if (info && info.eventDate) { const e = new Date(info.eventDate + 'T00:00:00'); if (e > base) base = e; }
      if (Date.now() < base.getTime() + 36 * 3600 * 1000 || pendingEvents.has(eventId)) { kept++; continue; }
      try {
        const r = await this.api.verify(eventId, (info && info.tokens) || []);
        const local = files.filter(f => f.endsWith('-print.jpg')).length;
        const ok = r.photos_deleted || (info && info.tokens.length ? r.missing.length === 0 : r.count >= local);
        if (!ok) { kept++; this.log('opruimen', name + ': server mist nog sessies, blijft staan'); continue; }
        fs.rmSync(d, { recursive: true, force: true });
        removed++;
        this.log('opruimen', name + ': ' + files.length + ' bestanden verwijderd (alles staat online)');
      } catch (e) { kept++; }
    }
    return removed ? removed + ' event(s) opgeruimd.' : 'Niets op te ruimen (' + kept + ' event(s) bewaard).';
  }
}

module.exports = { UploadQueue };
