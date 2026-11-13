/*
 * PBLayout: tekent een printlayout op een <canvas>.
 * Dezelfde tekenvolgorde gebruikt de iPad-app (StripRenderer.swift):
 *   1. achtergrondkleur  2. achtergrondafbeelding  3. foto's  4. overlay  5. teksten
 */
(function (global) {
  'use strict';

  var MONTHS = ['januari', 'februari', 'maart', 'april', 'mei', 'juni', 'juli', 'augustus', 'september', 'oktober', 'november', 'december'];
  var imageCache = {};
  var fontCache = {};
  var ready = {};      // src -> geladen afbeelding (of null), voor snel tekenen zonder te wachten
  var scaledCache = {}; // verkleinde kopie per formaat, zodat grote PNG's niet elke keer geschaald worden

  /* Afbeelding op exact het doelformaat (in pixels) klaarzetten */
  function scaled(img, src, pw, ph) {
    if (!img) return null;
    if (img.width <= pw * 1.2 && img.height <= ph * 1.2) return img;
    var key = src + '|' + pw + 'x' + ph;
    if (!scaledCache[key]) {
      var c = document.createElement('canvas');
      c.width = pw; c.height = ph;
      var x = c.getContext('2d');
      x.imageSmoothingQuality = 'high';
      x.drawImage(img, 0, 0, pw, ph);
      scaledCache[key] = c;
    }
    return scaledCache[key];
  }

  function loadImage(src) {
    if (!src) return Promise.resolve(null);
    if (!imageCache[src]) {
      imageCache[src] = new Promise(function (resolve) {
        var img = new Image();
        img.onload = function () { ready[src] = img; resolve(img); };
        img.onerror = function () { ready[src] = null; resolve(null); };
        img.src = src;
      });
    }
    return imageCache[src];
  }

  function loadFont(assetId, src) {
    if (!assetId || !src || !global.FontFace) return Promise.resolve(null);
    var family = 'pbfont' + assetId;
    if (!fontCache[family]) {
      var ff = new FontFace(family, 'url(' + src + ')');
      fontCache[family] = ff.load().then(function (f) { document.fonts.add(f); fontCache[family].done = true; return family; })
        .catch(function () { fontCache[family].done = true; return null; });
    }
    return fontCache[family];
  }

  function formatDate(iso) {
    if (!iso) return '';
    var p = String(iso).split('-');
    if (p.length !== 3) return iso;
    return parseInt(p[2], 10) + ' ' + MONTHS[parseInt(p[1], 10) - 1] + ' ' + p[0];
  }

  function fillText(text, opts) {
    return String(text || '')
      .replace(/\{event\}/g, opts.eventName || '')
      .replace(/\{date\}/g, formatDate(opts.eventDate))
      .replace(/\{datum\}/g, formatDate(opts.eventDate));
  }

  function roundRect(ctx, x, y, w, h, r) {
    r = Math.max(0, Math.min(r || 0, w / 2, h / 2));
    ctx.beginPath();
    ctx.moveTo(x + r, y);
    ctx.arcTo(x + w, y, x + w, y + h, r);
    ctx.arcTo(x + w, y + h, x, y + h, r);
    ctx.arcTo(x, y + h, x, y, r);
    ctx.arcTo(x, y, x + w, y, r);
    ctx.closePath();
  }

  /* Afbeelding schalen en bijsnijden zodat het vak helemaal gevuld is ("aspect fill") */
  function drawCover(ctx, img, x, y, w, h) {
    var s = Math.max(w / img.width, h / img.height);
    var sw = w / s, sh = h / s;
    var sx = (img.width - sw) / 2, sy = (img.height - sh) / 2;
    ctx.drawImage(img, sx, sy, sw, sh, x, y, w, h);
  }

  var PLACEHOLDER_COLORS = [['#f7b267', '#f25c54'], ['#7bdff2', '#b2a4ff'], ['#9be7a1', '#2bb3b1'], ['#ffd6e0', '#c86b98'], ['#ffe66d', '#ff8c42'], ['#a0c4ff', '#4361ee']];

  function drawPlaceholder(ctx, slot) {
    var c = PLACEHOLDER_COLORS[(slot.shot - 1) % PLACEHOLDER_COLORS.length];
    var g = ctx.createLinearGradient(slot.x, slot.y, slot.x + slot.w, slot.y + slot.h);
    g.addColorStop(0, c[0]);
    g.addColorStop(1, c[1]);
    ctx.fillStyle = g;
    ctx.fillRect(slot.x, slot.y, slot.w, slot.h);
    // eenvoudig silhouet
    var cx = slot.x + slot.w / 2, base = slot.y + slot.h;
    var r = Math.min(slot.w, slot.h) * 0.16;
    ctx.fillStyle = 'rgba(255,255,255,.55)';
    ctx.beginPath();
    ctx.arc(cx, base - slot.h * 0.55, r, 0, Math.PI * 2);
    ctx.fill();
    ctx.beginPath();
    ctx.ellipse(cx, base, r * 2.1, slot.h * 0.3, 0, Math.PI, 0);
    ctx.fill();
  }

  function render(canvas, layout, opts) {
    opts = opts || {};
    var assetUrl = opts.assetUrl || {};
    var W = layout.width, H = layout.height;
    var maxH = opts.maxHeight || H;
    var scale = opts.scale || Math.min(1, maxH / H);
    var dpr = opts.pixelRatio || global.devicePixelRatio || 1;
    var pw = Math.round(W * scale * dpr), ph = Math.round(H * scale * dpr);
    // Alleen aanpassen als het formaat echt verandert (opnieuw instellen wist en herbouwt het canvas)
    if (canvas.width !== pw || canvas.height !== ph) {
      canvas.width = pw;
      canvas.height = ph;
      canvas.style.width = Math.round(W * scale) + 'px';
      canvas.style.height = Math.round(H * scale) + 'px';
    }

    var fontIds = {};
    (layout.texts || []).forEach(function (t) { if (t.font_asset) fontIds[t.font_asset] = true; });

    var jobs = [
      loadImage(layout.background_asset ? assetUrl[layout.background_asset] : null),
      loadImage(layout.overlay_asset ? assetUrl[layout.overlay_asset] : null),
      Promise.all((opts.photos || []).map(loadImage)),
      Promise.all(Object.keys(fontIds).map(function (id) { return loadFont(id, assetUrl[id]); }))
    ];

    var bgSrc = layout.background_asset ? assetUrl[layout.background_asset] : null;
    var ovSrc = layout.overlay_asset ? assetUrl[layout.overlay_asset] : null;

    function paint(res) {
      var bg = scaled(res[0], bgSrc, pw, ph), overlay = scaled(res[1], ovSrc, pw, ph), photos = res[2];
      var ctx = canvas.getContext('2d');
      ctx.setTransform(scale * dpr, 0, 0, scale * dpr, 0, 0);
      ctx.clearRect(0, 0, W, H);

      ctx.fillStyle = layout.background_color || '#ffffff';
      ctx.fillRect(0, 0, W, H);
      if (bg) ctx.drawImage(bg, 0, 0, W, H);

      (layout.photos || []).forEach(function (slot) {
        ctx.save();
        roundRect(ctx, slot.x, slot.y, slot.w, slot.h, slot.radius);
        ctx.clip();
        var img = photos.length ? photos[(slot.shot - 1) % photos.length] : null;
        if (img) drawCover(ctx, img, slot.x, slot.y, slot.w, slot.h);
        else drawPlaceholder(ctx, slot);
        ctx.restore();
      });

      if (overlay) ctx.drawImage(overlay, 0, 0, W, H);

      (layout.show_texts === false ? [] : (layout.texts || [])).forEach(function (t) {
        var family = t.font_asset ? ('pbfont' + t.font_asset + ', ') : '';
        ctx.font = t.size + 'px ' + family + '-apple-system, "Helvetica Neue", Arial, sans-serif';
        ctx.fillStyle = t.color || '#222';
        ctx.textBaseline = 'top';
        ctx.textAlign = t.align || 'center';
        var x = t.align === 'left' ? t.x : (t.align === 'right' ? t.x + t.w : t.x + t.w / 2);
        var lines = fillText(t.text, opts).split('\n');
        lines.forEach(function (line, i) {
          ctx.fillText(line, x, t.y + i * t.size * 1.2, t.w);
        });
      });

      if (opts.cutLine && layout.format === '2x2x6') {
        ctx.save();
        ctx.setLineDash([12, 10]);
        ctx.strokeStyle = 'rgba(0,0,0,.35)';
        ctx.lineWidth = 3;
        ctx.beginPath();
        ctx.moveTo(W / 2, 0);
        ctx.lineTo(W / 2, H);
        ctx.stroke();
        ctx.restore();
      }
      return scale;
    }

    // Snelle weg: alles al geladen (zoals tijdens slepen in de editor) -> meteen tekenen
    var fontsReady = Object.keys(fontIds).every(function (id) { return fontCache['pbfont' + id] && fontCache['pbfont' + id].done; });
    var photoList = opts.photos || [];
    var allReady = (!bgSrc || bgSrc in ready) && (!ovSrc || ovSrc in ready) && fontsReady &&
      photoList.every(function (p) { return p in ready; });
    if (allReady) {
      return Promise.resolve(paint([bgSrc ? ready[bgSrc] : null, ovSrc ? ready[ovSrc] : null, photoList.map(function (p) { return ready[p]; })]));
    }
    return Promise.all(jobs).then(paint);
  }

  /* Standaardindeling fotovakken (gelijk aan default_slots() in PHP) */
  function defaultSlots(format, orientation, shots) {
    shots = Math.max(1, Math.min(6, shots));
    var slots = [], i;
    if (format === '2x6' || format === '2x2x6') {
      var margin = 40, top = 40, bottom = 220, gap = 24;
      var w = 600 - 2 * margin, avail = 1800 - top - bottom;
      var h = Math.floor((avail - (shots - 1) * gap) / shots);
      h = Math.min(h, Math.round(w * 0.75));
      if (shots > 1) gap = Math.min(60, Math.floor((avail - shots * h) / (shots - 1)));
      top += Math.floor((avail - (shots * h + (shots - 1) * gap)) / 2);
      for (i = 0; i < shots; i++) slots.push({ x: margin, y: top + i * (h + gap), w: w, h: h, shot: i + 1, radius: 0 });
      if (format === '2x2x6') {
        slots.slice().forEach(function (s) { slots.push({ x: s.x + 600, y: s.y, w: s.w, h: s.h, shot: s.shot, radius: s.radius }); });
      }
      return slots;
    }
    var W = orientation === 'landscape' ? 1800 : 1200, H = orientation === 'landscape' ? 1200 : 1800;
    var m = 50, bs = 200, g = 30;
    if (shots === 1) return [{ x: m, y: m, w: W - 2 * m, h: H - m - bs, shot: 1, radius: 0 }];
    var cols = 2, rows = Math.ceil(shots / cols);
    var sw = Math.floor((W - 2 * m - g) / cols), sh = Math.floor((H - m - bs - (rows - 1) * g) / rows);
    for (i = 0; i < shots; i++) {
      var c = i % cols, r = Math.floor(i / cols);
      slots.push({ x: m + c * (sw + g), y: m + r * (sh + g), w: sw, h: sh, shot: i + 1, radius: 0 });
    }
    return slots;
  }

  global.PBLayout = { render: render, defaultSlots: defaultSlots, formatDate: formatDate };
})(window);
