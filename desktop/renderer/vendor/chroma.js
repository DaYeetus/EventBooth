/*
 * Greenscreen: het groen in een foto vervangen door een gekozen achtergrond.
 * Zelfde rekenregels als de iPad-app (GreenScreen.swift):
 *   dominantie = g - max(r, b)   (hoe "groen" een pixel is)
 *   x = dominantie / dominantie van de sleutelkleur
 *   x <= t0 → blijft staan, x >= t1 → wordt achtergrond, daartussen zachte overgang
 *   groene gloed (spill): g -= spill × dominantie
 * Gebruikt op de website (testvoorbeeld) en in de DSLR-app (foto's en live beeld).
 */
(function (root) {
  'use strict';

  var DEFAULT_KEY = [0, 177, 64];

  function hexToRgb(hex) {
    var m = /^#?([0-9a-f]{2})([0-9a-f]{2})([0-9a-f]{2})$/i.exec(hex || '');
    return m ? [parseInt(m[1], 16), parseInt(m[2], 16), parseInt(m[3], 16)] : null;
  }

  /** Sleutelkleur uit de bovenrand van de foto (daar zit bijna altijd alleen het doek) */
  function autoKey(data, w, h) {
    var rows = Math.max(1, Math.round(h * 0.12)), step = Math.max(1, Math.round(w / 200));
    var r = 0, g = 0, b = 0, n = 0;
    for (var y = 0; y < rows; y += Math.max(1, Math.round(rows / 20))) {
      for (var x = 0; x < w; x += step) {
        var i = (y * w + x) * 4, R = data[i], G = data[i + 1], B = data[i + 2];
        if (G > R + 15 && G > B + 15) { r += R; g += G; b += B; n++; }
      }
    }
    if (n < 20) return DEFAULT_KEY.slice();
    return [r / n, g / n, b / n];
  }

  /** Instellingen van het event omzetten naar rekenwaarden */
  function params(gs, key) {
    gs = gs || {};
    var k = Math.max(0.12, (key[1] - Math.max(key[0], key[2])) / 255);
    var sens = gs.sensitivity == null ? 50 : +gs.sensitivity;
    var soft = gs.softness == null ? 40 : +gs.softness;
    var t1 = 0.75 - sens * 0.005;                 // 0 → 0.75 (streng), 100 → 0.25 (ruim)
    var t0 = Math.max(0.02, t1 - 0.02 - soft * 0.005);
    return { k: k, t0: t0, t1: t1, spill: (gs.spill == null ? 70 : +gs.spill) / 100 };
  }

  /** Pixels bewerken: alpha voor het groen, groene gloed eruit */
  function keyPixels(data, p) {
    var inv = 1 / (p.k * 255), t0 = p.t0, span = Math.max(0.001, p.t1 - p.t0), spill = p.spill;
    for (var i = 0, n = data.length; i < n; i += 4) {
      var r = data[i], g = data[i + 1], b = data[i + 2];
      var mx = r > b ? r : b;
      var dom = g - mx;
      if (dom <= 0) continue;
      var x = dom * inv;
      var a;
      if (x <= t0) a = 1;
      else if (x >= p.t1) a = 0;
      else { var t = (x - t0) / span; a = 1 - t * t * (3 - 2 * t); }
      data[i + 1] = g - spill * dom;
      data[i + 3] = Math.round(a * data[i + 3]);
    }
  }

  function canvas(w, h) {
    var c = document.createElement('canvas'); c.width = w; c.height = h; return c;
  }

  /** Achtergrond vullend (cover) tekenen */
  function drawCover(ctx, img, w, h) {
    var iw = img.naturalWidth || img.videoWidth || img.width, ih = img.naturalHeight || img.videoHeight || img.height;
    if (!iw || !ih) return;
    var s = Math.max(w / iw, h / ih);
    ctx.drawImage(img, (w - iw * s) / 2, (h - ih * s) / 2, iw * s, ih * s);
  }

  /**
   * Foto (img/canvas/video) samenvoegen met de achtergrond.
   * opts: { width, height (uitvoer, standaard die van de foto), key: [r,g,b] (anders automatisch / instelling), target: canvas }
   * Geeft { canvas, key } terug; bewaar key om bij volgende foto's/frames dezelfde sleutel te gebruiken.
   */
  function composite(src, bg, gs, opts) {
    opts = opts || {};
    var sw = src.naturalWidth || src.videoWidth || src.width, sh = src.naturalHeight || src.videoHeight || src.height;
    var w = opts.width || sw, h = opts.height || sh;
    var tmp = opts._tmp || canvas(w, h);
    if (tmp.width !== w || tmp.height !== h) { tmp.width = w; tmp.height = h; }
    var tx = tmp.getContext('2d', { willReadFrequently: true });
    tx.clearRect(0, 0, w, h);
    tx.drawImage(src, 0, 0, w, h);
    var id = tx.getImageData(0, 0, w, h);
    var key = opts.key || hexToRgb(gs && gs.key_color) || autoKey(id.data, w, h);
    keyPixels(id.data, params(gs, key));
    tx.putImageData(id, 0, 0);
    var out = opts.target || canvas(w, h);
    if (out.width !== w || out.height !== h) { out.width = w; out.height = h; }
    var ox = out.getContext('2d');
    ox.clearRect(0, 0, w, h);
    if (bg) drawCover(ox, bg, w, h); else { ox.fillStyle = '#000'; ox.fillRect(0, 0, w, h); }
    ox.drawImage(tmp, 0, 0);
    return { canvas: out, key: key };
  }

  root.PBChroma = { composite: composite, autoKey: autoKey, params: params, keyPixels: keyPixels, hexToRgb: hexToRgb, drawCover: drawCover };
})(typeof window !== 'undefined' ? window : this);
