// What a TV shows while music plays: photos with effects, lyrics, and the
// song's name as it starts. The Chromecast page (receiver.js) and the Android
// TV app (android/app/src/main/assets/slideshow/tv.js) each feed one of these.
"use strict";

const PHOTOS_KEPT = 8;
const PHOTOS_WANTED = 3;

class Stage {
  // `source`: {time(), playing()} of the music, and wantPhotos(count).
  constructor(source) {
    this.source = source;
    this.songs = new Map();   // what's known of each song: levels, lyrics
    this.songId = null;
    this.showsLyrics = true;
    // Photos as <img>s, oldest first. Ones not shown yet come before repeats.
    this.photos = [];
    this.unseen = 0;
    this.turn = 0;
    this.asked = -Infinity;
    this.clock = { last: 0, at: 0 };
    this.line = null;
    // Drawn smaller if this TV can't keep up.
    this.size = 0;
    this.slow = 0;
    this.before = null;
    try {
      this.renderer = new Renderer(Stage.element("show"));
      this.renderer.resize(...Stage.SIZES[0]);
      this.show = new Show(this.renderer.picture(null));
    } catch (e) {
      // No WebGL 2: lyrics and the song's name still work.
      console.error("Veyra: no effects:", e);
      this.show = null;
    }
    requestAnimationFrame((now) => this.frame(now));
  }

  static element(id) { return document.getElementById(id); }

  configure(s) {
    this.showsLyrics = s.lyrics !== false;
    if (!this.show) return;
    this.show.configure({
      effect: String(s.effect),
      intensity: Math.min(1, Math.max(0, Number(s.intensity) || 0)),
      seconds: Math.min(600, Math.max(3, Number(s.seconds) || 10)),
    });
  }

  // Adds to what's known of a song: {levels: {hz, bands}, lyrics, generated}.
  learn(id, facts) {
    const known = Object.assign({ lyrics: [], generated: false, levels: null }, this.songs.get(id), facts);
    this.songs.delete(id);
    this.songs.set(id, known);
    while (this.songs.size > 16) this.songs.delete(this.songs.keys().next().value);
    if (id === this.songId && facts.levels && this.show) this.show.motion.use(known.levels);
  }

  // The song that's playing now.
  play(id, about) {
    if (id === this.songId) return;
    this.songId = id;
    const song = this.songs.get(id);
    if (this.show) this.show.motion.use(song ? song.levels : null);
    Stage.element("title").textContent = about.title || "";
    Stage.element("artist").textContent = [about.artist, about.album].filter(Boolean).join(" · ");
    const label = Stage.element("song");
    label.classList.remove("shown");
    void label.offsetWidth; // (restarts its animation)
    label.classList.add("shown");
  }

  addPhoto(url) {
    const image = new Image();
    image.onload = () => {
      this.photos.push(image);
      this.unseen += 1;
      if (this.photos.length > PHOTOS_KEPT) { this.photos.shift(); this.unseen = Math.min(this.unseen, PHOTOS_KEPT); }
    };
    image.src = url;
  }

  // Forgets the photos it has: they're to come from somewhere else now.
  clearPhotos() { this.photos = []; this.unseen = 0; this.asked = -Infinity; }

  nextPhoto() {
    if (this.photos.length === 0) return null;
    if (this.unseen > 0) { const image = this.photos[this.photos.length - this.unseen]; this.unseen -= 1; return image; }
    this.turn = (this.turn + 1) % this.photos.length;
    return this.photos[this.turn];
  }

  // Asks for photos until a few are waiting. Asks again after a while, in
  // case the other end was asleep.
  askForPhotos(now) {
    if (this.unseen >= PHOTOS_WANTED || now - this.asked < 8000) return;
    this.asked = now;
    this.source.wantPhotos(PHOTOS_WANTED - this.unseen);
  }

  // The player's clock moves in steps; this runs smoothly between them.
  songTime(now, playing) {
    const clock = this.clock;
    const reported = this.source.time() || 0;
    const guess = clock.last + (playing ? (now - clock.at) / 1000 : 0);
    clock.last = Math.abs(reported - guess) > 0.25 ? reported : guess + (reported - guess) * 0.05;
    clock.at = now;
    return clock.last;
  }

  showLyric(at) {
    const song = this.songs.get(this.songId);
    const line = this.showsLyrics && song ? lyricAt(at, song.lyrics) : null;
    if (line === this.line) return;
    this.line = line;
    if (line) {
      Stage.element("line").textContent = line.text;
      Stage.element("generated").hidden = !song.generated;
    }
    Stage.element("lyric").classList.toggle("shown", line !== null);
  }

  frame(now) {
    requestAnimationFrame((next) => this.frame(next));
    const elapsed = this.before === null ? 0 : (now - this.before) / 1000;
    this.before = now;
    const playing = this.source.playing();
    const at = this.songTime(now, playing);
    this.showLyric(at);
    const { show, renderer } = this;
    if (!show) return;
    this.slow = Math.max(0, this.slow + (elapsed > 0.04 ? 1 : -0.5));
    if (this.slow > 45 && this.size < Stage.SIZES.length - 1) {
      this.size += 1;
      this.slow = 0;
      renderer.resize(...Stage.SIZES[this.size]);
    }
    if (!show.next) {
      const image = this.nextPhoto();
      if (image) show.offer(renderer.picture(image));
    }
    this.askForPhotos(now);
    const gone = show.advance(at, Math.min(0.1, elapsed), playing);
    if (gone) renderer.free(gone);
    renderer.draw(show.uniforms(16 / 9), show.current.picture, show.next ? show.next.picture : null);
  }
}
Stage.SIZES = [[1280, 720], [960, 540], [640, 360]];

const bytesFrom = (base64) => Uint8Array.from(atob(base64), (c) => c.charCodeAt(0));
