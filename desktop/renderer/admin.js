/*
 * Beheer van de DSLR-booth: verborgen hoek (1,5 s vasthouden of 5× tikken) + pincode.
 * Tabbladen: Verbinding, Event, Camera, Printer, LED en flits, Overig.
 */
(function () {
  'use strict';
  var $ = function (id) { return document.getElementById(id); };
  var root = $('admin');
  var S = null, tab = 'event', previewStream = null;

  function esc(t) { return String(t == null ? '' : t).replace(/[&<>"]/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]; }); }
  function save(patch) { return window.pb.setSettings(patch).then(function (s) { S.settings = s; return s; }); }

  // ------------------------------------------------------------ verborgen hoeken
  ['hot-left', 'hot-right'].forEach(function (id) {
    var el = $(id), timer = null, taps = [];
    el.addEventListener('pointerdown', function (e) {
      e.stopPropagation();
      clearTimeout(timer);
      timer = setTimeout(openPin, 1500);
    });
    el.addEventListener('pointerup', function (e) {
      e.stopPropagation();
      clearTimeout(timer);
      var now = Date.now();
      taps = taps.filter(function (t) { return now - t < 2500; }).concat(now);
      if (taps.length >= 5) { taps = []; openPin(); }
    });
    el.addEventListener('click', function (e) { e.stopPropagation(); });
  });

  // ------------------------------------------------------------ pincode
  async function openPin() {
    if (window.Booth.isBusy() || !root.hidden) return;
    S = await window.pb.state();
    var entered = '';
    window.Booth.pauseLive();
    root.hidden = false;
    var pin = S.demo ? '0000' : (S.settings.adminPin || '1234');   // demostand: vaste pincode (staat in de hint)
    root.innerHTML = '<div class="pin"><h1>Beheer</h1>' + (S.demo ? '<p class="demo-pin">Demo: pincode 0000</p>' : '') + '<div class="dots" id="pin-dots"></div><p class="err" id="pin-err"></p>' +
      '<div class="pad">' + [1, 2, 3, 4, 5, 6, 7, 8, 9, '×', 0, '⌫'].map(function (k) { return '<button data-k="' + k + '">' + k + '</button>'; }).join('') + '</div></div>';
    root.querySelectorAll('.pad button').forEach(function (b) {
      b.onclick = function () {
        var k = b.getAttribute('data-k');
        if (k === '×') return close();
        if (k === '⌫') entered = entered.slice(0, -1); else entered += k;
        $('pin-dots').textContent = '•'.repeat(entered.length);
        if (entered.length >= pin.length) {
          if (entered === pin) render();
          else { entered = ''; $('pin-dots').textContent = ''; $('pin-err').textContent = 'Verkeerde pincode'; }
        }
      };
    });
  }

  function close() {
    stopPreview();
    root.hidden = true;
    root.innerHTML = '';
    window.Booth.reload();
  }

  // Afsluiten: 2× klikken (voorkomt per ongeluk afsluiten tijdens een event)
  function armQuit(btn) {
    var label = btn.textContent, timer = null;
    btn.onclick = function () {
      if (btn.classList.contains('armed')) { btn.textContent = 'Afsluiten…'; window.pb.quit(); return; }
      btn.classList.add('armed');
      btn.textContent = 'Zeker? Klik nogmaals';
      clearTimeout(timer);
      timer = setTimeout(function () { btn.classList.remove('armed'); btn.textContent = label; }, 3000);
    };
  }

  // ------------------------------------------------------------ opbouw
  var TABS = [['verbinding', 'Code'], ['event', 'Event'], ['camera', 'Camera'], ['printer', 'Printer'], ['led', 'LED en flits'], ['knop', 'Knop en geluid'], ['overig', 'Overig']];

  async function render() {
    S = await window.pb.state();
    stopPreview();
    var e = S.event && S.event.config;
    root.innerHTML = '<div class="wrap"><header><div><h1>Beheer</h1><div class="hint">' +
      (e ? 'Event: <strong>' + esc(e.name) + '</strong>' + (e.booth_type === 'ipad' ? ' <span class="err">(dit is een iPad-event)</span>' : '') : 'Nog geen event gekozen') +
      ' · versie ' + esc(S.version) + '</div></div><div class="head-btns"><button class="btn danger" id="adm-quit">⏻ Afsluiten</button><button class="btn" id="adm-close">Naar photobooth</button></div></header>' +
      '<div class="tabs">' + TABS.map(function (t) { return '<button data-tab="' + t[0] + '" class="' + (t[0] === tab ? 'on' : '') + '">' + t[1] + '</button>'; }).join('') + '</div>' +
      '<div id="adm-body"></div></div>';
    $('adm-close').onclick = close;
    armQuit($('adm-quit'));
    root.querySelectorAll('.tabs button').forEach(function (b) { b.onclick = function () { tab = b.getAttribute('data-tab'); render(); }; });
    ({ verbinding: tabConnection, event: tabEvent, camera: tabCamera, printer: tabPrinter, led: tabLed, knop: tabButton, overig: tabOther })[tab]($('adm-body'));
  }

  // ------------------------------------------------------------ Verbinding
  function tabConnection(body) {
    var status = S.demo
      ? '<p><span class="badge-demo">DEMO</span> Printen, delen en uploaden staan uit.' + (S.codeMessage ? '<br><span class="err">' + esc(S.codeMessage) + '</span>' : '') + '</p>'
      : '<p><span class="ok">● Actief</span></p>';
    body.innerHTML = '<div class="card"><h2>Photobooth-code</h2>' + status +
      '<label>Code</label><input type="text" id="c-key" value="' + esc(S.settings.deviceKey) + '" placeholder="XXXX-XXXX-XXXX-XXXX-XXXX" style="font-family:monospace;font-size:20px;letter-spacing:.05em;text-transform:uppercase" autocomplete="off" spellcheck="false">' +
      '<div class="row"><button class="btn" id="c-save">Code opslaan en controleren</button><span id="c-res"></span></div>' +
      '<p class="hint">Elke photobooth heeft een eigen code; maak hem aan op de website bij Apparaten. Een code werkt op één apparaat tegelijk. ' +
      'Nog geen account of code? Mail naar <strong>' + esc(S.contactEmail || '') + '</strong>.</p>' +
      (S.settings.deviceKey ? '<button class="btn danger" id="c-remove">Code verwijderen van deze computer</button><p class="hint">Doe dit voordat je de code op een ander apparaat gebruikt. Deze computer gaat dan naar de demostand.</p>' : '') +
      '</div>' + (S.demo ? demoOwnCard() : '') + '<div class="card"><details><summary>Geavanceerd: adres van de website</summary>' +
      '<input type="text" id="c-url" value="' + esc(S.settings.serverURL) + '" style="margin-top:8px"></details></div>';
    $('c-save').onclick = async function () {
      var raw = $('c-key').value.trim();
      await save({ serverURL: $('c-url').value.trim(), deviceKey: raw.indexOf('-') >= 0 ? raw.toUpperCase() : raw });
      $('c-res').textContent = 'Controleren…';
      var r = await window.pb.ping();
      S = await window.pb.state();
      $('c-res').innerHTML = r.ok ? '<span class="ok">Actief als "' + esc(r.name || '') + '" ✓ Kies nu een event.</span>' : '<span class="err">' + esc(r.error) + '</span>';
    };
    if (S.demo) bindDemoOwn(body);
    if ($('c-remove')) $('c-remove').onclick = async function () {
      if (!confirm('Code verwijderen van deze computer? Hij wordt vrijgegeven voor een ander apparaat.')) return;
      S = await window.pb.removeCode();
      tabConnection(body);
    };
  }

  // Testers zonder code: eigen startscherm en printje, alleen op deze computer
  function demoOwnCard() {
    var o = S.demoOwn || {};
    return '<div class="card"><h2>Zelf testen met je eigen ontwerp</h2>' +
      '<p class="hint">Kies je eigen startscherm en printje om de photobooth in de demostand echt uit te proberen. Ze blijven alleen op deze computer.</p>' +
      '<label>Startscherm (JPG, PNG of MP4)</label><div class="row"><input type="file" id="d-start" accept="image/jpeg,image/png,video/mp4">' +
      (o.start ? '<button class="btn sec" id="d-start-reset">Standaard</button>' : '') + '</div>' +
      '<div class="row"><label class="inline"><input type="checkbox" id="d-overlay" checked> Tekst en startknop tonen</label>' +
      '<label class="inline">Tekstkleur <input type="color" id="d-color" value="#ffffff"></label></div>' +
      '<label>Printje (PNG met doorzichtige vakken voor de foto\'s; 2x6 of 4x6)</label><div class="row"><input type="file" id="d-strip" accept="image/png">' +
      (o.strip ? '<button class="btn sec" id="d-strip-reset">Standaard</button>' : '') + '</div>' +
      '<p id="d-res" class="hint"></p></div>';
  }
  function bindDemoOwn(body) {
    var res = $('d-res');
    function done(st, text) { S = st; tabConnection(body); $('d-res').innerHTML = '<span class="ok">' + esc(text) + '</span>'; }
    $('d-start').onchange = async function () {
      var f = this.files[0]; if (!f) return;
      var st = await window.pb.setDemoOwn({ kind: 'start', bytes: await f.arrayBuffer(), mime: f.type, text_color: $('d-color').value, show_overlay: $('d-overlay').checked });
      done(st, 'Startscherm ingesteld ✓');
    };
    $('d-strip').onchange = function () {
      var f = this.files[0]; if (!f) return;
      var img = new Image();
      img.onload = async function () {
        var r = PBTemplate.analyze(img);
        if (!r.hasAlpha || !r.holes.length) { res.innerHTML = '<span class="err">Geen doorzichtige fotovakken gevonden. Maak de plekken voor de foto\'s doorzichtig.</span>'; return; }
        var dims = { '2x6': [600, 1800], '2x2x6': [1200, 1800], '4x6portrait': [1200, 1800], '4x6landscape': [1800, 1200] }[r.format === '4x6' ? '4x6' + r.orientation : r.format] || [600, 1800];
        var slots = PBTemplate.toSlots(r.holes, r.format, dims[0], dims[1]).slice(0, 6);
        var layout = { format: r.format, orientation: r.orientation, width: dims[0], height: dims[1], photos: slots };
        var st = await window.pb.setDemoOwn({ kind: 'strip', bytes: await f.arrayBuffer(), width: r.width, height: r.height, layout: layout });
        done(st, 'Printje ingesteld: ' + r.label + ', ' + slots.length + ' foto\'s ✓');
      };
      img.src = URL.createObjectURL(f);
    };
    if ($('d-start-reset')) $('d-start-reset').onclick = async function () { done(await window.pb.setDemoOwn({ kind: 'start', reset: true }), 'Standaard startscherm'); };
    if ($('d-strip-reset')) $('d-strip-reset').onclick = async function () { done(await window.pb.setDemoOwn({ kind: 'strip', reset: true }), 'Standaard printje'); };
  }

  // ------------------------------------------------------------ Event
  function tabEvent(body) {
    body.innerHTML = '<div class="card"><h2>Event kiezen</h2>' +
      '<div class="row"><input type="text" id="e-q" placeholder="Zoeken op naam, klant, locatie of datum" style="flex:1">' +
      '<label class="inline"><input type="checkbox" id="e-all"> Ook voorbije</label><button class="btn sec" id="e-sync">Huidig event bijwerken</button></div>' +
      '<p class="hint" id="e-status">' + esc(S.syncStatus || '') + '</p><div class="list" id="e-list">Laden…</div></div>';
    var list = [];
    function draw() {
      var q = $('e-q').value.toLowerCase().trim();
      var cur = S.event && S.event.config && S.event.config.id;
      var items = list.filter(function (ev) { return !q || [ev.name, ev.client_name, ev.location, ev.event_date].join(' ').toLowerCase().indexOf(q) !== -1; });
      // DSLR-events bovenaan
      items.sort(function (a, b) { return (a.booth_type === 'dslr' ? 0 : 1) - (b.booth_type === 'dslr' ? 0 : 1); });
      $('e-list').innerHTML = items.length ? items.map(function (ev) {
        var d = ev.event_date ? ev.event_date.split('-').reverse().join('-') + (ev.event_end_date ? ' t/m ' + ev.event_end_date.split('-').reverse().join('-') : '') : 'geen datum';
        return '<button class="ev' + (ev.id === cur ? ' cur' : '') + '" data-id="' + ev.id + '"><strong>' + (ev.booth_type === 'dslr' ? '📷 ' : '📱 ') + esc(ev.name) + '</strong>' +
          '<div class="meta">' + esc(d) + (ev.location ? ' · ' + esc(ev.location) : '') + (ev.client_name ? ' · ' + esc(ev.client_name) : '') + '</div></button>';
      }).join('') : '<p class="hint">Geen events gevonden.</p>';
      $('e-list').querySelectorAll('button.ev').forEach(function (b) {
        b.onclick = async function () {
          b.innerHTML += '<div class="meta">Downloaden…</div>';
          try { S = await window.pb.selectEvent(parseInt(b.getAttribute('data-id'), 10)); render(); }
          catch (err) { $('e-status').innerHTML = '<span class="err">' + esc(err.message) + '</span>'; }
        };
      });
    }
    async function load() {
      try { list = await window.pb.events($('e-all').checked); draw(); }
      catch (err) { $('e-list').innerHTML = '<p class="err">' + esc(err.message) + ' (staat de verbinding goed?)</p>'; }
    }
    $('e-q').oninput = draw;
    $('e-all').onchange = load;
    $('e-sync').onclick = async function () { S = await window.pb.syncEvent(); $('e-status').textContent = S.syncStatus; };
    load();
  }

  // ------------------------------------------------------------ Camera
  function stopPreview() {
    if (previewStream) { previewStream.getTracks().forEach(function (t) { t.stop(); }); previewStream = null; }
  }

  async function tabCamera(body) {
    var c = S.settings.camera;
    var win = S.platform === 'win32', mac = S.platform === 'darwin';
    body.innerHTML = '<div class="card"><h2>Foto\'s maken met</h2>' +
      '<select id="k-cap">' +
      '<option value="webcam">Webcam of HDMI-capturekaart (beeld van de camera)</option>' +
      '<option value="digicamcontrol">DSLR via digiCamControl' + (win ? '' : ' (alleen Windows)') + '</option>' +
      '<option value="gphoto2">DSLR via gPhoto2' + (mac ? '' : ' (vooral Mac)') + '</option></select>' +
      '<div id="k-help" class="hint"></div>' +
      '<label>Live-beeld voor de gasten</label><select id="k-live"><option value="same">Van de camera zelf (live view)</option><option value="webcam">Van een webcam/capturekaart (snel en vloeiend)</option></select>' +
      '<div id="k-webcam"><label>Webcam / capturekaart</label><select id="k-dev"><option value="">Standaard</option></select>' +
      '<div class="row"><label class="inline">Resolutie <select id="k-res"><option value="1920x1080">1920×1080</option><option value="1280x720">1280×720</option><option value="3840x2160">3840×2160</option></select></label></div></div>' +
      '<div id="k-dcc"><label>digiCamControl-adres</label><input type="text" id="k-dccurl" value="' + esc(c.digicamUrl) + '"></div>' +
      '<div id="k-gp"><label>Pad naar gphoto2 (leeg = automatisch)</label><input type="text" id="k-gppath" value="' + esc(c.gphotoPath) + '" placeholder="/opt/homebrew/bin/gphoto2"></div>' +
      '<label>Camera gedraaid gemonteerd</label><select id="k-rot"><option value="0">Niet gedraaid</option><option value="90">90° rechtsom</option><option value="180">180°</option><option value="270">90° linksom</option></select>' +
      '<label class="inline" style="margin-top:12px"><input type="checkbox" id="k-always"> Live-beeld altijd aan (ook op het startscherm; gasten zien zichzelf meteen, alleen foto\'s)</label>' +
      '<label class="inline" style="margin-top:12px"><input type="checkbox" id="k-orig"> Foto\'s in volle resolutie uploaden (anders verkleind tot 2400 px; sneller)</label>' +
      '<div class="row"><button class="btn" id="k-test">Verbinding testen</button><button class="btn sec" id="k-live-btn">Live-beeld tonen</button><button class="btn sec" id="k-shot">Testfoto</button></div>' +
      '<p id="k-res-text" class="hint"></p><div id="k-prev"></div></div>';
    $('k-cap').value = c.capture; $('k-live').value = c.live; $('k-rot').value = String(c.rotate || 0);
    $('k-res').value = (c.webcamWidth || 1920) + 'x' + (c.webcamHeight || 1080);
    $('k-orig').checked = !!S.settings.uploadOriginals;
    $('k-always').checked = !!c.alwaysLive;
    function vis() {
      var cap = $('k-cap').value;
      $('k-dcc').hidden = cap !== 'digicamcontrol';
      $('k-gp').hidden = cap !== 'gphoto2';
      $('k-webcam').hidden = !(cap === 'webcam' || $('k-live').value === 'webcam');
      $('k-live').disabled = cap === 'webcam';
      $('k-help').innerHTML = cap === 'digicamcontrol'
        ? 'Installeer het gratis <strong>digiCamControl</strong> (Windows), sluit de camera met USB aan en zet in digiCamControl bij <em>Instellingen › Webserver</em> "Use web server" aan. Werkt met de meeste Canon-, Nikon- en Sony-camera\'s.'
        : cap === 'gphoto2'
          ? 'Installeer gPhoto2 op de Mac met <code>brew install gphoto2</code> (via Homebrew) en sluit de camera met USB aan. Werkt met veel Canon-, Nikon-, Sony- en Fuji-camera\'s.'
          : 'Een webcam, of een camera met HDMI-uitgang via een capturekaart (bijv. Elgato Cam Link). Foto\'s zijn dan zo scherp als het videobeeld.';
    }
    async function saveCam() {
      var r = $('k-res').value.split('x');
      await save({ camera: { capture: $('k-cap').value, live: $('k-live').value, webcamId: $('k-dev').value, webcamWidth: +r[0], webcamHeight: +r[1],
        digicamUrl: $('k-dccurl').value.trim(), gphotoPath: $('k-gppath').value.trim(), rotate: +$('k-rot').value, alwaysLive: $('k-always').checked }, uploadOriginals: $('k-orig').checked });
      window.Booth.stopWebcam();
      vis();
    }
    ['k-cap', 'k-live', 'k-dev', 'k-res', 'k-rot', 'k-orig', 'k-always'].forEach(function (id) { $(id).onchange = saveCam; });
    ['k-dccurl', 'k-gppath'].forEach(function (id) { $(id).onchange = saveCam; });
    vis();
    // Webcams opsommen (na toestemming komen de namen erbij)
    try {
      var tmp = await navigator.mediaDevices.getUserMedia({ video: true }); tmp.getTracks().forEach(function (t) { t.stop(); });
    } catch (e) { /* geen webcam */ }
    var devs = (await navigator.mediaDevices.enumerateDevices()).filter(function (d) { return d.kind === 'videoinput'; });
    $('k-dev').innerHTML = '<option value="">Standaard</option>' + devs.map(function (d) { return '<option value="' + esc(d.deviceId) + '">' + esc(d.label || 'Camera') + '</option>'; }).join('');
    $('k-dev').value = c.webcamId || '';

    $('k-test').onclick = async function () {
      var r = await window.pb.cameraTest();
      $('k-res-text').innerHTML = '<span class="' + (r.ok ? 'ok' : 'err') + '">' + esc(r.text) + '</span>';
    };
    $('k-live-btn').onclick = async function () {
      stopPreview();
      var cc = S.settings.camera;
      if (cc.capture === 'webcam' || cc.live === 'webcam') {
        try {
          previewStream = await navigator.mediaDevices.getUserMedia({ video: { deviceId: cc.webcamId ? { exact: cc.webcamId } : undefined, width: { ideal: cc.webcamWidth }, height: { ideal: cc.webcamHeight } } });
          $('k-prev').innerHTML = '<video class="preview" autoplay muted playsinline></video>';
          var v = $('k-prev').querySelector('video'); v.srcObject = previewStream;
          v.onloadedmetadata = function () { $('k-res-text').textContent = 'Beeld: ' + v.videoWidth + '×' + v.videoHeight; };
        } catch (e) { $('k-res-text').innerHTML = '<span class="err">' + esc(e.message) + '</span>'; }
      } else {
        var url = await window.pb.startLive();
        $('k-prev').innerHTML = url ? '<img class="preview" src="' + url + '?t=' + Date.now() + '">' : '<p class="err">Geen live-beeld</p>';
      }
    };
    $('k-shot').onclick = async function () {
      var cc = S.settings.camera;
      if (cc.capture === 'webcam') { $('k-res-text').textContent = 'Bij webcam: de foto is een beeld uit het live-beeld (zie Live-beeld tonen).'; return; }
      $('k-res-text').textContent = 'Foto maken…';
      var t0 = performance.now();
      var r = await window.pb.capture('test', Date.now());
      if (!r.ok) { $('k-res-text').innerHTML = '<span class="err">' + esc(r.error) + '</span>'; return; }
      $('k-res-text').textContent = 'Foto ontvangen in ' + Math.round(performance.now() - t0) + ' ms';
      $('k-prev').innerHTML = '<img class="preview" src="' + r.url + '?t=' + Date.now() + '">';
    };
  }

  // ------------------------------------------------------------ Knop en geluid
  function tabButton(body) {
    var t = S.settings.trigger || {}, so = S.settings.sounds || {};
    var opts = window.PBSound.list.map(function (o) { return '<option value="' + o[0] + '">' + esc(o[1]) + '</option>'; }).join('');
    var slots = [['trigger', 'Bij het starten (knop ingedrukt / scherm aangetikt)'], ['shot', 'Bij elke foto (op het moment van de flits)'], ['result', 'Bij het resultaat (foto klaar)']];
    body.innerHTML = '<div class="card"><h2>Startknop</h2>' +
      '<p class="hint">Een USB-knop (bijv. de grote rode knop) doet zich voor als een toetsenbord. Koppel hier welke toets hij stuurt; daarna start die knop de foto.</p>' +
      '<div class="row"><div style="flex:1"><strong id="t-cur"></strong></div><button class="btn" id="t-learn">Knop koppelen</button><button class="btn sec" id="t-reset">Standaard</button></div>' +
      '<p id="t-msg" class="hint"></p></div>' +
      '<div class="card"><h2>Geluiden</h2>' +
      (S.event && S.event.config.settings.sounds && S.event.config.settings.sounds.source === 'event'
        ? '<p class="ok"><strong>Het event "' + esc(S.event.config.name) + '" heeft eigen geluiden (ingesteld op de website, tab Geluid). Die gaan vóór de instellingen hieronder.</strong></p>' : '') +
      slots.map(function (x) {
        return '<label>' + x[1] + '</label><div class="row"><select id="s-' + x[0] + '" style="flex:1">' + opts + '</select>' +
          '<button class="btn sec" id="s-play-' + x[0] + '">▶︎ Afspelen</button></div>' +
          '<div class="hint" id="s-file-' + x[0] + '"></div>';
      }).join('') +
      '<label>Volume <span id="s-volv"></span></label><input type="range" id="s-vol" min="0" max="100" step="5" style="width:100%">' +
      '<p class="hint">Kies "Eigen geluid" om een mp3/wav/m4a van deze computer te gebruiken (wordt in de app bewaard). Zet het volume van de computer zelf ook aan.</p></div>';

    function showCur() {
      var tt = S.settings.trigger || {};
      $('t-cur').textContent = tt.code ? 'Gekoppeld: ' + (tt.label || tt.code) : 'Standaard: Spatie of Enter';
    }
    showCur();
    var learning = null;
    $('t-learn').onclick = function () {
      $('t-msg').innerHTML = '<span class="ok">Druk nu op de knop…</span>';
      $('t-learn').disabled = true;
      learning = function (e) {
        e.preventDefault(); e.stopPropagation();
        if (['Shift', 'Control', 'Alt', 'Meta'].indexOf(e.key) >= 0) return;   // alleen modifier: wachten
        document.removeEventListener('keydown', learning, true);
        learning = null;
        var label = e.key === ' ' ? 'Spatie' : (e.key.length === 1 ? e.key.toUpperCase() : e.key) + (e.code && e.code !== e.key ? ' (' + e.code + ')' : '');
        save({ trigger: { code: e.code || '', key: e.key, label: label } }).then(function () {
          $('t-learn').disabled = false; showCur();
          $('t-msg').innerHTML = '<span class="ok">Gekoppeld. Druk nog eens op de knop om te testen.</span>';
          var test = function (ev2) {
            if (ev2.code === e.code || ev2.key === e.key) { $('t-msg').innerHTML = '<span class="ok">✓ Knop werkt!</span>'; window.PBSound.play('trigger', S.settings); }
          };
          document.addEventListener('keydown', test);
          setTimeout(function () { document.removeEventListener('keydown', test); }, 15000);
        });
      };
      document.addEventListener('keydown', learning, true);
    };
    $('t-reset').onclick = function () { save({ trigger: { code: '', key: '', label: '' } }).then(function () { showCur(); $('t-msg').textContent = ''; }); };

    $('s-vol').value = so.volume == null ? 80 : so.volume;
    $('s-volv').textContent = $('s-vol').value + '%';
    $('s-vol').oninput = function () { $('s-volv').textContent = $('s-vol').value + '%'; };
    $('s-vol').onchange = function () { save({ sounds: { volume: +$('s-vol').value } }); };
    slots.forEach(function (x) {
      var slot = x[0], sel = $('s-' + slot);
      sel.value = so[slot] || 'none';
      function fileText() {
        var ss = S.settings.sounds || {};
        $('s-file-' + slot).textContent = sel.value === 'custom' ? ((ss.labels && ss.labels[slot]) ? 'Bestand: ' + ss.labels[slot] : 'Nog geen bestand gekozen') : '';
      }
      fileText();
      sel.onchange = async function () {
        if (sel.value === 'custom') {
          var r = await window.pb.chooseSound(slot);
          if (r) {
            var files = {}, labels = {}; files[slot] = r.file; labels[slot] = r.label;
            var patch = { sounds: { files: files, labels: labels } }; patch.sounds[slot] = 'custom';
            await save(patch);
          } else if (!((S.settings.sounds.files || {})[slot])) { sel.value = so[slot] || 'none'; }
          else { var p2 = { sounds: {} }; p2.sounds[slot] = 'custom'; await save(p2); }
        } else {
          var p = { sounds: {} }; p.sounds[slot] = sel.value; await save(p);
          window.PBSound.play(slot, S.settings);
        }
        so = S.settings.sounds;
        fileText();
      };
      $('s-play-' + slot).onclick = function () {
        var ss = Object.assign({}, S.settings.sounds); ss[slot] = sel.value;
        window.PBSound.playKind(sel.value, ss, slot);
      };
    });
  }

  // ------------------------------------------------------------ Printer
  async function tabPrinter(body) {
    var p = S.settings.print;
    body.innerHTML = '<div class="card"><h2>Printen via</h2>' +
      '<select id="p-mode"><option value="network">Netwerk: WCM Plus / AirPrint (zoals de iPad, snelst)</option><option value="system">Printer van deze computer (bijv. DNP met USB)</option></select>' +
      '<div id="p-net"><p class="hint">Kies voor de strips (2x6 en 2x2x6) en voor 4x6 de juiste printer/wachtrij. De app zoekt zelf uit hoe de printserver aangesproken wil worden.</p>' +
      '<div class="row"><button class="btn sec" id="p-find">Printers zoeken</button></div><div id="p-found"></div>' +
      '<label>Strips (2x6 / 2x2x6)</label><input type="text" id="p-strip" value="' + esc(p.network.strip) + '" placeholder="ipp://dnpimage.local:631/printers/...">' +
      '<label>4x6</label><input type="text" id="p-46" value="' + esc(p.network['4x6']) + '" placeholder="(alleen als je 4x6 gebruikt)"></div>' +
      '<div id="p-sys"><p class="hint">Stel in de printerdriver de standaard in (bijv. DNP: papier 4x6 en voor strips "2inch cut"). Tip: voeg de printer twee keer toe (één voor strips, één voor 4x6) met elk eigen standaardinstellingen.</p>' +
      '<label>Strips (2x6 / 2x2x6)</label><select id="p-sstrip"></select><label>4x6</label><select id="p-s46"></select></div>' +
      '<div class="row"><button class="btn" id="p-test-strip">Testprint strip</button><button class="btn sec" id="p-test-46">Testprint 4x6</button><button class="btn sec" id="p-cal">Verbinding controleren</button></div>' +
      '<p id="p-res" class="hint"></p></div>' +
      '<div class="card"><h2>Printer delen met iPads</h2>' +
      '<p class="hint">Maakt de printer(s) hierboven bereikbaar voor iPads op hetzelfde wifi (photobooth of deelstation), bijvoorbeeld de DNP die met de kabel aan deze laptop zit. ' +
      'Op de iPad: Beheer › Printers › <strong>Printer van DSLR-laptop</strong> (of het gewone AirPrint-venster).</p>' +
      '<label class="inline"><input type="checkbox" id="p-share"> Printer delen op het netwerk</label>' +
      '<label>Naam op de iPad</label><input type="text" id="p-share-name" value="' + esc((p.share || {}).name || '') + '" placeholder="Photobooth (naam van deze computer)">' +
      '<p id="p-share-status" class="hint"></p>' +
      '<p class="hint">Windows: sta bij de vraag van de firewall <strong>privénetwerken</strong> toe. Mac: klik op <strong>Sta toe</strong> bij inkomende verbindingen.</p></div>';
    $('p-mode').value = p.mode;
    $('p-share').checked = !!(p.share || {}).enabled;
    async function shareStatus() { await new Promise(function (r) { setTimeout(r, 400); }); $('p-share-status').textContent = await window.pb.shareStatus(); }
    $('p-share').onchange = $('p-share-name').onchange = async function () {
      await save({ print: { share: { enabled: $('p-share').checked, name: $('p-share-name').value.trim() } } });
      shareStatus();
    };
    shareStatus();
    function vis() { $('p-net').hidden = $('p-mode').value !== 'network'; $('p-sys').hidden = $('p-mode').value !== 'system'; }
    vis();
    var printers = await window.pb.systemPrinters();
    var opts = '<option value="">(kies)</option>' + printers.map(function (x) { return '<option value="' + esc(x.name) + '">' + esc(x.displayName) + (x.isDefault ? ' (standaard)' : '') + '</option>'; }).join('');
    $('p-sstrip').innerHTML = opts; $('p-s46').innerHTML = opts;
    $('p-sstrip').value = p.system.strip || ''; $('p-s46').value = p.system['4x6'] || '';
    async function saveP() {
      await save({ print: { mode: $('p-mode').value, network: { strip: $('p-strip').value.trim(), '4x6': $('p-46').value.trim() },
        system: { strip: $('p-sstrip').value, '4x6': $('p-s46').value } } });
      vis();
    }
    ['p-mode', 'p-strip', 'p-46', 'p-sstrip', 'p-s46'].forEach(function (id) { $(id).onchange = saveP; });
    $('p-find').onclick = async function () {
      $('p-found').innerHTML = '<p class="hint">Zoeken…</p>';
      var list = await window.pb.discoverPrinters();
      $('p-found').innerHTML = list.length ? list.map(function (x, i) {
        return '<div class="row" style="justify-content:space-between;border-bottom:1px solid #eee;padding:6px 0"><div><strong>' + esc(x.name) + '</strong><div class="hint">' + esc(x.url) + '</div></div>' +
          '<div><button class="btn sec" data-i="' + i + '" data-p="strip">Voor strips</button> <button class="btn sec" data-i="' + i + '" data-p="4x6">Voor 4x6</button></div></div>';
      }).join('') : '<p class="err">Geen AirPrint-printers gevonden. Zit deze computer op hetzelfde netwerk als de WCM Plus?</p>';
      $('p-found').querySelectorAll('button').forEach(function (b) {
        b.onclick = function () { var x = list[+b.getAttribute('data-i')]; $(b.getAttribute('data-p') === 'strip' ? 'p-strip' : 'p-46').value = x.url; saveP(); };
      });
    };
    $('p-cal').onclick = async function () {
      if ($('p-mode').value !== 'network') { $('p-res').textContent = 'Alleen voor netwerkprinters.'; return; }
      $('p-res').textContent = 'Controleren…';
      var r = await window.pb.calibratePrinter($('p-strip').value.trim() || $('p-46').value.trim());
      $('p-res').innerHTML = '<span class="' + (r.ok ? 'ok' : 'err') + '">' + esc(r.text) + '</span>';
    };
    async function test(profile) {
      $('p-res').textContent = 'Testprint maken…';
      var cv = document.createElement('canvas');
      var land = profile === '4x6' && S.event && S.event.config.layout.orientation === 'landscape';
      cv.width = land ? 1800 : 1200; cv.height = land ? 1200 : 1800;
      var x = cv.getContext('2d');
      x.fillStyle = '#fff'; x.fillRect(0, 0, cv.width, cv.height);
      x.strokeStyle = '#e8336d'; x.lineWidth = 12; x.strokeRect(30, 30, cv.width - 60, cv.height - 60);
      if (profile === 'strip') { x.setLineDash([20, 16]); x.beginPath(); x.moveTo(600, 30); x.lineTo(600, 1770); x.stroke(); x.setLineDash([]); }
      x.fillStyle = '#1d1b20'; x.font = 'bold 70px sans-serif'; x.textAlign = 'center';
      x.fillText('Photobooth DSLR', cv.width / 2, cv.height / 2 - 40);
      x.font = '44px sans-serif'; x.fillText('Testprint ' + (profile === 'strip' ? 'strips' : '4x6'), cv.width / 2, cv.height / 2 + 40);
      var blob = await new Promise(function (r) { cv.toBlob(r, 'image/jpeg', 0.92); });
      var t0 = performance.now();
      var r = await window.pb.print({ jpeg: new Uint8Array(await blob.arrayBuffer()), profile: profile, copies: 1, landscape: land, jobName: 'Testprint' });
      $('p-res').innerHTML = r.ok ? '<span class="ok">Testprint verstuurd (' + Math.round(performance.now() - t0) + ' ms)</span>' : '<span class="err">' + esc(r.error) + '</span>';
    }
    $('p-test-strip').onclick = function () { test('strip'); };
    $('p-test-46').onclick = function () { test('4x6'); };
  }

  // ------------------------------------------------------------ LED en flits
  function tabLed(body) {
    var l = S.settings.led, led = window.PBLED;
    body.innerHTML = '<div class="card"><h2>Flits</h2><select id="l-flash">' +
      '<option value="camera">Flitser van de camera (de app doet niets)</option><option value="led">LED-ring flitst (zoals de Salsa)</option><option value="none">Geen flits</option></select>' +
      '<p class="hint">Bij "LED-ring" gaat de ring vol aan vlak voor de foto en blijft aan tot de camera klaar is (minstens de flitsduur van het event).</p></div>' +
      '<div class="card"><h2>LED-ring (Bluetooth)</h2><label class="inline"><input type="checkbox" id="l-on"> LED-ring gebruiken</label>' +
      '<label>Type controller</label><select id="l-type"><option value="sp107e">SP107E / Salsa-module</option><option value="sp105e">SP105E</option></select>' +
      '<p class="hint">Status: <span id="l-state">' + (led.ready() ? 'verbonden' : 'niet verbonden') + '</span>' + (l.deviceName ? ' · bewaard: ' + esc(l.deviceName) : '') + '</p>' +
      '<div class="row"><button class="btn" id="l-conn">Zoek en verbind</button><button class="btn sec" id="l-forget">Controller vergeten</button></div>' +
      '<div id="l-devs"></div>' +
      '<div class="row"><button class="btn sec" id="l-idle">Startverlichting</button><button class="btn sec" id="l-flashtest">Flits testen</button><button class="btn sec" id="l-off">Uit</button></div>' +
      '<p class="hint">Verbinden gebeurt automatisch bij de eerste tik op het startscherm als er een controller bewaard is.</p></div>';
    $('l-flash').value = S.settings.flash; $('l-on').checked = !!l.enabled; $('l-type').value = l.type || 'sp107e';
    $('l-flash').onchange = function () { save({ flash: $('l-flash').value }); };
    $('l-on').onchange = function () { save({ led: { enabled: $('l-on').checked } }); };
    $('l-type').onchange = function () { led.type = $('l-type').value; save({ led: { type: led.type } }); };
    led.onState = function (t) { var el = $('l-state'); if (el) el.textContent = t; };
    $('l-conn').onclick = function () {
      $('l-devs').innerHTML = '<p class="hint">Zoeken… (kies hieronder je controller)</p>';
      led.type = $('l-type').value;
      led.connect().then(function (d) {
        save({ led: { enabled: true, deviceId: d.id, deviceName: d.name } });
        $('l-devs').innerHTML = '<p class="ok">Verbonden met ' + esc(d.name || d.id) + '</p>';
        $('l-on').checked = true;
      }).catch(function (e) { $('l-devs').innerHTML = '<p class="err">' + esc(e.message) + '</p>'; });
    };
    $('l-forget').onclick = function () { led.disconnect(); save({ led: { deviceId: '', deviceName: '' } }).then(render); };
    var ev = S.event && S.event.config;
    $('l-idle').onclick = function () { if (ev) led.idle(ev.settings.led); };
    $('l-flashtest').onclick = function () { if (ev) { led.flash(ev.settings.led); setTimeout(function () { led.idle(ev.settings.led); }, ev.settings.led.flash_hold_ms || 600); } };
    $('l-off').onclick = function () { led.stopLoop(); led.color([0, 0, 0]); };
  }

  // Lijst met Bluetooth-apparaten (van het hoofdproces) tonen om te kiezen
  window.pb.on('bt:devices', function (devs) {
    var box = $('l-devs');
    if (!box) { window.pb.chooseBluetooth(''); return; }
    box.innerHTML = devs.length ? devs.map(function (d) { return '<button class="btn sec" style="margin:4px" data-id="' + esc(d.id) + '">' + esc(d.name) + '</button>'; }).join('') +
      '<button class="btn sec" style="margin:4px" data-id="">Annuleren</button>' : '<p class="hint">Nog niets gevonden… (staat de controller aan?)</p>';
    box.querySelectorAll('button').forEach(function (b) { b.onclick = function () { window.pb.chooseBluetooth(b.getAttribute('data-id')); }; });
  });

  // ------------------------------------------------------------ Overig
  async function tabOther(body) {
    body.innerHTML = '<div class="card"><h2>Scherm</h2><label class="inline"><input type="checkbox" id="o-kiosk"> Volledig scherm (kioskmodus)</label>' +
      '<p class="hint">Afsluiten kan altijd met Ctrl+Shift+Q (Mac: Cmd+Shift+Q).</p></div>' +
      '<div class="card"><h2>Uploads en opslag</h2><p>Nog te uploaden: <strong>' + S.pendingUploads + '</strong>' + (S.uploadError ? ' · <span class="err">' + esc(S.uploadError) + '</span>' : '') + '</p>' +
      '<div class="row"><button class="btn sec" id="o-clean">Nu opruimen wat al online staat</button><span id="o-cres" class="hint"></span></div>' +
      '<p class="hint">Originele foto\'s blijven op deze computer tot 1 dag na het event, en worden pas verwijderd als de website bevestigt dat alles er staat.</p></div>' +
      '<div class="card"><h2>Pincode beheer</h2><input type="password" id="o-pin" placeholder="Nieuwe pincode (4–8 cijfers)"><div class="row"><button class="btn sec" id="o-pinsave">Wijzigen</button><span id="o-pres"></span></div></div>' +
      '<div class="card"><h2>Logboek</h2><div class="row"><button class="btn sec" id="o-log">Vernieuwen</button><button class="btn sec" id="o-logup">Online zetten</button><span id="o-lres" class="hint"></span></div><pre id="o-logtext"></pre></div>' +
      '<div class="card"><button class="btn danger" id="o-quit">App afsluiten</button></div>';
    $('o-kiosk').checked = !!S.settings.kiosk;
    $('o-kiosk').onchange = function () { save({ kiosk: $('o-kiosk').checked }); };
    $('o-clean').onclick = async function () { $('o-cres').textContent = 'Bezig…'; $('o-cres').textContent = await window.pb.cleanup(); };
    $('o-pinsave').onclick = function () {
      var v = $('o-pin').value.trim();
      if (!/^\d{4,8}$/.test(v)) { $('o-pres').innerHTML = '<span class="err">4 tot 8 cijfers</span>'; return; }
      save({ adminPin: v }).then(function () { $('o-pres').innerHTML = '<span class="ok">Gewijzigd</span>'; $('o-pin').value = ''; });
    };
    async function loadLog() { var t = await window.pb.getLog(); $('o-logtext').textContent = t; $('o-logtext').scrollTop = 1e9; }
    $('o-log').onclick = loadLog;
    $('o-logup').onclick = async function () { $('o-lres').textContent = await window.pb.uploadLog(); };
    armQuit($('o-quit'));
    loadLog();
  }
})();
