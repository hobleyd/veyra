// What a TV shows while music plays: photos with effects (prism/web), lyrics,
// and the song's name as it starts. The Chromecast page (receiver.js) and the
// Android TV app (android/app/src/main/assets/slideshow/tv.js) each feed one of
// these.
"use strict";

class Stage {
  // `source`: {time(), playing()} of the music, and wantPhotos(count).
  constructor(source) {
    this.songs = new Map();   // what's known of each song: levels, lyrics
    this.songId = null;
    this.showsLyrics = true;
    this.line = null;
    // (Without WebGL there are no effects, but the lyrics and the song's name
    // still work.)
    this.slideshow = new Prism.Slideshow(Stage.element("show"), {
      time: source.time, playing: source.playing, wantPhotos: source.wantPhotos,
      frame: (at) => this.showLyric(at),
    });
  }

  static element(id) { return document.getElementById(id); }

  configure(s) {
    this.showsLyrics = s.lyrics !== false;
    this.slideshow.configure(s);
  }

  // Adds to what's known of a song: {levels: {hz, bands}, lyrics, generated}.
  learn(id, facts) {
    const known = Object.assign({ lyrics: [], generated: false, levels: null }, this.songs.get(id), facts);
    this.songs.delete(id);
    this.songs.set(id, known);
    while (this.songs.size > 16) this.songs.delete(this.songs.keys().next().value);
    if (id === this.songId && facts.levels) this.slideshow.use(known.levels);
  }

  // The song that's playing now.
  play(id, about) {
    if (id === this.songId) return;
    this.songId = id;
    const song = this.songs.get(id);
    this.slideshow.use(song ? song.levels : null);
    Stage.element("title").textContent = about.title || "";
    Stage.element("artist").textContent = [about.artist, about.album].filter(Boolean).join(" · ");
    const label = Stage.element("song");
    label.classList.remove("shown");
    void label.offsetWidth; // (restarts its animation)
    label.classList.add("shown");
  }

  addPhoto(url) { this.slideshow.addPhoto(url); }
  clearPhotos() { this.slideshow.clearPhotos(); }
  askAgain() { this.slideshow.askAgain(); }

  showLyric(at) {
    const song = this.songs.get(this.songId);
    const line = this.showsLyrics && song ? Prism.lyricAt(at, song.lyrics) : null;
    if (line === this.line) return;
    this.line = line;
    if (line) {
      Stage.element("line").textContent = line.text;
      Stage.element("generated").hidden = !song.generated;
    }
    Stage.element("lyric").classList.toggle("shown", line !== null);
  }
}
