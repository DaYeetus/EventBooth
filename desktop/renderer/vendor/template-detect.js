/*
 * PBTemplate.analyze(img): herkent van een geüpload printontwerp
 *  - het formaat (2x6, 2x2x6, 4x6 staand/liggend) aan de hand van de verhouding
 *  - doorzichtige gaten (fotovakken) in een PNG/WebP met transparantie
 * Alle posities worden teruggegeven als fractie (0..1) van de afbeelding.
 */
(function (global) {
  'use strict';

  var FORMATS = [
    { format: '2x6', orientation: 'portrait', ratio: 1 / 3, label: '2x6 strip' },
    { format: '4x6', orientation: 'portrait', ratio: 2 / 3, label: '4x6 staand' },
    { format: '4x6', orientation: 'landscape', ratio: 3 / 2, label: '4x6 liggend' }
  ];

  function findHoles(data, w, h) {
    var n = w * h, mask = new Uint8Array(n), alphaPixels = 0, i;
    for (i = 0; i < n; i++) {
      var a = data[i * 4 + 3];
      if (a < 250) alphaPixels++;
      if (a < 128) mask[i] = 1;
    }
    var hasAlpha = alphaPixels > n * 0.005;
    var holes = [];
    if (!hasAlpha) return { hasAlpha: false, holes: holes };

    var seen = new Uint8Array(n), stack = new Int32Array(n);
    for (i = 0; i < n; i++) {
      if (!mask[i] || seen[i]) continue;
      var sp = 0, area = 0, minX = w, minY = h, maxX = 0, maxY = 0;
      stack[sp++] = i; seen[i] = 1;
      while (sp) {
        var p = stack[--sp], x = p % w, y = (p - x) / w;
        area++;
        if (x < minX) minX = x; if (x > maxX) maxX = x;
        if (y < minY) minY = y; if (y > maxY) maxY = y;
        if (x > 0 && mask[p - 1] && !seen[p - 1]) { seen[p - 1] = 1; stack[sp++] = p - 1; }
        if (x < w - 1 && mask[p + 1] && !seen[p + 1]) { seen[p + 1] = 1; stack[sp++] = p + 1; }
        if (y > 0 && mask[p - w] && !seen[p - w]) { seen[p - w] = 1; stack[sp++] = p - w; }
        if (y < h - 1 && mask[p + w] && !seen[p + w]) { seen[p + w] = 1; stack[sp++] = p + w; }
      }
      var bw = maxX - minX + 1, bh = maxY - minY + 1;
      var fill = area / (bw * bh);
      // Fotovak: niet te klein, niet (bijna) het hele ontwerp, en ongeveer rechthoekig
      if (area >= n * 0.004 && area <= n * 0.7 && fill >= 0.55 && bw >= w * 0.03 && bh >= h * 0.03) {
        holes.push({ x: minX / w, y: minY / h, w: bw / w, h: bh / h, round: fill < 0.97 });
      }
    }
    return { hasAlpha: true, holes: holes };
  }

  function analyze(img) {
    var iw = img.naturalWidth || img.width, ih = img.naturalHeight || img.height;
    var ratio = iw / ih;
    var best = FORMATS[0], bestDev = Infinity;
    FORMATS.forEach(function (f) {
      var d = Math.abs(Math.log(ratio / f.ratio));
      if (d < bestDev) { bestDev = d; best = f; }
    });

    // Verkleind analyseren (snel, ook bij grote bestanden)
    var aw = Math.min(400, iw), ah = Math.max(1, Math.round(aw / ratio));
    var c = document.createElement('canvas');
    c.width = aw; c.height = ah;
    var ctx = c.getContext('2d', { willReadFrequently: true });
    ctx.drawImage(img, 0, 0, aw, ah);
    var found = findHoles(ctx.getImageData(0, 0, aw, ah).data, aw, ah);

    var result = {
      width: iw, height: ih,
      format: best.format, orientation: best.orientation, label: best.label,
      deviation: Math.exp(bestDev) - 1,     // 0.02 = 2% afwijking van het echte formaat
      hasAlpha: found.hasAlpha, holes: found.holes
    };

    // Staand 2:3 met gaten die allemaal links óf rechts van het midden liggen = twee strips op één vel
    if (best.format === '4x6' && best.orientation === 'portrait' && found.holes.length >= 2) {
      var left = 0, right = 0, crossing = 0;
      found.holes.forEach(function (hh) {
        if (hh.x + hh.w <= 0.52) left++;
        else if (hh.x >= 0.48) right++;
        else crossing++;
      });
      if (!crossing && left && right) { result.format = '2x2x6'; result.label = '2x2x6 (twee strips)'; }
    }
    return result;
  }

  /* Gaten omzetten naar fotovakken in layout-coördinaten, met fotonummers in leesvolgorde */
  function toSlots(holes, format, W, H) {
    var bleed = Math.round(W * 0.006); // foto iets onder de rand van de overlay laten doorlopen
    var slots = holes.map(function (h) {
      var x = Math.round(h.x * W) - bleed, y = Math.round(h.y * H) - bleed;
      return { x: x, y: y, w: Math.round(h.w * W) + 2 * bleed, h: Math.round(h.h * H) + 2 * bleed, shot: 1, radius: 0 };
    });

    function readingOrder(list) {
      list.sort(function (a, b) { return a.y - b.y; });
      var rows = [], row = null;
      list.forEach(function (s) {
        if (row && s.y - row.top < Math.min(s.h, row.h) * 0.5) { row.items.push(s); }
        else { row = { top: s.y, h: s.h, items: [s] }; rows.push(row); }
      });
      var out = [];
      rows.forEach(function (r) { r.items.sort(function (a, b) { return a.x - b.x; }); out = out.concat(r.items); });
      return out;
    }

    if (format === '2x2x6') {
      var half = W / 2;
      var L = readingOrder(slots.filter(function (s) { return s.x + s.w / 2 < half; }));
      var R = readingOrder(slots.filter(function (s) { return s.x + s.w / 2 >= half; }));
      L.forEach(function (s, i) { s.shot = Math.min(6, i + 1); });
      R.forEach(function (s, i) { s.shot = Math.min(6, i + 1); });
      return L.concat(R);
    }
    var ordered = readingOrder(slots);
    ordered.forEach(function (s, i) { s.shot = (i % 6) + 1; });
    return ordered;
  }

  global.PBTemplate = { analyze: analyze, toSlots: toSlots, findHoles: findHoles };
})(window);
