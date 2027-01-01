// Veyra on a Chromecast: plays the music with Google's player, and shows the
// photos, effects and lyrics the phone sends. Photos are kept in memory only
// and go when the cast ends.
"use strict";

const NAMESPACE = "urn:x-cast:au.com.sharpblue.veyra";
const PHOTOS_KEPT = 8;
const PHOTOS_WANTED = 3;

const context = cast.framework.CastReceiverContext.getInstance();
const player = context.getPlayerManager();
player.setMediaElement(document.getElementById("audio"));

const byId = (id) => document.getElementById(id);
const parts = new Parts();
const songs = new Map();   // what the phone knows of each song: levels, lyrics
let songId = null;
let showsLyrics = true;

// Photos as <img>s, oldest first. Ones not shown yet come before repeats.
const photos = [];
let unseen = 0;
let turn = 0;
let asked = -Infinity;

let renderer = null;
let show = null;
try {
  renderer = new Renderer(byId("show"));
  renderer.resize(1280, 720);
  show = new Show(renderer.picture(null));
} catch (e) {
  // An old Chromecast without WebGL 2 still plays the music.
  console.error("Veyra: no effects:", e);
}

function say(message) { context.sendCustomMessage(NAMESPACE, undefined, message); }

// Asks for photos until a few are waiting. Asks again after a while, in case
// the phone was asleep.
function askForPhotos() {
  if (!show || unseen >= PHOTOS_WANTED || performance.now() - asked < 8000) return;
  asked = performance.now();
  say({ type: "wantPhotos", count: PHOTOS_WANTED - unseen });
}

function addPhoto(base64) {
  const image = new Image();
  image.onload = () => {
    photos.push(image);
    unseen += 1;
    if (photos.length > PHOTOS_KEPT) { photos.shift(); unseen = Math.min(unseen, PHOTOS_KEPT); }
  };
  image.src = "data:image/jpeg;base64," + base64;
}

function nextPhoto() {
  if (photos.length === 0) return null;
  if (unseen > 0) { const image = photos[photos.length - unseen]; unseen -= 1; return image; }
  turn = (turn + 1) % photos.length;
  return photos[turn];
}

function receive(message) {
  switch (message.type) {
    case "part": {
      const whole = parts.add(message);
      if (whole) receive(whole);
      break;
    }
    case "settings":
      showsLyrics = message.lyrics !== false;
      if (show) {
        show.configure({
          effect: String(message.effect),
          intensity: Math.min(1, Math.max(0, Number(message.intensity) || 0)),
          seconds: Math.min(600, Math.max(3, Number(message.seconds) || 10)),
        });
      }
      break;
    case "song": {
      const known = Object.assign({ lyrics: [], generated: false, levels: null }, songs.get(message.id));
      if (message.bands) known.levels = { hz: message.hz, bands: Uint8Array.from(atob(message.bands), (c) => c.charCodeAt(0)) };
      if (Array.isArray(message.lyrics)) { known.lyrics = message.lyrics; known.generated = !!message.generated; }
      songs.delete(message.id);
      songs.set(message.id, known);
      while (songs.size > 16) songs.delete(songs.keys().next().value);
      if (message.id === songId && show) show.motion.use(known.levels);
      break;
    }
    case "photo":
      addPhoto(message.jpeg);
      break;
  }
}

function songChanged() {
  const media = player.getMediaInformation();
  const id = media && media.customData ? media.customData.songId : null;
  if (!media || id === songId) return;
  songId = id;
  const song = songs.get(id);
  if (show) show.motion.use(song ? song.levels : null);
  const about = media.metadata || {};
  byId("title").textContent = about.title || "";
  byId("artist").textContent = [about.artist, about.albumName].filter(Boolean).join(" · ");
  const label = byId("song");
  label.classList.remove("shown");
  void label.offsetWidth; // (restarts its animation)
  label.classList.add("shown");
}

// The player's clock moves in steps; this runs smoothly between them.
const time = { last: 0, at: 0 };
function songTime(now, playing) {
  const reported = player.getCurrentTimeSec() || 0;
  const guess = time.last + (playing ? (now - time.at) / 1000 : 0);
  time.last = Math.abs(reported - guess) > 0.25 ? reported : guess + (reported - guess) * 0.05;
  time.at = now;
  return time.last;
}

let lineShown = null;
function showLyric(at) {
  const song = songs.get(songId);
  const line = showsLyrics && song ? lyricAt(at, song.lyrics) : null;
  if (line === lineShown) return;
  lineShown = line;
  if (line) {
    byId("line").textContent = line.text;
    byId("generated").hidden = !song.generated;
  }
  byId("lyric").classList.toggle("shown", line !== null);
}

// Draws smaller if this Chromecast can't keep up.
const sizes = [[1280, 720], [960, 540], [640, 360]];
let size = 0;
let slow = 0;
let before = null;
function frame(now) {
  requestAnimationFrame(frame);
  const elapsed = before === null ? 0 : (now - before) / 1000;
  before = now;
  const playing = player.getPlayerState() === cast.framework.messages.PlayerState.PLAYING;
  const at = songTime(now, playing);
  showLyric(at);
  if (!show) return;
  slow = Math.max(0, slow + (elapsed > 0.04 ? 1 : -0.5));
  if (slow > 45 && size < sizes.length - 1) {
    size += 1;
    slow = 0;
    renderer.resize(sizes[size][0], sizes[size][1]);
  }
  if (!show.next) {
    const image = nextPhoto();
    if (image) show.offer(renderer.picture(image));
  }
  askForPhotos();
  const gone = show.advance(at, Math.min(0.1, elapsed), playing);
  if (gone) renderer.free(gone);
  renderer.draw(show.uniforms(16 / 9), show.current.picture, show.next ? show.next.picture : null);
}

const events = cast.framework.events;
player.addEventListener([events.EventType.PLAYER_LOAD_COMPLETE, events.EventType.MEDIA_STATUS], songChanged);
context.addCustomMessageListener(NAMESPACE, (event) => {
  try {
    receive(typeof event.data === "string" ? JSON.parse(event.data) : event.data);
  } catch (e) {
    console.error("Veyra: bad message:", e);
  }
});
context.addEventListener(cast.framework.system.EventType.READY, () => { asked = -Infinity; });
context.addEventListener(cast.framework.system.EventType.SENDER_CONNECTED, () => { asked = -Infinity; say({ type: "ready" }); });

const options = new cast.framework.CastReceiverOptions();
options.customNamespaces = { [NAMESPACE]: cast.framework.system.MessageType.JSON };
context.start(options);
requestAnimationFrame(frame);
