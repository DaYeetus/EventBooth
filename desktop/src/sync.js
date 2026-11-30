'use strict';
/* Event ophalen en lokaal bewaren (werkt daarna ook zonder internet), plus live bijwerken. */
const fs = require('fs');
const path = require('path');

const EXT = { 'image/jpeg': 'jpg', 'image/png': 'png', 'image/webp': 'webp', 'image/gif': 'gif', 'video/mp4': 'mp4',
  'audio/mpeg': 'mp3', 'audio/wav': 'wav', 'audio/mp4': 'm4a', 'audio/ogg': 'ogg',
  'font/ttf': 'ttf', 'font/otf': 'otf', 'font/woff': 'woff', 'font/woff2': 'woff2', 'application/x-font-ttf': 'ttf' };

class EventSync {
  constructor(dir, api, log) {
    this.dir = path.join(dir, 'events');
    fs.mkdirSync(this.dir, { recursive: true });
    this.api = api;
    this.log = log;
    this.current = null;     // { config, assetFiles: {id: absolutePath} }
    this.syncing = false;
    this.timer = null;
    this.isBusy = () => false;
    this.isDemo = () => false;
    this.onChange = () => {};
    this.status = '';
  }

  eventDir(id) { return path.join(this.dir, String(id)); }

  loadCached(id) {
    try {
      const cfg = JSON.parse(fs.readFileSync(path.join(this.eventDir(id), 'event.json'), 'utf8'));
      this.current = { config: cfg, assetFiles: this.assetFiles(cfg) };
      return this.current;
    } catch (e) { return null; }
  }

  assetFiles(cfg) {
    const out = {};
    for (const a of cfg.assets || []) {
      const f = path.join(this.eventDir(cfg.id), 'assets', a.id + '-' + a.version + '.' + (EXT[a.mime] || 'bin'));
      if (fs.existsSync(f)) out[a.id] = f;
    }
    return out;
  }

  async sync(id) {
    if (this.syncing) return this.current;
    this.syncing = true;
    try {
      const cfg = await this.api.event(id);
      const adir = path.join(this.eventDir(id), 'assets');
      fs.mkdirSync(adir, { recursive: true });
      const keep = new Set();
      for (const a of cfg.assets || []) {
        const name = a.id + '-' + a.version + '.' + (EXT[a.mime] || 'bin');
        keep.add(name);
        const f = path.join(adir, name);
        if (!fs.existsSync(f)) {
          this.status = 'Downloaden: ' + name;
          await this.api.download(a.url, f);
        }
      }
      // Oude versies opruimen
      for (const f of fs.readdirSync(adir)) if (!keep.has(f)) { try { fs.unlinkSync(path.join(adir, f)); } catch (e) {} }
      fs.writeFileSync(path.join(this.eventDir(id), 'event.json'), JSON.stringify(cfg));
      const changed = !this.current || this.current.config.version !== cfg.version || this.current.config.id !== cfg.id;
      this.current = { config: cfg, assetFiles: this.assetFiles(cfg) };
      this.status = 'Bijgewerkt om ' + new Date().toLocaleTimeString('nl-NL');
      if (changed) this.onChange(this.current);
      return this.current;
    } finally { this.syncing = false; }
  }

  /** Elke 4 seconden kijken of het event online is aangepast (zelfde als de iPad). */
  startAutoRefresh() {
    if (this.timer) return;
    this.timer = setInterval(async () => {
      const cur = this.current;
      if (!cur || !cur.config.id || this.syncing || this.isBusy() || !this.api.configured || this.isDemo()) return;
      try {
        const v = await this.api.version(cur.config.id);
        if (v && v.version && v.version !== cur.config.version && !this.isBusy()) {
          this.log('sync', 'online gewijzigd, bijwerken');
          await this.sync(cur.config.id);
        } else {
          this.status = 'Automatisch bijwerken: aan (' + new Date().toLocaleTimeString('nl-NL') + ')';
        }
      } catch (e) {
        this.status = 'Automatisch bijwerken: ' + e.message;
      }
    }, 4000);
  }
}

module.exports = { EventSync };
