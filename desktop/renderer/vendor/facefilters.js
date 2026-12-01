/*
 * Gezichtsfilters: oortjes, hoedjes, neusjes… op het gezicht zetten.
 * Gezichten zoeken met face-api (offline, modellen in de map facefilters/model).
 * Plaatsing (zelfde regels als de iPad-app, FaceFilters.swift):
 *   E = afstand tussen de ogen; omhoog = loodrecht op de lijn tussen de ogen
 *   ankers: eyes (midden ogen), nose (neuspunt), mouth (midden mond),
 *           forehead (ogen + 1,1 E omhoog), head (ogen + 1,9 E omhoog)
 *   onderdeel: breedte = width × E, draaipunt (pivot) op het anker, verschoven met up × E, gedraaid met het hoofd
 */
(function (root) {
  'use strict';
  var base = '', defs = null, images = {}, ready = null, modelsReady = null;

  function loadImage(src) {
    return new Promise(function (ok) { var i = new Image(); i.onload = function () { ok(i); }; i.onerror = function () { ok(null); }; i.src = src; });
  }

  /** Filters en plaatjes laden; base = map met facefilters.json en de png's */
  function load(dir) {
    if (ready) return ready;
    base = dir.replace(/\/?$/, '/');
    ready = fetch(base + 'facefilters.json').then(function (r) { return r.json(); }).then(function (list) {
      defs = {};
      var jobs = [];
      list.forEach(function (f) {
        defs[f.id] = f;
        f.parts.forEach(function (p) {
          if (!images[p.img]) jobs.push(loadImage(base + p.img).then(function (im) { images[p.img] = im; }));
        });
      });
      return Promise.all(jobs).then(function () { return list; });
    });
    return ready;
  }

  /** face-api modellen (één keer) */
  function loadModels() {
    if (modelsReady) return modelsReady;
    var fa = root.faceapi;
    if (!fa) return Promise.reject(new Error('face-api ontbreekt'));
    // Rekenmotor: grafische kaart (WebGL), anders de processor. (wasm-bestanden leveren we niet mee.)
    var tf = fa.tf;
    var backend = tf && tf.setBackend ? tf.setBackend('webgl').then(function (ok) { return ok ? ok : tf.setBackend('cpu'); }, function () { return tf.setBackend('cpu'); }).then(function () { return tf.ready(); })
      : Promise.resolve();
    modelsReady = backend.then(function () {
      return Promise.all([
        fa.nets.tinyFaceDetector.loadFromUri(base + 'model'),
        fa.nets.faceLandmark68Net.loadFromUri(base + 'model')
      ]);
    });
    modelsReady.catch(function () { modelsReady = null; });   // later opnieuw proberen
    return modelsReady;
  }

  function avg(pts) {
    var x = 0, y = 0; pts.forEach(function (p) { x += p.x; y += p.y; });
    return { x: x / pts.length, y: y / pts.length };
  }

  /** 68 herkenningspunten → ankers */
  function anchorsFrom68(pts) {
    var eL = avg(pts.slice(36, 42)), eR = avg(pts.slice(42, 48));
    var E = Math.hypot(eR.x - eL.x, eR.y - eL.y);
    var a = Math.atan2(eR.y - eL.y, eR.x - eL.x);
    var up = { x: Math.sin(a), y: -Math.cos(a) };
    var M = { x: (eL.x + eR.x) / 2, y: (eL.y + eR.y) / 2 };
    var mouth = avg([pts[62], pts[66]]);
    return {
      E: E, angle: a, up: up,
      eyes: M, nose: { x: pts[30].x, y: pts[30].y }, mouth: mouth,
      forehead: { x: M.x + up.x * E * 1.1, y: M.y + up.y * E * 1.1 },
      head: { x: M.x + up.x * E * 1.9, y: M.y + up.y * E * 1.9 }
    };
  }

  /** Gezichten zoeken in een afbeelding/canvas/video. Geeft een lijst ankers terug (in pixels van de bron). */
  function detect(input, opts) {
    opts = opts || {};
    return loadModels().then(function () {
      var fa = root.faceapi;
      var o = new fa.TinyFaceDetectorOptions({ inputSize: opts.inputSize || 416, scoreThreshold: opts.threshold || 0.4 });
      return fa.detectAllFaces(input, o).withFaceLandmarks();
    }).then(function (res) {
      return res.map(function (r) { return anchorsFrom68(r.landmarks.positions); });
    });
  }

  /** Filter tekenen op een canvas-context; faces = ankers (in dezelfde pixels als de context), scale = omrekening bron → canvas */
  function draw(ctx, faces, filterId, scale) {
    var f = defs && defs[filterId];
    if (!f || !faces) return;
    scale = scale || 1;
    faces.forEach(function (fc) {
      f.parts.forEach(function (p) {
        var im = images[p.img];
        var at = fc[p.anchor];
        if (!im || !at) return;
        var E = fc.E * scale;
        var w = p.width * E, h = w * im.height / im.width;
        var x = at.x * scale + fc.up.x * (p.up || 0) * E, y = at.y * scale + fc.up.y * (p.up || 0) * E;
        ctx.save();
        ctx.translate(x, y);
        ctx.rotate(fc.angle);
        ctx.drawImage(im, -p.pivot[0] * w, -p.pivot[1] * h, w, h);
        ctx.restore();
      });
    });
  }

  /** Vloeiend meebewegen in het live-beeld (zonder zenuwachtig trillen) */
  function smooth(prev, next, k) {
    if (!prev || !next || prev.length !== next.length) return next;
    return next.map(function (n, i) {
      var p = prev[i], o = {};
      Object.keys(n).forEach(function (key) {
        var a = p[key], b = n[key];
        if (typeof b === 'number') o[key] = a + (b - a) * k;
        else if (b && typeof b === 'object') o[key] = { x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k };
      });
      return o;
    });
  }

  root.PBFaceFilters = {
    load: load, loadModels: loadModels, detect: detect, draw: draw, smooth: smooth,
    list: function () { return defs ? Object.keys(defs).map(function (k) { return defs[k]; }) : []; },
    get: function (id) { return defs && defs[id]; }
  };
})(typeof window !== 'undefined' ? window : this);
