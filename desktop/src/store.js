'use strict';
/* Instellingen van deze computer (niet per event). Bewaard als JSON in de gebruikersmap van de app. */
const fs = require('fs');
const path = require('path');

const DEFAULTS = {
  serverURL: 'https://www.eventvrienden.nl/Photobooth',
  deviceKey: '',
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
    rotate: 0                 // 0 | 90 | 180 | 270 (camera gedraaid gemonteerd)
  },
  flash: 'camera',            // camera (flitser van de camera) | led (LED-ring) | none
  print: {
    mode: 'network',          // network (WCM Plus / AirPrint) | system (printer van Windows/Mac, bijv. USB)
    network: { strip: '', '4x6': '' },
    networkNames: { strip: '', '4x6': '' },
    system: { strip: '', '4x6': '' },
    pinned: {}
  },
  led: { enabled: false, type: 'sp107e', deviceId: '', deviceName: '' },
  printCounts: {},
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

class Store {
  constructor(dir) {
    this.file = path.join(dir, 'instellingen.json');
    this.data = merge(DEFAULTS, {});
    try { this.data = merge(DEFAULTS, JSON.parse(fs.readFileSync(this.file, 'utf8'))); } catch (e) { /* eerste start */ }
  }
  get() { return this.data; }
  set(patch) {
    this.data = merge(this.data, patch || {});
    const tmp = this.file + '.tmp';
    fs.writeFileSync(tmp, JSON.stringify(this.data, null, 2));
    fs.renameSync(tmp, this.file);
    return this.data;
  }
}

module.exports = { Store, DEFAULTS };
