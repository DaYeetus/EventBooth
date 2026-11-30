/*
 * LED-ring via Bluetooth (Web Bluetooth): SP105E en SP107E/Salsa-module.
 * Zelfde opdrachten als de iPad-app.
 */
(function () {
  'use strict';
  var SERVICE = 0xffe0, CHAR = 0xffe1;

  function hexToRgb(h) {
    h = (h || '#ffffff').replace('#', '');
    return [parseInt(h.substr(0, 2), 16) || 0, parseInt(h.substr(2, 2), 16) || 0, parseInt(h.substr(4, 2), 16) || 0];
  }
  function mix(a, b, t) { return [0, 1, 2].map(function (i) { return Math.round(a[i] + (b[i] - a[i]) * t); }); }
  function sleep(ms) { return new Promise(function (r) { setTimeout(r, ms); }); }

  function LED() {
    this.type = 'sp107e';
    this.device = null; this.char = null;
    this.queue = Promise.resolve();
    this.knownBrightness = null; this.knownSpeed = null; this.inEffect = false; this.white = -1;
    this.loop = 0;
    this.onState = function () {};
  }

  LED.prototype.ready = function () { return !!this.char; };

  /** Verbinden. Zonder bewaard apparaat verschijnt de lijst in het beheerscherm. Moet na een tik/klik. */
  LED.prototype.connect = function () {
    var self = this;
    if (!navigator.bluetooth) return Promise.reject(new Error('Bluetooth wordt op deze computer niet ondersteund'));
    return navigator.bluetooth.requestDevice({ acceptAllDevices: true, optionalServices: [SERVICE] })
      .then(function (dev) {
        self.device = dev;
        dev.addEventListener('gattserverdisconnected', function () { self.char = null; window.pb.diag({ led: false }); self.onState('Verbinding verbroken'); });
        return dev.gatt.connect();
      })
      .then(function (srv) { return srv.getPrimaryService(SERVICE); })
      .then(function (svc) { return svc.getCharacteristic(CHAR); })
      .then(function (ch) {
        self.char = ch;
        self.knownBrightness = null; self.knownSpeed = null; self.inEffect = false; self.white = -1;
        window.pb.diag({ led: true });
        self.onState('Verbonden met ' + (self.device.name || 'LED-controller'));
        return { id: self.device.id, name: self.device.name || '' };
      });
  };

  LED.prototype.disconnect = function () {
    this.stopLoop();
    if (this.device && this.device.gatt.connected) this.device.gatt.disconnect();
    this.char = null;
  };

  LED.prototype.raw = function (bytes) {
    var self = this;
    if (!self.char) return Promise.resolve();
    self.queue = self.queue.then(function () {
      var data = new Uint8Array(bytes);
      var w = self.char.writeValueWithoutResponse ? self.char.writeValueWithoutResponse(data) : self.char.writeValue(data);
      return w.then(function () { return sleep(25); }).catch(function () {});
    });
    return self.queue;
  };

  LED.prototype.cmd = function (op, a, b, c) {
    a = a || 0; b = b || 0; c = c || 0;
    return this.type === 'sp105e' ? this.raw([0x38, a, b, c, op]) : this.raw([a, b, c, op]);
  };

  LED.prototype.setWhite = function (v) {
    if (this.type !== 'sp107e' || this.white === v) return;
    this.white = v;
    this.cmd(0x0b, v);
  };

  LED.prototype.color = function (rgb) {
    if (this.type === 'sp105e') return this.cmd(0x1e, rgb[0], rgb[1], rgb[2]);
    if (this.inEffect) { this.cmd(0x08, 0xb5); this.inEffect = false; }
    this.setWhite(0);
    return this.cmd(0x0c, rgb[0], rgb[1], rgb[2]);
  };

  LED.prototype.brightness = function (level) {
    var t = Math.max(0, Math.min(6, level | 0));
    if (this.type === 'sp107e') return this.cmd(0x0a, Math.round(t / 6 * 255));
    if (this.knownBrightness === null) { for (var i = 0; i < 7; i++) this.cmd(0x28); this.knownBrightness = 0; }
    var d = t - this.knownBrightness;
    for (var k = 0; k < Math.abs(d); k++) this.cmd(d > 0 ? 0x2a : 0x28);
    this.knownBrightness = t;
  };

  LED.prototype.speed = function (level) {
    var t = Math.max(0, Math.min(6, level | 0));
    if (this.type === 'sp107e') return this.cmd(0x09, 1 + t * 30);
    if (this.knownSpeed === null) { for (var i = 0; i < 7; i++) this.cmd(0x09); this.knownSpeed = 0; }
    var d = t - this.knownSpeed;
    for (var k = 0; k < Math.abs(d); k++) this.cmd(d > 0 ? 0x03 : 0x09);
    this.knownSpeed = t;
  };

  LED.prototype.animation = function (n) {
    if (this.type === 'sp105e') return this.cmd(0x2c, Math.max(0, Math.min(200, n)));
    this.setWhite(0);
    this.inEffect = true;
    return this.cmd(0x08, Math.max(1, Math.min(180, n)));
  };

  LED.prototype.stopLoop = function () { this.loop++; };

  /** Startscherm-verlichting volgens de instellingen van het event. */
  LED.prototype.idle = function (s) {
    if (!this.ready() || !s) return;
    this.stopLoop();
    var colors = (s.idle_colors || []).map(hexToRgb);
    if (s.idle_mode === 'off') return this.color([0, 0, 0]);
    this.brightness(s.idle_brightness);
    if (s.idle_mode === 'static') return this.color(colors[0] || [255, 255, 255]);
    if (s.idle_mode === 'animation') { this.animation(s.animation); return this.speed(s.animation_speed); }
    if (colors.length < 2) return this.color(colors[0] || [255, 255, 255]);
    var self = this, my = this.loop, hold = Math.max(1, s.cycle_seconds || 2) * 1000;
    var fade = Math.min(1500, Math.max(300, hold * 0.6)), step = 80, steps = Math.max(1, Math.round(fade / step));
    (async function () {
      var i = 0;
      self.color(colors[0]);
      while (my === self.loop) {
        var from = colors[i % colors.length], to = colors[(i + 1) % colors.length];
        for (var k = 1; k <= steps && my === self.loop; k++) { self.color(mix(from, to, k / steps)); await sleep(step); }
        await sleep(Math.max(100, hold - fade));
        i++;
      }
    })();
  };

  LED.prototype.countdown = function (s) {
    if (!this.ready() || !s) return;
    this.stopLoop();
    this.brightness(s.idle_brightness);
    this.color(hexToRgb(s.countdown_color));
  };

  LED.prototype.flash = function (s) {
    if (!this.ready() || !s) return;
    this.stopLoop();
    var mode = s.flash_mode || 'white1';
    if (this.type === 'sp105e') {
      if (mode === 'white2') this.cmd(0x56); else if (mode === 'rgb') this.cmd(0x1e, 255, 255, 255); else this.cmd(0x3b);
      return this.brightness(s.flash_brightness);
    }
    var level = Math.round(Math.max(0, Math.min(6, s.flash_brightness)) / 6 * 255);
    if (this.inEffect) { this.cmd(0x08, 0xb5); this.inEffect = false; }
    if (mode === 'white2') { this.cmd(0x0c, 255, 255, 255); this.white = level; this.cmd(0x0b, level); }
    else if (mode === 'rgb') { this.setWhite(0); this.cmd(0x0c, 255, 255, 255); }
    else { this.cmd(0x0c, 0, 0, 0); this.white = level; this.cmd(0x0b, level); }
    return this.cmd(0x0a, level);
  };

  window.PBLED = new LED();
})();
