/*
 * Photobooth DSLR – het scherm voor gasten: start, aftellen, foto's, strip, resultaat (print + QR).
 * Zelfde instellingen als de iPad-app (komen van de website).
 */
(function () {
  'use strict';
  var $ = function (id) { return document.getElementById(id); };
  var S = null;            // toestand van het hoofdproces (instellingen + event)
  var busy = false;
  var shooting = false;    // aftellen/foto's maken (dan geen beheer openen)
  var webcamStream = null;
  var session = null;
  var liveOn = false;      // live-beeld loopt

  function ev() { return S && S.event && S.event.config; }
  function set() { return ev() && ev().settings; }
  function sleep(ms) { return new Promise(function (r) { setTimeout(r, ms); }); }
  function alwaysLive() { return !!(S && S.settings.camera.alwaysLive && ev()); }
  function show(id) {
    ['idle', 'choose-bg', 'shoot', 'busy', 'result', 'message'].forEach(function (s) { $(s).hidden = s !== id; });
    $('live').hidden = !(id === 'shoot' || (id === 'idle' && alwaysLive()));
    $('demo-badge').hidden = !(S && S.demo) || id === 'shoot' || id === 'busy';
    $('demo-menu-hint').hidden = !(S && S.demo) || id === 'shoot' || id === 'busy' || id === 'result';
    if (S) $('demo-mail').textContent = S.contactEmail || '';
  }
  /** Geluiden: van het event (website) als die daar ingesteld zijn, anders die van deze laptop */
  function soundSettings() {
    var es = set() && set().sounds;
    if (es && es.source === 'event') {
      var files = {};
      ['trigger', 'shot', 'result'].forEach(function (k) { var id = es[k + '_asset']; files[k] = (id && S.event.assetUrl[id]) || ''; });
      return { sounds: { volume: es.volume, trigger: es.trigger, shot: es.shot, result: es.result, files: files } };
    }
    return S.settings;
  }
  function sound(slot) { if (window.PBSound) window.PBSound.play(slot, soundSettings()); }
  function log(t) { window.pb.log('booth', t); }

  // ------------------------------------------------------------ event toepassen
  function applyEvent() {
    var e = ev();
    $('idle-noevent').hidden = !!e;
    $('idle-overlay').hidden = !e;
    $('idle').classList.toggle('live-mode', alwaysLive());
    if (!e) { $('idle-bg').style.background = '#111'; $('idle-video').hidden = true; return; }
    var s = e.settings, c = s.colors || {}, b = e.branding;
    var root = document.documentElement.style;
    root.setProperty('--btn', c.button || b.primary);
    root.setProperty('--btn-text', c.button_text || '#ffffff');
    root.setProperty('--hl', c.highlight || b.primary);
    root.setProperty('--text', c.text || '#ffffff');
    root.setProperty('--bg', c.background || '#000000');

    var st = s.start;
    var bgAsset = (e.assets || []).find(function (a) { return a.id === st.background_asset; });
    var url = bgAsset && S.event.assetUrl[bgAsset.id];
    var vid = $('idle-video');
    $('idle-bg').style.background = st.background_color || '#111';
    if (url && bgAsset.mime === 'video/mp4') {
      if (vid.getAttribute('src') !== url) { vid.src = url; }
      vid.hidden = false; vid.play().catch(function () {});
    } else {
      vid.hidden = true; vid.pause();
      if (url) $('idle-bg').style.background = (st.background_color || '#111') + ' url("' + url + '") center/cover no-repeat';
    }
    var showOverlay = st.show_overlay !== false;
    $('idle-overlay').hidden = !showOverlay;
    $('idle-title').textContent = st.title || '';
    $('idle-sub').textContent = st.subtitle || '';
    $('idle-btn').textContent = st.button_text || 'Start';
    $('idle-overlay').style.color = st.text_color || '#fff';
    flashIsOn = false; if (S.settings.led.enabled) window.PBLED.idle(s.led);
  }

  function enterIdle() {
    busy = false;
    window.pb.setBusy(false);
    session = null;
    show('idle');
    var vid = $('idle-video');
    if (alwaysLive()) {
      vid.pause();
      if (!liveOn) startLive().catch(function (e) { log('live-beeld: ' + e.message); });
    } else {
      if (liveOn) stopLive().catch(function () {});
      if (!vid.hidden) vid.play().catch(function () {});
    }
    flashIsOn = false; if (ev() && S.settings.led.enabled) window.PBLED.idle(set().led);
  }

  // ------------------------------------------------------------ camera
  async function startWebcam() {
    if (webcamStream && webcamStream.active) return webcamStream;
    var c = S.settings.camera;
    webcamStream = await navigator.mediaDevices.getUserMedia({
      audio: false,
      video: { deviceId: c.webcamId ? { exact: c.webcamId } : undefined, width: { ideal: c.webcamWidth || 1920 }, height: { ideal: c.webcamHeight || 1080 } }
    });
    return webcamStream;
  }

  function liveTransform() {
    var rot = S.settings.camera.rotate || 0;
    var mirror = set().camera && set().camera.mirror_preview;
    return 'rotate(' + rot + 'deg)' + (mirror ? ' scaleX(-1)' : '');
  }

  async function startLive() {
    liveOn = true;
    var c = S.settings.camera;
    var useWebcam = c.capture === 'webcam' || c.live === 'webcam';
    var v = $('live-video'), img = $('live-img');
    $('live-missing').hidden = true;
    v.style.transform = img.style.transform = $('live-key').style.transform = liveTransform();
    if (useWebcam) {
      try {
        v.srcObject = await startWebcam();
        v.hidden = false; img.hidden = true;
        await v.play();
      } catch (e) { log('webcam: ' + e.message); v.hidden = true; $('live-missing').hidden = false; }
    }
    if (!useWebcam) {
      // Live-beeld van de DSLR zelf (MJPEG-stream van digiCamControl / gPhoto2)
      var url = await window.pb.startLive();
      if (url) { img.src = url + '?t=' + Date.now(); img.hidden = false; v.hidden = true; }
      else { $('live-missing').hidden = false; }
    }
  }

  async function stopLive() {
    liveOn = false;
    stopLiveKey();
    $('live-img').removeAttribute('src');
    var c = S.settings.camera;
    if (c.capture !== 'webcam' && c.live !== 'webcam') await window.pb.stopLive();
  }

  /** Foto maken: webcam = beeld uit de video; DSLR = via digiCamControl / gPhoto2. Geeft een Image terug. */
  async function takePhoto(n) {
    var c = S.settings.camera;
    if (c.capture === 'webcam') {
      var v = $('live-video');
      if (!v.videoWidth) throw new Error('Geen webcambeeld');
      var cv = document.createElement('canvas');
      cv.width = v.videoWidth; cv.height = v.videoHeight;
      cv.getContext('2d').drawImage(v, 0, 0);
      var blob = await new Promise(function (r) { cv.toBlob(r, 'image/jpeg', 0.95); });
      return { img: await loadImage(URL.createObjectURL(blob)), original: null };
    }
    var res = await window.pb.capture(session.token, n);
    if (!res.ok) throw new Error(res.error || 'Camera gaf geen foto');
    return { img: await loadImage(res.url + '?t=' + Date.now()), original: res.path };
  }

  function loadImage(src) {
    return new Promise(function (resolve, reject) {
      var i = new Image();
      i.onload = function () { resolve(i); };
      i.onerror = function () { reject(new Error('Foto kon niet geladen worden')); };
      i.src = src;
    });
  }

  /** Draaien/spiegelen en verkleinen (max. 2400 px of origineel). */
  async function preparePhoto(img) {
    var rot = (S.settings.camera.rotate || 0) % 360;
    var mirror = set().camera && set().camera.mirror_photo;
    var w = img.naturalWidth, h = img.naturalHeight;
    var max = S.settings.uploadOriginals ? 99999 : 2400;
    var k = Math.min(1, max / Math.max(w, h));
    var sw = Math.round(w * k), sh = Math.round(h * k);
    var swap = rot === 90 || rot === 270;
    var cv = document.createElement('canvas');
    cv.width = swap ? sh : sw; cv.height = swap ? sw : sh;
    var ctx = cv.getContext('2d');
    ctx.translate(cv.width / 2, cv.height / 2);
    ctx.rotate(rot * Math.PI / 180);
    if (mirror) ctx.scale(-1, 1);
    ctx.imageSmoothingQuality = 'high';
    ctx.drawImage(img, -sw / 2, -sh / 2, sw, sh);
    if (session && session.bg) {
      // Greenscreen: groen vervangen door de gekozen achtergrond (sleutelkleur per sessie één keer meten)
      var res = window.PBChroma.composite(cv, session.bg, set().greenscreen, { key: session.photoKey });
      session.photoKey = res.key;
      cv = res.canvas;
    }
    if (session && session.filter) {
      // Gezichtsfilter: gezichten zoeken op een verkleinde kopie, filter op volle grootte tekenen
      try {
        var dk = Math.min(1, 1280 / Math.max(cv.width, cv.height));
        var small = document.createElement('canvas'); small.width = Math.round(cv.width * dk); small.height = Math.round(cv.height * dk);
        small.getContext('2d').drawImage(cv, 0, 0, small.width, small.height);
        var faces = await window.PBFaceFilters.detect(small, { inputSize: 512 });
        window.PBFaceFilters.draw(cv.getContext('2d'), faces, session.filter, 1 / dk);
        if (!faces.length) log('gezichtsfilter: geen gezicht gevonden op foto ' + session.photos.length);
      } catch (e) { log('gezichtsfilter mislukt: ' + e.message); }
    }
    var blob = await new Promise(function (r) { cv.toBlob(r, 'image/jpeg', 0.92); });
    return { blob: blob, url: URL.createObjectURL(blob) };
  }

  // ------------------------------------------------------------ greenscreen
  /** Achtergronden van het event (in uploadvolgorde), alleen als greenscreen aan staat */
  function gsBackgrounds() {
    var e = ev(), g = e && e.settings.greenscreen;
    if (!g || !g.enabled) return [];
    return (e.assets || []).filter(function (a) { return a.kind === 'greenscreen' && S.event.assetUrl[a.id]; })
      .sort(function (a, b) { return a.id - b.id; })
      .map(function (a) { return S.event.assetUrl[a.id]; });
  }

  /** Gezichtsfilters die gasten mogen kiezen (ids), leeg als het uit staat */
  var FACEFILTERS_LIVE = false;   // gezichtsfilters tijdelijk uit (worden verbeterd)
  function ffChoices() {
    var f = set() && set().facefilters;
    if (!FACEFILTERS_LIVE || !f || !f.enabled || !window.PBFaceFilters) return [];
    var all = window.PBFaceFilters.list().map(function (d) { return d.id; });
    var allowed = f.filters && f.filters.length ? f.filters : all;
    return allowed.filter(function (id) { return all.indexOf(id) >= 0; });
  }

  var chooser = null;
  /**
   * Keuzescherm (achtergrond of filter): tikken kiest meteen; de knop kiest de oplichtende
   * (de opties lichten om de beurt op). Geeft de index terug, of null na 45 s zonder keuze.
   */
  function choose(title, items, square) {
    return new Promise(function (resolve) {
      var grid = $('choose-bg-grid');
      grid.innerHTML = '';
      grid.classList.toggle('square', !!square);
      grid.style.setProperty('--cols', items.length <= 4 ? items.length : items.length <= 6 ? 3 : items.length <= 8 ? 4 : 5);
      $('choose-bg-title').textContent = title;
      var els = items.map(function (it, i) {
        var b = document.createElement('button');
        b.type = 'button'; b.className = 'bg-opt';
        // Opgebouwd met DOM-elementen: tekst van de server komt nooit als HTML in de pagina
        var im = document.createElement('img'); im.alt = ''; im.src = it.img; b.appendChild(im);
        var lb = document.createElement(it.label ? 'em' : 'span'); lb.textContent = it.label ? it.label : String(i + 1); b.appendChild(lb);
        b.addEventListener('click', function (e) { e.stopPropagation(); done(i); });
        grid.appendChild(b);
        return b;
      });
      var idx = 0;
      function mark() { els.forEach(function (b, i) { b.classList.toggle('on', i === idx); }); }
      mark();
      var cycle = setInterval(function () { idx = (idx + 1) % els.length; mark(); }, 1800);
      var timeout = setTimeout(function () { finish(null); }, 45000);
      function finish(val) { clearInterval(cycle); clearTimeout(timeout); chooser = null; resolve(val); }
      function done(i) {
        clearInterval(cycle);
        idx = i; mark();
        els[i].classList.add('picked');
        setTimeout(function () { finish(i); }, 350);
      }
      chooser = { pick: function () { done(idx); } };
      show('choose-bg');
    });
  }
  async function chooseBackground(urls) {
    var i = await choose(set().greenscreen.title || 'Kies je achtergrond', urls.map(function (u) { return { img: u }; }));
    if (i === null) return null;
    try { return await loadImage(urls[i]); } catch (e) { return null; }
  }
  /** Geeft het filter-id terug, '' voor "geen filter", of null (niets gekozen) */
  async function chooseFilter(ids) {
    var f = set().facefilters, items = [];
    if (f.allow_none !== false) items.push({ id: '', img: 'facefilters/thumb_geen.png', label: 'Geen filter' });
    ids.forEach(function (id) { items.push({ id: id, img: 'facefilters/thumb_' + id + '.png', label: window.PBFaceFilters.get(id).name }); });
    var i = await choose(f.title || 'Kies je filter', items, true);
    return i === null ? null : items[i].id;
  }

  // Live-beeld met effecten: greenscreen en/of gezichtsfilter (verkleind, ± 15 beelden per seconde)
  var liveKeyRun = 0;
  function startLiveKey() {
    var run = ++liveKeyRun, key = null, tmp = document.createElement('canvas'), canvas = $('live-key'), lastT = 0;
    var gs = set().greenscreen, faces = [], detecting = false, lastDetect = 0;
    canvas.hidden = false;
    function frame(t) {
      if (run !== liveKeyRun || !session || !(session.bg || session.filter)) return;
      requestAnimationFrame(frame);
      if (t - lastT < 60) return;
      lastT = t;
      var v = $('live-video'), img = $('live-img');
      var src = !v.hidden && v.videoWidth ? v : (!img.hidden && img.naturalWidth ? img : null);
      if (!src) return;
      var sw = src.videoWidth || src.naturalWidth, sh = src.videoHeight || src.naturalHeight;
      var k = Math.min(1, 960 / Math.max(sw, sh)), w = Math.round(sw * k), h = Math.round(sh * k);
      try {
        if (session.bg) {
          key = window.PBChroma.composite(src, session.bg, gs, { width: w, height: h, key: key, target: canvas, _tmp: tmp }).key;
        } else {
          if (canvas.width !== w || canvas.height !== h) { canvas.width = w; canvas.height = h; }
          canvas.getContext('2d').drawImage(src, 0, 0, w, h);
        }
        if (session.filter) {
          // Gezichten zoeken op de achtergrond (± 8× per seconde); tekenen elk beeld met de laatste plek
          if (!detecting && t - lastDetect > 120) {
            detecting = true; lastDetect = t;
            var snap = document.createElement('canvas'); snap.width = w; snap.height = h;
            snap.getContext('2d').drawImage(canvas, 0, 0);
            window.PBFaceFilters.detect(snap, { inputSize: 416 }).then(function (f) {
              faces = f.length ? window.PBFaceFilters.smooth(faces, f, 0.6) : (faces.length ? faces : []);
              if (!f.length) faces = [];
            }).catch(function () {}).then(function () { detecting = false; });
          }
          window.PBFaceFilters.draw(canvas.getContext('2d'), faces, session.filter, 1);
        }
        v.style.visibility = img.style.visibility = 'hidden';
      } catch (e) {
        // Beeld niet uit te lezen (bijv. geen toestemming): gewoon het normale live-beeld laten zien
        log('live-effect: ' + e.message);
        stopLiveKey();
      }
    }
    requestAnimationFrame(frame);
  }
  function stopLiveKey() {
    liveKeyRun++;
    $('live-key').hidden = true;
    $('live-video').style.visibility = $('live-img').style.visibility = '';
  }

  // ------------------------------------------------------------ aftellen
  var flashIsOn = false;   // ring staat al vol aan (vooraf of tijdens het aftellen)
  function useLedFlash() { return S.settings.flash === 'led' && S.settings.led.enabled; }

  async function countdown(n, total) {
    var cap = set().capture, led = set().led;
    var secs = Math.max(1, (n > 1 && cap.countdown_next > 0 ? cap.countdown_next : cap.countdown) || 3);
    $('count-shot').textContent = total > 1 ? 'Foto ' + n + ' van ' + total : '';
    var alwaysOn = !!led.flash_during_countdown;
    if (S.settings.led.enabled) {
      if (alwaysOn && useLedFlash()) { window.PBLED.flash(led); flashIsOn = true; }
      else if (!flashIsOn) window.PBLED.countdown(led);
    }
    // Flits 'flits vooraf' ms vóór het einde van het aftellen aanzetten (Bluetooth + opwarmen van de ring)
    var lead = Math.min(secs * 1000, Math.max(0, led.flash_lead_ms == null ? 700 : led.flash_lead_ms));
    var flashTimer = null;
    if (useLedFlash() && !flashIsOn && lead > 0) {
      flashTimer = setTimeout(function () { window.PBLED.flash(led); flashIsOn = true; }, secs * 1000 - lead);
    }
    for (var i = secs; i >= 1; i--) {
      $('count-num').textContent = i;
      $('count-ring').hidden = false;
      await sleep(1000);
    }
    if (flashTimer && !flashIsOn) { clearTimeout(flashTimer); }
    $('count-num').textContent = '';
    $('count-ring').hidden = true;
  }

  async function flashAndCapture(n) {
    var useLed = useLedFlash();
    var led = set().led;
    if (useLed && !flashIsOn) { window.PBLED.flash(led); flashIsOn = true; await sleep(120); }
    sound('shot');
    $('flash').classList.add('on');
    var t0 = performance.now();
    try {
      return await takePhoto(n);
    } finally {
      // LED na de foto nog flash_hold_ms aan, en tot de camera klaar is
      var rest = (led.flash_hold_ms || 600) - (performance.now() - t0);
      if (useLed && rest > 0) await sleep(rest);
      $('flash').classList.remove('on');
      if (useLed && !led.flash_during_countdown) { window.PBLED.countdown(led); flashIsOn = false; }
    }
  }

  // ------------------------------------------------------------ sessie
  async function startSession() {
    if (busy || !ev() || !$('admin').hidden) return;
    busy = true;
    shooting = true;
    window.pb.setBusy(true);
    sound('trigger');
    var e = ev();
    var total = Math.max(1, e.shots || 1);
    session = { token: await window.pb.newToken(), takenAt: new Date().toISOString(), photos: [], originals: [], printed: 0 };
    log('sessie gestart, ' + total + ' foto(s)');
    try {
      // LED-ring na deze tik verbinden als dat nog niet gebeurd is
      if (S.settings.led.enabled && !window.PBLED.ready() && S.settings.led.deviceId) {
        window.PBLED.connect().catch(function (err) { log('LED: ' + err.message); });
      }
      var bgs = gsBackgrounds();
      if (bgs.length) {
        var pick = await chooseBackground(bgs);
        if (!pick) { busy = false; shooting = false; window.pb.setBusy(false); session = null; enterIdle(); return; }
        session.bg = pick;
        log('greenscreen-achtergrond gekozen');
      }
      var ffs = ffChoices();
      if (ffs.length) {
        window.PBFaceFilters.loadModels().catch(function () {});   // alvast laden terwijl er gekozen wordt
        var fsel = await chooseFilter(ffs);
        if (fsel === null) { busy = false; shooting = false; window.pb.setBusy(false); session = null; enterIdle(); return; }
        session.filter = fsel || null;
        log('gezichtsfilter: ' + (fsel || 'geen'));
      }
      show('shoot');
      $('shot-preview').hidden = true;
      if (!liveOn) await startLive();
      if (session.bg || session.filter) startLiveKey();
      for (var n = 1; n <= total; n++) {
        await countdown(n, total);
        var shot = await flashAndCapture(n);
        var prep = await preparePhoto(shot.img);
        session.photos.push(prep);
        if (shot.original) session.originals.push(shot.original);
        // Geen tussenresultaat: meteen door naar het aftellen van de volgende foto
        if (n < total) await sleep(300);
      }
      stopLiveKey();
      if (!alwaysLive()) await stopLive();
      shooting = false;
      show('busy');
      $('busy-text').textContent = 'Je foto wordt gemaakt…';
      await compose();
      showResult();
    } catch (err) {
      shooting = false;
      stopLiveKey();
      log('MISLUKT: ' + err.message);
      if (!alwaysLive()) await stopLive().catch(function () {});
      $('message-text').textContent = 'Oeps, de camera deed het even niet. Probeer het nog eens!';
      show('message');
      await sleep(3500);
      enterIdle();
    }
  }

  async function compose() {
    var e = ev();
    var layout = e.layout;
    var cv = document.createElement('canvas');
    await window.PBLayout.render(cv, layout, {
      assetUrl: S.event.assetUrl, photos: session.photos.map(function (p) { return p.url; }),
      eventName: e.name, eventDate: e.event_date, scale: 1, pixelRatio: 1
    });
    var design = await new Promise(function (r) { cv.toBlob(r, 'image/jpeg', 0.93); });
    session.designUrl = URL.createObjectURL(design);
    session.design = design;
    // Printvel: 2x6 = twee strips naast elkaar op 4x6
    var sheet = design;
    if (layout.format === '2x6') {
      var sc = document.createElement('canvas');
      sc.width = 1200; sc.height = 1800;
      var x = sc.getContext('2d');
      x.fillStyle = '#fff'; x.fillRect(0, 0, 1200, 1800);
      x.drawImage(cv, 0, 0, 600, 1800); x.drawImage(cv, 600, 0, 600, 1800);
      sheet = await new Promise(function (r) { sc.toBlob(r, 'image/jpeg', 0.93); });
    }
    session.sheet = new Uint8Array(await sheet.arrayBuffer());
    // Opslaan + uploaden (op de achtergrond)
    var photos = [];
    for (var i = 0; i < session.photos.length; i++) photos.push(new Uint8Array(await session.photos[i].blob.arrayBuffer()));
    await window.pb.saveSession({
      token: session.token, takenAt: session.takenAt, printCount: 0,
      strip: new Uint8Array(await design.arrayBuffer()), photos: photos, originals: session.originals
    });
  }

  // ------------------------------------------------------------ resultaat
  var presenceTimer = null, presenceTick = null, copies = 1;

  function printsLeft() {
    var e = ev(), p = e.settings.print;
    if (!p.max_prints_event) return 99;
    var used = (S.settings.printCounts || {})[e.id] || 0;
    return Math.max(0, p.max_prints_event - used);
  }

  function showResult() {
    var e = ev(), p = e.settings.print;
    $('res-img').src = session.designUrl;
    $('res-qr').hidden = true;
    $('res-status').textContent = '';
    var shareOn = e.settings.share.qr_enabled && e.share_url_template;
    $('btn-qr').hidden = !shareOn;
    var canPrint = p.enabled && printsLeft() > 0;
    $('btn-print').hidden = !canPrint;
    $('btn-print').disabled = false;
    var maxC = Math.min(p.max_copies || 1, printsLeft());
    copies = Math.max(1, Math.min(p.copies || 1, maxC));
    var cp = $('res-copies');
    cp.innerHTML = '';
    cp.hidden = !(canPrint && p.guest_choose_copies && maxC > 1);
    if (!cp.hidden) {
      cp.appendChild(document.createTextNode('Aantal: '));
      for (var i = 1; i <= maxC; i++) (function (n) {
        var b = document.createElement('button');
        b.textContent = n; b.className = n === copies ? 'on' : '';
        b.onclick = function () { copies = n; [].forEach.call(cp.querySelectorAll('button'), function (x) { x.className = x === b ? 'on' : ''; }); };
        cp.appendChild(b);
      })(i);
    }
    show('result');
    sound('result');
    if (shareOn && !canPrint) toggleQR(true);
    flashIsOn = false; if (S.settings.led.enabled) window.PBLED.idle(e.settings.led);
    armPresence();
  }

  async function doPrint() {
    var e = ev();
    var btn = $('btn-print');
    btn.disabled = true;
    $('res-status').textContent = 'Wordt geprint…';
    var lay = e.layout;
    var tok = session.token;
    // Lukt het na een paar tellen nog niet: printknop weer vrijgeven
    var release = setTimeout(function () {
      if (!session || session.token !== tok) return;
      btn.disabled = false;
      $('res-status').textContent = 'Printen duurt lang. Probeer het nog eens of scan de QR-code.';
    }, 10000);
    var res = await window.pb.print({
      jpeg: session.sheet, profile: lay.format === '4x6' ? '4x6' : 'strip', copies: copies,
      landscape: lay.format === '4x6' && lay.orientation === 'landscape', jobName: e.name + ' ' + session.token.slice(0, 6)
    });
    clearTimeout(release);
    if (!session || session.token !== tok) return;   // sessie is intussen afgesloten
    if (res.ok) {
      session.printed += copies;
      var counts = Object.assign({}, S.settings.printCounts || {});
      counts[e.id] = (counts[e.id] || 0) + copies;
      S.settings = await window.pb.setSettings({ printCounts: counts });
      window.pb.setPrints(session.token, session.printed);
      $('res-status').textContent = copies === 1 ? 'Je foto komt uit de printer' : 'Je ' + copies + ' prints komen uit de printer';
      if (printsLeft() <= 0) btn.hidden = true;
      armPresence();   // na het printen opnieuw de volle tijd laten staan
      setTimeout(function () { btn.disabled = false; }, 4000);
    } else {
      $('res-status').textContent = 'Printen lukt nu even niet. Je foto is wel bewaard; scan de QR-code.';
      btn.disabled = false;
    }
  }

  function toggleQR(force) {
    var box = $('res-qr');
    var on = typeof force === 'boolean' ? force : box.hidden;
    box.hidden = !on;
    if (on) drawQR();
  }

  function drawQR() {
    var e = ev();
    var url = e.share_url_template.replace('{token}', session.token);
    var q = qrcode(0, 'H'); q.addData(url); q.make();
    var cv = $('qr-canvas'), ctx = cv.getContext('2d'), n = q.getModuleCount();
    var px = Math.floor(cv.width / (n + 4)), off = Math.floor((cv.width - px * n) / 2);
    ctx.fillStyle = '#fff'; ctx.fillRect(0, 0, cv.width, cv.height); ctx.fillStyle = '#000';
    for (var r = 0; r < n; r++) for (var c = 0; c < n; c++) if (q.isDark(r, c)) ctx.fillRect(off + c * px, off + r * px, px, px);
    var logoId = e.layout.qr_logo_asset || e.branding.qr_logo_asset;
    var logoUrl = logoId && S.event.assetUrl[logoId];
    if (!logoUrl) return;
    var size = Math.min(30, Math.max(14, e.layout.qr_logo_size || 22)) / 100;
    loadImage(logoUrl).then(function (img) {
      var side = px * n, b = Math.round(side * size), bx = off + (side - b) / 2, by = off + (side - b) / 2;
      ctx.fillStyle = '#fff';
      ctx.beginPath(); var rr = b * 0.18;
      ctx.moveTo(bx + rr, by); ctx.arcTo(bx + b, by, bx + b, by + b, rr); ctx.arcTo(bx + b, by + b, bx, by + b, rr);
      ctx.arcTo(bx, by + b, bx, by, rr); ctx.arcTo(bx, by, bx + b, by, rr); ctx.fill();
      var iw = b * 0.8, f = Math.min(iw / img.naturalWidth, iw / img.naturalHeight), w = img.naturalWidth * f, h = img.naturalHeight * f;
      ctx.drawImage(img, bx + b / 2 - w / 2, by + b / 2 - h / 2, w, h);
    }).catch(function () {});
  }

  // "Ben je er nog?": na X s zonder aanraken een vraag met aftellen; aanraken stelt het uit (alleen vóór de vraag)
  function armPresence() {
    clearTimeout(presenceTimer); clearInterval(presenceTick);
    $('presence').hidden = true;
    var r = ev().settings.result || {};
    presenceTimer = setTimeout(r.ask === false ? finish : askPresence, (r.idle_seconds || 10) * 1000);
  }
  function askPresence() {
    var r = ev().settings.result || {};
    var left = r.confirm_seconds || 10;
    $('presence-count').textContent = left;
    $('presence').hidden = false;
    presenceTick = setInterval(function () {
      left--;
      $('presence-count').textContent = left;
      if (left <= 0) finish();
    }, 1000);
  }
  function finish() {
    clearTimeout(presenceTimer); clearInterval(presenceTick);
    $('presence').hidden = true;
    enterIdle();
  }

  // ------------------------------------------------------------ bediening
  $('idle').addEventListener('click', startSession);
  $('noevent-quit').addEventListener('click', function (e) {
    e.stopPropagation();
    var b = e.currentTarget;
    if (b.dataset.armed) { window.pb.quit(); return; }
    b.dataset.armed = '1'; b.textContent = 'Zeker? Klik nogmaals';
    setTimeout(function () { delete b.dataset.armed; b.textContent = '⏻ App afsluiten'; }, 3000);
  });
  $('btn-print').addEventListener('click', doPrint);
  $('btn-qr').addEventListener('click', function () { toggleQR(); });
  $('btn-done').addEventListener('click', finish);
  $('btn-delete').addEventListener('click', function () {
    if (!session) return;
    if (!window.confirm('Foto verwijderen?\n\nJe foto wordt dan niet online bewaard en de QR-code werkt niet meer. Een print die je al hebt, blijft gewoon van jou.')) return;
    window.pb.deleteSession(session.token, session.takenAt);
    finish();
  });
  $('presence-yes').addEventListener('click', function (e) { e.stopPropagation(); armPresence(); });
  $('presence-no').addEventListener('click', function (e) { e.stopPropagation(); finish(); });
  $('result').addEventListener('pointerdown', function () { if ($('presence').hidden) armPresence(); });
  document.addEventListener('keydown', function (e) {
    // Startknop: de gekoppelde toets (USB-knop/buzzer), of standaard Spatie/Enter
    if (e.repeat || !$('admin').hidden) return;
    var t = (S && S.settings.trigger) || {};
    var hit = t.code ? (e.code === t.code || (!!t.key && e.key === t.key)) : (e.key === ' ' || e.key === 'Enter');
    if (!hit) return;
    e.preventDefault();
    if (chooser && !$('choose-bg').hidden) { chooser.pick(); return; }
    if (!$('idle').hidden) startSession();
  });

  window.pb.on('event:changed', function (s) {
    S = s;
    $('demo-badge').hidden = !S.demo || !$('shoot').hidden || !$('busy').hidden;
    $('demo-menu-hint').hidden = !S.demo || !$('shoot').hidden || !$('busy').hidden || !$('result').hidden;
    $('demo-mail').textContent = S.contactEmail || '';
    if (!busy) { applyEvent(); if (!$('idle').hidden) enterIdle(); }
  });
  window.pb.on('print:late-error', function (msg) { log('print later geweigerd: ' + msg); });

  // Voor het beheer
  window.Booth = {
    reload: async function () { S = await window.pb.state(); applyEvent(); if (!busy) enterIdle(); },
    state: function () { return S; },
    stopWebcam: function () { liveOn = false; if (webcamStream) { webcamStream.getTracks().forEach(function (t) { t.stop(); }); webcamStream = null; } },
    pauseLive: function () { if (liveOn) stopLive().catch(function () {}); $('live').hidden = true; },
    isBusy: function () { return shooting; }
  };

  (async function init() {
    if (window.PBFaceFilters) window.PBFaceFilters.load('facefilters/').catch(function (e) { log('gezichtsfilters laden: ' + e.message); });
    S = await window.pb.state();
    window.PBLED.type = S.settings.led.type || 'sp107e';
    applyEvent();
    enterIdle();
  })();
})();
