// Music and sound effects for the host screen, made live with the Web Audio API (no audio files).
// Browsers only allow sound after a click or key press, so the first one unlocks it.
window.FibsSound = (function () {
  "use strict";
  let ctx = null, master = null, music = null, noise = null;
  let enabled = localStorage.getItem("fibs-sound") !== "off";
  let mode = "off", timer = null, step = 0, next = 0;
  const listeners = [];

  const STEP = 60 / 112 / 2;                      // eighth notes at 112 bpm
  // C – Am – F – G, as [root offset from C, chord shape].
  const PROG = [[0, [0, 4, 7]], [-3, [0, 3, 7]], [-7, [0, 4, 7]], [-5, [0, 4, 7]]];
  const ARP = [0, 2, 1, 3, 2, 1, 3, 1];          // index into [root, third, fifth, octave]
  const LEAD = [                                  // semitones from C5, one bar per chord, null = rest
    [7, null, 4, null, 0, 2, 4, null],
    [4, null, 0, null, -3, null, 0, 2],
    [5, null, 9, null, 7, 5, 4, null],
    [2, null, 7, null, 5, 4, 2, null]
  ];
  const mtof = (m) => 440 * Math.pow(2, (m - 69) / 12);

  function init() {
    if (ctx) return true;
    const AC = window.AudioContext || window.webkitAudioContext;
    if (!AC) return false;
    ctx = new AC();
    master = ctx.createGain();
    master.gain.value = enabled ? 0.6 : 0;
    master.connect(ctx.destination);
    music = ctx.createGain();
    music.gain.value = 0.5;
    music.connect(master);
    noise = ctx.createBuffer(1, ctx.sampleRate * 0.5, ctx.sampleRate);
    const d = noise.getChannelData(0);
    for (let i = 0; i < d.length; i++) d[i] = Math.random() * 2 - 1;
    ctx.onstatechange = () => listeners.forEach((fn) => fn());
    return true;
  }
  function unlock() {
    if (init() && ctx.state === "suspended") ctx.resume();
  }
  ["pointerdown", "keydown"].forEach((ev) => document.addEventListener(ev, unlock, true));
  const ready = () => !!ctx && ctx.state === "running";
  const live = () => enabled && ready();

  function tone(freq, t, dur, type, vol, dest, attack) {
    const o = ctx.createOscillator(), g = ctx.createGain();
    o.type = type;
    o.frequency.setValueAtTime(freq, t);
    g.gain.setValueAtTime(0.0001, t);
    g.gain.exponentialRampToValueAtTime(vol, t + (attack || 0.01));
    g.gain.exponentialRampToValueAtTime(0.0001, t + dur);
    o.connect(g); g.connect(dest || master);
    o.start(t); o.stop(t + dur + 0.05);
    return o;
  }
  function kick(t, vol, dest) {
    const o = ctx.createOscillator(), g = ctx.createGain();
    o.frequency.setValueAtTime(150, t);
    o.frequency.exponentialRampToValueAtTime(45, t + 0.12);
    g.gain.setValueAtTime(vol, t);
    g.gain.exponentialRampToValueAtTime(0.0001, t + 0.25);
    o.connect(g); g.connect(dest || music);
    o.start(t); o.stop(t + 0.3);
  }
  function hiss(t, dur, vol, highpass, dest) {
    const s = ctx.createBufferSource(), f = ctx.createBiquadFilter(), g = ctx.createGain();
    s.buffer = noise;
    f.type = "highpass"; f.frequency.value = highpass;
    g.gain.setValueAtTime(vol, t);
    g.gain.exponentialRampToValueAtTime(0.0001, t + dur);
    s.connect(f); f.connect(g); g.connect(dest || music);
    s.start(t); s.stop(t + dur + 0.02);
  }

  // One eighth note of the loop. "lobby" is the full party groove; "game" is softer thinking music.
  function play(s, t) {
    const bar = Math.floor(s / 8) % 4, b = s % 8;
    const [root, shape] = PROG[bar];
    const tones = [shape[0], shape[1], shape[2], 12];
    const party = mode === "lobby";

    if (b === 0 || b === 3 || b === 4 || b === 6) tone(mtof(48 + root + (b === 6 ? 12 : 0)), t, STEP * 1.6, "triangle", party ? 0.32 : 0.22, music);
    tone(mtof(60 + root + tones[ARP[b]] + 12), t, STEP * 0.9, party ? "square" : "sine", party ? 0.04 : 0.06, music);

    if (party) {
      if (b === 0 || b === 4) kick(t, 0.7);
      if (b === 2 || b === 6) hiss(t, 0.12, 0.22, 1500);
      if (b % 2 === 1) hiss(t, 0.04, 0.1, 7000);
      const n = Math.floor(s / 32) % 2 === 1 ? LEAD[bar][b] : null;
      if (n != null) tone(mtof(72 + n), t, STEP * 1.8, "triangle", 0.08, music);
    } else {
      if (b === 0) { kick(t, 0.35); shape.forEach((x) => tone(mtof(60 + root + x), t, STEP * 8, "sine", 0.025, music, 0.3)); }
      if (b % 2 === 1) hiss(t, 0.03, 0.04, 8000);
    }
  }
  function schedule() {
    if (!ready()) return;
    if (next < ctx.currentTime) next = ctx.currentTime + 0.05;
    while (next < ctx.currentTime + 0.2) { play(step, next); next += STEP; step++; }
  }

  // ---------- public ----------

  function setMode(m) {
    if (m === mode) return;
    mode = m;
    if (m === "off") { clearInterval(timer); timer = null; return; }
    if (!timer) { step = 0; next = 0; timer = setInterval(schedule, 40); }
  }
  // Turn the music down while the countdown ticks.
  function duck(on) {
    if (ctx) music.gain.setTargetAtTime(on ? 0.12 : 0.5, ctx.currentTime, 0.2);
  }
  function toggle() {
    enabled = !enabled;
    localStorage.setItem("fibs-sound", enabled ? "on" : "off");
    unlock();
    if (master) master.gain.setTargetAtTime(enabled ? 0.6 : 0, ctx.currentTime, 0.05);
    listeners.forEach((fn) => fn());
    return enabled;
  }

  // Countdown tick; at 0 a "time's up" horn.
  function tick(n) {
    if (!live()) return;
    const t = ctx.currentTime;
    if (n === 0) { tone(196, t, 0.7, "sawtooth", 0.12); tone(247, t, 0.7, "sawtooth", 0.1); return; }
    tone(n <= 3 ? 1760 : 1180, t, 0.07, "square", n <= 3 ? 0.14 : 0.07);
  }
  function pop() {
    if (!live()) return;
    const t = ctx.currentTime, o = tone(380, t, 0.18, "triangle", 0.25);
    o.frequency.exponentialRampToValueAtTime(900, t + 0.1);
  }
  function stamp() {
    if (!live()) return;
    const t = ctx.currentTime;
    kick(t, 0.6, master);
    hiss(t, 0.08, 0.15, 2000, master);
  }
  function ding() {
    if (!live()) return;
    const t = ctx.currentTime;
    tone(1318.5, t, 1.4, "sine", 0.28);
    tone(1975.5, t, 1.0, "sine", 0.14);
    tone(2637, t, 0.6, "sine", 0.07);
  }
  function join() {
    if (!live()) return;
    const t = ctx.currentTime;
    tone(660, t, 0.12, "triangle", 0.22);
    tone(990, t + 0.08, 0.2, "triangle", 0.22);
  }
  function drumroll(seconds) {
    if (!live()) return;
    const t = ctx.currentTime, n = Math.floor(seconds / 0.045);
    for (let i = 0; i < n; i++) hiss(t + i * 0.045, 0.04, 0.04 + 0.22 * (i / n), 2500, master);
  }
  function fanfare() {
    if (!live()) return;
    const t = ctx.currentTime;
    [60, 64, 67, 72].forEach((m, i) => tone(mtof(m + 12), t + i * 0.13, 0.3, "triangle", 0.25));
    [60, 64, 67, 72, 76].forEach((m) => { tone(mtof(m), t + 0.55, 1.8, "sawtooth", 0.035, master, 0.05); tone(mtof(m + 12), t + 0.55, 1.8, "triangle", 0.08); });
    kick(t + 0.55, 0.8, master);
  }

  return {
    setMode, duck, toggle, unlock, tick, pop, stamp, ding, join, drumroll, fanfare,
    enabled: () => enabled, ready, onchange: (fn) => listeners.push(fn)
  };
})();
