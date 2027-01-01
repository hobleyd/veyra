// The slideshow's rules on the TV: the same as the app's (MusicAnalysis.swift,
// Slideshow.swift and LyricTiming.swift in App/Visualizer), which explain
// them. No browser features, so tools/cast_test.js can run it in Node.
"use strict";

// In the order Visualizer.metal numbers them.
const LOOKS = ["kaleidoscope", "liquid", "tunnel", "echoes", "prism", "acid", "squares"];

function lookForNextPhoto(chosen, showing) {
  if (LOOKS.includes(chosen)) return chosen;
  const others = LOOKS.filter((l) => l !== showing);
  return others[Math.floor(Math.random() * others.length)];
}

class BeatDetector {
  constructor() { this.average = 0; this.last = 0; this.lastTime = null; this.lastBeat = -Infinity; }
  isBeat(bass, time) {
    const { last, lastTime, average } = this;
    this.last = bass;
    this.lastTime = time;
    if (lastTime === null) { this.average = bass; return false; }
    this.average += (bass - average) * (1 - Math.exp(-Math.max(0, time - lastTime)));
    // At most three a second: beats drive pulses, and faster flashing can
    // trigger photosensitive seizures.
    if (!(bass > 0.01 && bass > last && bass > average * 1.25 && time - this.lastBeat >= 0.34)) return false;
    this.lastBeat = time;
    return true;
  }
}

class Envelope {
  constructor() { this.value = 0; this.loudest = 0.02; }
  advance(level, dt) {
    this.loudest = Math.max(level, 0.02, this.loudest * Math.exp(-dt / 10));
    const target = Math.min(1, level / this.loudest);
    this.value += (target - this.value) * (1 - Math.exp(-dt / (target > this.value ? 0.04 : 0.28)));
  }
}

// The music's motion, read from levels the phone measured beforehand rather
// than heard, so it's in step by the song's own clock.
class MusicMotion {
  constructor() {
    this.bass = new Envelope(); this.mid = new Envelope(); this.treble = new Envelope();
    this.beat = 0; this.phase = 0;
    this.use(null);
  }
  // `song`: {hz, bands: Uint8Array of bass, middle, treble}, or null if unknown.
  use(song) { this.song = song; this.index = null; this.detector = new BeatDetector(); }
  advance(songTime, dt, playing) {
    let landed = false;
    let level = [0, 0, 0];
    if (playing && this.song) {
      const count = Math.floor(this.song.bands.length / 3);
      const now = Math.min(count - 1, Math.floor(songTime * this.song.hz));
      const at = (i, band) => Math.pow(this.song.bands[i * 3 + band] / 255, 2);
      // A seek (or the first look): start listening afresh from here.
      if (this.index === null || now < this.index - 2 || now > this.index + this.song.hz) {
        this.detector = new BeatDetector();
        this.index = now - 1;
      }
      for (let i = Math.max(0, this.index + 1); i <= now; i++) {
        if (this.detector.isBeat(at(i, 0), i / this.song.hz)) landed = true;
      }
      this.index = Math.max(this.index, now);
      if (now >= 0 && count > 0) level = [at(now, 0), at(now, 1), at(now, 2)];
    } else if (playing) {
      // Not measured (not on the phone): a gentle sway instead.
      level = [0.01, 0.01, 0.005];
    }
    this.bass.advance(level[0], dt);
    this.mid.advance(level[1], dt);
    this.treble.advance(level[2], dt);
    this.beat = landed ? 1 : this.beat * Math.exp(-dt / 0.18);
    this.phase += dt * (0.08 + 0.5 * this.mid.value + 0.4 * this.bass.value);
    return landed;
  }
}

const randomInt = (n) => Math.floor(Math.random() * n);

