// Tests the Chromecast page's rules: node --test tools/cast_test.js
"use strict";
const test = require("node:test");
const assert = require("node:assert");
const { LOOKS, MusicMotion, SquareShuffle, EchoSwirl, Show, Parts, lyricAt, lookForNextPhoto } = require("../docs/cast/logic.js");

// A song with a kick every `gap` seconds, as the engine measures it.
function kicks(gap, seconds, hz = 40) {
  const bands = new Uint8Array(seconds * hz * 3);
  for (let i = 0; i < seconds * hz; i++) bands.set([(i / hz) % gap < 0.06 ? 160 : 55, 90, 60], i * 3);
  return { hz, bands };
}

test("finds the beats in measured levels, and again after a seek", () => {
  const motion = new MusicMotion();
  motion.use(kicks(0.5, 60));
  let beats = 0;
  for (let t = 0; t < 10; t += 1 / 60) if (motion.advance(t, 1 / 60, true)) beats++;
  assert.ok(Math.abs(beats - 20) <= 1, `${beats} beats`);
  beats = 0;
  for (let t = 40; t < 50; t += 1 / 60) if (motion.advance(t, 1 / 60, true)) beats++;
  assert.ok(Math.abs(beats - 20) <= 1, `${beats} beats after a seek`);
});

test("never pulses more than three times a second", () => {
  const motion = new MusicMotion();
  motion.use(kicks(0.1, 20));
  let beats = 0;
  for (let t = 0; t < 10; t += 1 / 60) if (motion.advance(t, 1 / 60, true)) beats++;
  assert.ok(beats <= 30);
});

test("copes past the end of the levels, and without any", () => {
  const motion = new MusicMotion();
  motion.use(kicks(0.5, 2));
  for (const t of [0, 1.9, 2.5, 100]) motion.advance(t, 0.1, true);
  motion.use(null);
  motion.advance(3, 0.1, true);
  assert.ok(Number.isFinite(motion.phase) && Number.isFinite(motion.bass.value));
});

test("echoes ends upright in time whatever the beat", () => {
  for (const hold of [5, 10, 20, 30, 60]) {
    for (const gap of [0, 21, 30, 40, 55]) {
      const swirl = new EchoSwirl(1);
      let frame = 0;
      while ((frame / 60 < hold || !swirl.isFinished) && frame < 7200) {
        swirl.advance(1 / 60, gap > 0 && frame % gap === 0, 0.5, hold, 0.7, true);
        frame++;
      }
      assert.ok(frame / 60 < hold + 2, `${hold} s, beat every ${gap}: ${frame / 60}`);
      assert.ok(swirl.position >= 8 && swirl.position % 8 === 0);
    }
  }
});

test("squares mix up and come back", () => {
  const squares = new SquareShuffle();
  let furthest = 0, whole = 0, was = true;
  for (let i = 0; i < 1800; i++) {
    squares.advance(1 / 60, i % 30 === 0, true, 6);
    furthest = Math.max(furthest, squares.position);
    if (squares.isWhole && !was) whole++;
    was = squares.isWhole;
  }
  assert.strictEqual(furthest, 6);
  assert.ok(whole >= 2);
});

test("photos change, and only when the effect has put them back", () => {
  for (const effect of LOOKS) {
    const show = new Show({ aspect: 1 });
    show.configure({ effect, intensity: 0.7, seconds: 5 });
    show.motion.use(kicks(0.5, 60));
    let changes = 0;
    for (let i = 0; i < 60 * 40; i++) {
      if (!show.next) show.offer({ aspect: 1.5, n: i });
      const settled = show.current.isSettled || !show.clock.hasStarted;
      const fadedBefore = show.clock.fade;
      if (show.advance(i / 60, 1 / 60, true)) changes++;
      if (fadedBefore === 0 && show.clock.fading) assert.ok(settled || show.current.isSettled);
      for (const v of Object.values(show.uniforms(16 / 9))) assert.ok(Number.isFinite(v));
    }
    assert.ok(changes >= 3, `${effect}: ${changes} changes`);
  }
});

test("surprise never repeats a look", () => {
  for (const look of LOOKS) for (let i = 0; i < 20; i++) assert.notStrictEqual(lookForNextPhoto("surprise", look), look);
});

test("lyrics", () => {
  const lines = [{ time: 5, text: "One" }, { time: 8, text: "" }, { time: 12, text: "Two" }];
  assert.strictEqual(lyricAt(4, lines), null);
  assert.strictEqual(lyricAt(6, lines).text, "One");
  assert.strictEqual(lyricAt(9, lines), null);
  assert.strictEqual(lyricAt(23, lines), null);
});

test("parts go back together in any order, and bad ones are ignored", () => {
  const parts = new Parts();
  const text = JSON.stringify({ type: "photo", jpeg: "abc" });
  assert.strictEqual(parts.add({ id: 1, i: 1, n: 2, d: text.slice(9) }), null);
  assert.strictEqual(parts.add({ id: 2, i: 5, n: 2, d: "x" }), null);
  assert.strictEqual(parts.add({ id: 2, i: 0, n: 1e9, d: "x" }), null);
  assert.deepStrictEqual(parts.add({ id: 1, i: 0, n: 2, d: text.slice(0, 9) }), { type: "photo", jpeg: "abc" });
});
