// Veyra on a Chromecast: plays the music with Google's player, and shows the
// photos, effects and lyrics the phone sends. Photos are kept in memory only
// and go when the cast ends.
"use strict";

const NAMESPACE = "urn:x-cast:au.com.sharpblue.veyra";

const context = cast.framework.CastReceiverContext.getInstance();
const player = context.getPlayerManager();
player.setMediaElement(document.getElementById("audio"));

function say(message) { context.sendCustomMessage(NAMESPACE, undefined, message); }

const parts = new Parts();
const stage = new Stage({
  time: () => player.getCurrentTimeSec(),
  playing: () => player.getPlayerState() === cast.framework.messages.PlayerState.PLAYING,
  wantPhotos: (count) => say({ type: "wantPhotos", count }),
});

function receive(message) {
  switch (message.type) {
    case "part": {
      const whole = parts.add(message);
      if (whole) receive(whole);
      break;
    }
    case "settings":
      stage.configure(message);
      break;
    case "song": {
      const facts = {};
      if (message.bands) facts.levels = { hz: message.hz, bands: bytesFrom(message.bands) };
      if (Array.isArray(message.lyrics)) { facts.lyrics = message.lyrics; facts.generated = !!message.generated; }
      stage.learn(message.id, facts);
      break;
    }
    case "photo":
      stage.addPhoto("data:image/jpeg;base64," + message.jpeg);
      break;
  }
}

function songChanged() {
  const media = player.getMediaInformation();
  if (!media) return;
  const about = media.metadata || {};
  stage.play(media.customData ? media.customData.songId : null, { title: about.title, artist: about.artist, album: about.albumName });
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
context.addEventListener(cast.framework.system.EventType.READY, () => { stage.asked = -Infinity; });
context.addEventListener(cast.framework.system.EventType.SENDER_CONNECTED, () => { stage.asked = -Infinity; say({ type: "ready" }); });

const options = new cast.framework.CastReceiverOptions();
options.customNamespaces = { [NAMESPACE]: cast.framework.system.MessageType.JSON };
context.start(options);