class SquareShuffle {
  constructor() { this.position = 0; this.seed = randomInt(100); this.target = 0; this.returning = false; this.waited = 0; }
  get isWhole() { return this.position === 0 && this.target === 0; }
  advance(dt, beat, playing, moves) {
    if (this.position !== this.target) {
      const step = dt / 0.32;
      this.position = this.position < this.target
        ? Math.min(this.target, this.position + step) : Math.max(this.target, this.position - step);
      if (this.isWhole) { this.returning = false; this.waited = 0; this.seed = randomInt(100); }
      return;
    }
    if (!playing) return;
    this.waited += dt;
    const rest = this.target === 0 ? 1.5 : 0;
    if (this.target === 0 && (moves <= 0 || this.waited < rest)) return;
    if (!beat && this.waited < rest + 0.5) return;
    if (this.target >= moves) this.returning = true;
    this.target += this.returning ? -1 : 1;
    this.waited = 0;
  }
}

const BEATS_PER_CYCLE = 8;

class EchoSwirl {
  constructor(direction) {
    this.direction = direction || (Math.random() < 0.5 ? 1 : -1);
    this.seed = randomInt(16);
    this.position = 0; this.positionBefore = 0; this.drift = 0; this.isFinished = false;
    this.target = 0; this.elapsed = 0; this.waited = 0; this.beatGap = 0.5; this.sinceBeat = 0;
  }
  advance(dt, beat, pulse, hold, strength, playing) {
    this.positionBefore = this.position;
    this.drift = 0;
    if (this.position < this.target) {
      const length = Math.min(0.8, Math.max(0.3, this.beatGap * 0.85));
      this.position = Math.min(this.target, this.position + dt / length * Math.max(1, this.target - this.position));
    }
    const upright = this.position === this.target && this.target % BEATS_PER_CYCLE === 0;
    if (upright && this.target > 0) this.isFinished = true;
    if (!playing) return;
    this.elapsed += dt; this.waited += dt; this.sinceBeat += dt;
    if (beat) {
      if (this.sinceBeat < 1.05) this.beatGap = this.sinceBeat;
      this.sinceBeat = 0;
    }
    const left = hold - 0.5 - this.elapsed;
    if (left > 0 || !upright) this.drift = this.direction * dt * strength * (0.6 + 3.5 * pulse);
    if (strength < 0.2 && this.target % BEATS_PER_CYCLE === 0) { this.isFinished = true; return; }
    const toGo = BEATS_PER_CYCLE - this.target % BEATS_PER_CYCLE;
    if (this.target > 0 && toGo === BEATS_PER_CYCLE && left < toGo * this.beatGap * 1.1) return;
    if (!beat && this.waited < Math.min(1.05, Math.max(0.34, left / toGo))) return;
    this.waited = 0;
    this.target += 1;
    this.isFinished = false;
  }
}

class SlideClock {
  constructor() { this.fade = 0; this.fading = false; this.shown = Infinity; }
  get hasStarted() { return this.shown !== Infinity; }
  // Returns "started", "finished" or null.
  advance(dt, hold, beat, playing, nextReady) {
    if (this.fading) {
      this.fade = Math.min(1, this.fade + dt / 1.5);
      if (this.fade < 1) return null;
      this.fading = false; this.fade = 0; this.shown = 0;
      return "finished";
    }
    if (playing) this.shown += dt;
    const due = playing && (this.shown >= hold + 2 || (this.shown >= hold && beat));
    if (!nextReady || (this.hasStarted && !due)) return null;
    this.fading = true;
    return "started";
  }
}

// One photo on show: its picture, its effect and how far that has got.
class Slide {
  constructor(picture, effect) { this.picture = picture; this.age = 0; this.setEffect(effect); }
  setEffect(effect) { this.effect = effect; this.squares = new SquareShuffle(); this.swirl = new EchoSwirl(); }
  get isSettled() {
    return this.effect === "squares" ? this.squares.isWhole : this.effect === "echoes" ? this.swirl.isFinished : true;
  }
}

