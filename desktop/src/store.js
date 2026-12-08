'use strict';
/* Instellingen van deze computer (niet per event). Bewaard als JSON in de gebruikersmap van de app. */
const fs = require('fs');
const path = require('path');

const DEFAULTS = {
  serverURL: 'https://www.eventvrienden.nl/Photobooth',
  deviceKey: '',               // photobooth-code (website › Apparaten); zonder code: demostand
  codeRejected: false,         // de website weigerde de code (bestaat niet, op ander apparaat, account uit)
  codeMessage: '',
  installId: '',               // vaste ID van deze installatie (één code = één apparaat)
  eventId: null,
  adminPin: '1234',
  kiosk: true,
  camera: {
    capture: 'webcam',        // webcam | digicamcontrol | gphoto2
    live: 'same',             // same (live view van dezelfde bron) | webcam (capturekaart/webcam)
    webcamId: '',             // deviceId van webcam/capturekaart
    webcamWidth: 1920,
    webcamHeight: 1080,
    digicamUrl: 'http://127.0.0.1:5513',
    gphotoPath: '',           // leeg = automatisch zoeken
    rotate: 0,                // 0 | 90 | 180 | 270 (camera gedraaid gemonteerd)
    alwaysLive: false         // live-beeld ook op het startscherm (altijd aan); alleen foto's
  },
  flash: 'camera',            // camera (flitser van de camera) | led (LED-ring) | none
  print: {
    mode: 'network',          // network (WCM Plus / AirPrint) | system (printer van Windows/Mac, bijv. USB)
    network: { strip: '', '4x6': '' },
    networkNames: { strip: '', '4x6': '' },
    system: { strip: '', '4x6': '' },
    pinned: {},
    share: { enabled: false, name: '', port: 8632 }   // printer delen met iPads op hetzelfde wifi
  },
  led: { enabled: false, type: 'sp107e', deviceId: '', deviceName: '' },
  printCounts: {},
  trigger: { code: '', label: '' },   // toets van de (USB-)startknop; leeg = Spatie of Enter
  sounds: {                           // geluiden: none | ingebouwd (ding, gong, ...) | custom
    volume: 80,
    trigger: 'none', shot: 'none', result: 'none',
    files: { trigger: '', shot: '', result: '' }, labels: { trigger: '', shot: '', result: '' }
  },
  uploadOriginals: false      // volle DSLR-resolutie uploaden (anders verkleind tot 2400 px)
};

function merge(base, extra) {
  const out = Array.isArray(base) ? base.slice() : { ...base };
  for (const k of Object.keys(extra || {})) {
    const v = extra[k];
    out[k] = (v && typeof v === 'object' && !Array.isArray(v) && base && typeof base[k] === 'object' && !Array.isArray(base[k]))
      ? merge(base[k], v) : v;
  }
  return out;
}

// De photobooth-code versleuteld op schijf (Windows: DPAPI, Mac: Sleutelhanger, Linux: keyring als die er is)
function crypt() {
  try {
    const { safeStorage } = require('electron');
    return safeStorage && safeStorage.isEncryptionAvailable() ? safeStorage : null;
  } catch (e) { return null; }
}

class Store {
  constructor(dir) {
    this.file = path.join(dir, 'instellingen.json');
    this.data = merge(DEFAULTS, {});
    let raw = {};
    try { raw = JSON.parse(fs.readFileSync(this.file, 'utf8')); } catch (e) { /* eerste start */ }
    const enc = raw.deviceKeyEnc;
    delete raw.deviceKeyEnc;
    this.data = merge(DEFAULTS, raw);
    const c = crypt();
    if (enc && c) {
      try { this.data.deviceKey = c.decryptString(Buffer.from(enc, 'base64')); } catch (e) { this.data.deviceKey = ''; }
    }
    // Oude instellingen met de code als leesbare tekst: meteen versleuteld opnieuw wegschrijven
    if (c && raw.deviceKey) this.write();
  }
  get() { return this.data; }
  set(patch) {
    this.data = merge(this.data, patch || {});
    this.write();
    return this.data;
  }
  write() {
    const out = Object.assign({}, this.data);
    const c = crypt();
    if (c && out.deviceKey) {
      out.deviceKeyEnc = c.encryptString(out.deviceKey).toString('base64');
      out.deviceKey = '';
    }
    const tmp = this.file + '.tmp';
    fs.writeFileSync(tmp, JSON.stringify(out, null, 2), { mode: 0o600 });
    fs.renameSync(tmp, this.file);
  }
}

module.exports = { Store, DEFAULTS };
