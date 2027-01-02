// Joins the slideshow (docs/cast/stage.js) to the Android TV app. Slideshow.kt
// calls `veyra`, and `Android` is its side of it.
"use strict";

const music = { time: 0, at: 0, playing: false };
const stage = new Stage({
  time: () => music.time + (music.playing ? (performance.now() - music.at) / 1000 : 0),
  playing: () => music.playing,
  wantPhotos: (count) => Android.wantPhotos(count),
});

// The playing song's levels, which arrive a little before they're heard.
const HZ = 40;
let levels = null;

const veyra = {
  settings: (s) => stage.configure(s),
  song(song) {
    levels = { id: song.id, hz: HZ, bands: new Uint8Array((Math.max(60, song.duration || 600) + 30) * HZ * 3) };
    stage.learn(song.id, { levels });
    stage.play(song.id, song);
  },
  levels(id, index, base64) {
    if (!levels || levels.id !== id || index < 0) return;
    const bytes = Prism.bytesFrom(base64);
    const end = index * 3 + bytes.length;
    if (end <= levels.bands.length) levels.bands.set(bytes, index * 3);
  },
  lyrics: (id, lines) => stage.learn(id, { lyrics: lines, generated: false }),
  position(time, playing) { music.time = time; music.at = performance.now(); music.playing = playing; },
  photo: (url) => stage.addPhoto(url),
  clearPhotos: () => stage.clearPhotos(),
};
Android.ready();