// Everything that moves. `advance` once a frame, then draw `uniforms()`.
class Show {
  constructor(blank) {
    this.settings = { effect: "surprise", intensity: 0.7, seconds: 10 };
    this.motion = new MusicMotion();
    this.clock = new SlideClock();
    this.current = new Slide(blank, lookForNextPhoto("surprise"));
    this.next = null;
  }
  configure(settings) {
    const changed = settings.effect !== this.settings.effect;
    this.settings = Object.assign({}, this.settings, settings);
    if (!changed) return;
    this.current.setEffect(lookForNextPhoto(this.settings.effect, this.current.effect));
    if (this.next) this.next.setEffect(lookForNextPhoto(this.settings.effect, this.current.effect));
  }
  offer(picture) { this.next = new Slide(picture, lookForNextPhoto(this.settings.effect, this.current.effect)); }
  // Returns the picture that has gone, if one has, so it can be freed.
  advance(songTime, dt, playing) {
    const { intensity, seconds } = this.settings;
    const beat = this.motion.advance(songTime, dt, playing);
    if (this.clock.hasStarted && this.clock.fade === 0) {
      if (this.current.effect === "squares") this.current.squares.advance(dt, beat, playing, Math.ceil(intensity * 6));
      if (this.current.effect === "echoes") this.current.swirl.advance(dt, beat, this.motion.beat, seconds, intensity, playing);
    }
    const ready = this.next !== null && (this.current.isSettled || !this.clock.hasStarted);
    const event = this.clock.advance(dt, seconds, beat, playing, ready);
    this.current.age += dt;
    if (this.clock.fade > 0 && this.next) this.next.age += dt;
    if (event !== "finished" || !this.next) return null;
    const gone = this.current.picture;
    this.current = this.next;
    this.next = null;
    return gone;
  }
  uniforms(viewAspect) {
    const { current, next, motion } = this;
    const look = (slide) => LOOKS.indexOf(slide.effect);
    return {
      phase: motion.phase, viewAspect, fade: next ? this.clock.fade : 0,
      aspectA: current.picture.aspect, aspectB: next ? next.picture.aspect : 1,
      effectA: look(current), effectB: next ? look(next) : 0,
      ageA: current.age, ageB: next ? next.age : 0,
      bass: motion.bass.value, mid: motion.mid.value, treble: motion.treble.value, beat: motion.beat,
      intensity: this.settings.intensity,
      squares: current.squares.position, squaresSeed: current.squares.seed,
      swirl: current.swirl.position, swirlBefore: current.swirl.positionBefore, swirlSeed: current.swirl.seed,
      swirlDrift: current.swirl.drift, swirlDirection: current.swirl.direction,
    };
  }
}

// The line to show, or null.
function lyricAt(time, lines) {
  let line = null;
  for (const l of lines) { if (l.time <= time) line = l; else break; }
  return line && line.text && time - line.time <= 10 ? line : null;
}

// Puts messages back together: Cast limits each to 64 KB, so the phone sends
// big ones (photos) in parts, {id, i, n, d}.
class Parts {
  constructor() { this.waiting = new Map(); }
  // The whole message, once its last part is in.
  add(part) {
    const { id, i, n, d } = part;
    if (!Number.isInteger(n) || n < 1 || n > 400 || !Number.isInteger(i) || i < 0 || i >= n || typeof d !== "string") return null;
    let parts = this.waiting.get(id);
    if (!parts) {
      parts = new Map();
      this.waiting.set(id, parts);
      // One that never finishes (the phone went away) is dropped in time.
      if (this.waiting.size > 6) this.waiting.delete(this.waiting.keys().next().value);
    }
    parts.set(i, d);
    if (parts.size < n) return null;
    this.waiting.delete(id);
    return JSON.parse(Array.from({ length: n }, (_, k) => parts.get(k)).join(""));
  }
}

if (typeof module !== "undefined") {
  module.exports = { LOOKS, BeatDetector, MusicMotion, SquareShuffle, EchoSwirl, SlideClock, Show, Parts, lyricAt, lookForNextPhoto };
}
