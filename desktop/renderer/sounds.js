/*
 * Geluiden: ingebouwd (worden ter plekke gemaakt, geen bestanden nodig) of een eigen geluidsbestand.
 * Momenten: trigger (start, bijv. de rode knop), shot (bij elke foto), result (resultaatscherm).
 */
(function () {
  'use strict';
  var ctx = null, master = null, current = null;

  var BUILTIN = [
    ['none', 'Geen geluid'],
    ['ding', 'Ding'],
    ['piep', 'Piepje'],
    ['gong', 'Gong'],
    ['tada', 'Tada (fanfare)'],
    ['tromgeroffel', 'Tromgeroffel'],
    ['sluiter', 'Camerasluiter'],
    ['applaus', 'Applaus'],
    ['aftellen', 'Aftel-piepjes (3-2-1)'],
    ['custom', 'Eigen geluid (bestand)…']
  ];

  function ac() {
    if (!ctx) {
      ctx = new (window.AudioContext || window.webkitAudioContext)();
      master = ctx.createGain();
      master.connect(ctx.destination);
    }
    if (ctx.state === 'suspended') ctx.resume();
    return ctx;
  }

  function tone(freq, start, dur, opt) {
    opt = opt || {};
    var c = ac(), o = c.createOscillator(), g = c.createGain();
    o.type = opt.type || 'sine';
    o.frequency.setValueAtTime(freq, start);
    if (opt.slide) o.frequency.exponentialRampToValueAtTime(opt.slide, start + dur);
    var v = opt.vol == null ? 0.5 : opt.vol;
    g.gain.setValueAtTime(0.0001, start);
    g.gain.exponentialRampToValueAtTime(v, start + (opt.attack || 0.005));
    g.gain.exponentialRampToValueAtTime(0.0001, start + dur);
    o.connect(g);
    if (opt.filter) { var f = c.createBiquadFilter(); f.type = 'lowpass'; f.frequency.value = opt.filter; g.connect(f); f.connect(master); }
    else g.connect(master);
    o.start(start); o.stop(start + dur + 0.05);
  }

  var noiseBuf = null;
  function noise(start, dur, opt) {
    opt = opt || {};
    var c = ac();
    if (!noiseBuf) {
      noiseBuf = c.createBuffer(1, c.sampleRate * 2, c.sampleRate);
      var d = noiseBuf.getChannelData(0);
      for (var i = 0; i < d.length; i++) d[i] = Math.random() * 2 - 1;
    }
    var src = c.createBufferSource(); src.buffer = noiseBuf; src.loop = true;
    var f = c.createBiquadFilter(); f.type = opt.ftype || 'bandpass'; f.frequency.value = opt.freq || 1500; f.Q.value = opt.q || 0.8;
    var g = c.createGain();
    var v = opt.vol == null ? 0.5 : opt.vol;
    g.gain.setValueAtTime(0.0001, start);
    g.gain.exponentialRampToValueAtTime(v, start + (opt.attack || 0.003));
    g.gain.exponentialRampToValueAtTime(0.0001, start + dur);
    src.connect(f); f.connect(g); g.connect(master);
    src.start(start, Math.random()); src.stop(start + dur + 0.05);
    return g;
  }

  var SYNTH = {
    ding: function (t) { tone(1318.5, t, 1.4, { vol: 0.45 }); tone(2637, t, 0.9, { vol: 0.15 }); tone(3951, t, 0.4, { vol: 0.06 }); },
    piep: function (t) { tone(880, t, 0.18, { vol: 0.4, type: 'square', filter: 3000 }); },
    gong: function (t) {
      [[110, 0.5], [164, 0.3], [233, 0.25], [311, 0.15], [415, 0.1], [523, 0.08]].forEach(function (p) {
        tone(p[0], t, 3.5, { vol: p[1], attack: 0.01 });
      });
    },
    tada: function (t) {
      var n = [[523.25, 0, 0.14], [659.25, 0.13, 0.14], [783.99, 0.26, 0.14], [1046.5, 0.42, 1.0]];
      n.forEach(function (x) {
        tone(x[0], t + x[1], x[2], { type: 'sawtooth', vol: 0.22, filter: 2600, attack: 0.01 });
        tone(x[0] * 1.5, t + x[1], x[2], { type: 'triangle', vol: 0.1, attack: 0.01 });
      });
    },
    tromgeroffel: function (t) {
      // roffel die aanzwelt, met een bekkenslag aan het eind
      var len = 1.6, hits = 44;
      for (var i = 0; i < hits; i++) {
        var at = t + i * (len / hits);
        noise(at, 0.06, { freq: 1800, q: 0.7, vol: 0.08 + 0.32 * (i / hits) });
        tone(180, at, 0.05, { vol: 0.05 + 0.12 * (i / hits) });
      }
      noise(t + len, 1.6, { ftype: 'highpass', freq: 5000, vol: 0.45, attack: 0.002 });
      tone(90, t + len, 0.5, { vol: 0.5, slide: 50 });
    },
    sluiter: function (t) {
      noise(t, 0.04, { ftype: 'highpass', freq: 2500, vol: 0.6 });
      noise(t + 0.09, 0.06, { ftype: 'bandpass', freq: 1600, vol: 0.45 });
    },
    applaus: function (t) {
      var len = 3;
      for (var i = 0; i < 260; i++) {
        var at = t + Math.random() * len;
        var env = Math.sin(Math.PI * (at - t) / len);   // aanzwellen en wegebben
        noise(at, 0.03 + Math.random() * 0.03, { freq: 900 + Math.random() * 2500, q: 1.2, vol: 0.05 + 0.25 * env * Math.random() });
      }
    },
    aftellen: function (t) {
      tone(660, t, 0.15, { vol: 0.35 }); tone(660, t + 1, 0.15, { vol: 0.35 }); tone(660, t + 2, 0.15, { vol: 0.35 });
      tone(1320, t + 3, 0.5, { vol: 0.4 });
    }
  };

  /** Speel het geluid voor een moment ('trigger', 'shot', 'result') volgens de instellingen */
  function play(slot, settings) {
    var s = (settings && settings.sounds) || {};
    var kind = s[slot] || 'none';
    return playKind(kind, s, slot);
  }

  function playKind(kind, s, slot) {
    if (!kind || kind === 'none') return;
    var vol = Math.max(0, Math.min(100, s.volume == null ? 80 : s.volume)) / 100;
    try {
      if (kind === 'custom') {
        var file = s.files && s.files[slot];
        if (!file) return;
        if (current) { current.pause(); }
        // Van de website (event): al een volledig pbapp-adres; eigen bestand van de laptop: pad in de gebruikersmap
        var a = new Audio(/^pbapp:/.test(file) ? file : 'pbapp://app/__cache/' + file.split('/').map(encodeURIComponent).join('/'));
        a.volume = vol;
        a.play().catch(function (e) { window.pb.log('geluid', 'afspelen mislukt: ' + e.message); });
        current = a;
        return;
      }
      var fn = SYNTH[kind];
      if (!fn) return;
      var c = ac();
      master.gain.value = vol;
      fn(c.currentTime + 0.02);
    } catch (e) { window.pb.log('geluid', 'fout: ' + e.message); }
  }

  window.PBSound = { list: BUILTIN, play: play, playKind: playKind };
})();
