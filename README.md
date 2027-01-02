# Veyra

An iPhone music player for your own AirSonic server, with the music synced to the phone so it
plays anywhere, including in the car through CarPlay. There's an Android TV version too.

- **Sync what you choose.** Albums, artists, playlists and smart lists from the server, each with
  one Sync button. Veyra downloads them, keeps them up to date, and deletes songs once nothing you
  sync includes them.
- **Syncs in the background.** The Sync button shows how far its item has got. A sync you start
  keeps going when you leave Veyra or lock the phone, with its progress in the Dynamic Island and
  on the Lock Screen.
- **Smart lists.** The 60s through the 2010s, Recently added, Most played and Starred are there
  from the start. You can make your own from genres (several at once, since tags vary),
  a range of years, and a size limit. Each one is looked up on the server again at every sync, so
  new music that fits arrives by itself. If more songs match than the limit, Veyra takes a
  sample, and the same songs stay in it from one sync to the next, so they aren't downloaded
  twice.
- **Every song as loud as the next.** Each synced song is measured once, the way broadcasters
  measure loudness (EBU R128). It then plays turned up or down to the same level (−16 LUFS),
  so a quiet 1970s master sits level with a loud modern one. Across a real 45-song sync the
  spread went from 10 dB to 0. A limiter catches the peaks of quiet songs that get turned up,
  so nothing clips. You can turn this off in Settings.
- **Waveforms.** Now Playing shows the whole song's waveform with what has played highlighted;
  drag along it to seek. Songs not yet measured (streamed) show a live waveform instead, and the
  mini player has a small live level meter.
- **Photo slideshow (experimental).** Your photos fill the screen while music plays, bent by
  psychedelic effects that follow the bass, middle and treble, and change on the beat. Open it from
  Now Playing, or have it open by itself when music starts (Settings → Photo Slideshow, which also
  picks the album, effect and strength). Tap it for controls. The photos can be the iPhone's, a
  [Jellyfin](https://jellyfin.org) server's, or both (see "Photos from Jellyfin"), or an
  [Immich](https://immich.app) server's, over https, with an API key that only needs asset.read,
  asset.view and album.read. **Match the song** picks photos taken the year the song came out, or
  photos of what the song's title and lyrics mention, taking turns with random ones: from Immich,
  by its smart search; from the iPhone, by the index the Phwoto app builds of what's in each
  photo (iOS doesn't let apps search the Photos library themselves).
- **Lyrics (experimental).** The slideshow shows each line as it's sung. Time-synced lyrics come from
  the song's own file or [LRCLIB](https://lrclib.net); failing that, the iPhone transcribes the
  downloaded song, marked auto-generated. Each song is done once and kept on the phone (the
  Subsonic API has no way to save lyrics on the server).
- **On the TV.** AirPlay sends the music anywhere AirPlay goes; mirror the iPhone to an Apple TV
  (Control Centre → Screen Mirroring) and the TV fills with the slideshow and lyrics while the
  phone keeps its controls. A Chromecast plays the music from the cast button in Now Playing, and
  shows the slideshow and lyrics too once Veyra's page is registered (see "Chromecast").
- **Android TV app.** A whole Veyra for Google TV and Android TV, used with the remote and without
  the phone: browsing, search, syncing, smart lists, and the slideshow with lyrics (see
  "Android TV").
- **Shuffle that doesn't repeat.** Playlists, smart lists, artists and the whole library play in
  random order, and every song plays once before any repeats. When a cycle finishes, the next
  one starts, and never with the song that just played. The engine remembers each cycle, so
  quitting the app or rebooting the phone doesn't reset it. Albums play in order.
- **Damaged files.** If a file on the server is corrupt, the Sync screen lists it and says how
  much of it plays. Once a day, sync downloads each damaged song again and keeps the new copy if
  more of it plays, so replacing a file on the server fixes it on the phone too. (The server
  can't say a file changed: a replacement keeps its id, and often its size and length.)
- **CarPlay.** Playlists, Smart lists, Albums and Artists tabs, covering everything on the phone.
  It works without signal, starts with nothing on the phone's screen, and has shuffle and repeat
  on Now Playing.
- **Plays offline first.** Synced songs play from the phone; anything else streams from the
  server. The lock screen, Control Centre, headphone and steering-wheel buttons all work. Plays
  are reported back to the server (queued while offline) so Most played stays right.
- **Moves between servers.** Point Veyra at another server and the next sync finds each playlist,
  album and artist there by name. A song that's the same file on both (title, format and exact
  size) keeps its download, its measurements and its lyrics. Anything it can't find, or finds
  twice, stays on the phone and is listed on the Sync screen.
- **Formats.** The original files by default (FLAC stays FLAC). Choose a lower download quality
  in Settings and AirSonic converts to MP3. Formats the iPhone can't play (Ogg, Opus, WMA…) are
  always converted.

## How it's built

    core/src/
      subsonic.rs, transport.rs   the server's API (HTTP behind a trait, so it can be faked)
      db/                         the phone's library in SQLite, with numbered migrations
      jellyfin.rs, immich.rs      photos for the slideshow, from a Jellyfin or Immich server
      song_words.rs               what to search Immich for, from a song's title and lyrics
      smart.rs                    smart lists
      sync.rs                     downloads, analysis pass, clean-up
      analysis/                   loudness + waveform (Apple's decoders, symphonia fallback)
      cycle.rs                    the rules for shuffle cycles
      api/                        what the app can call, one module per area
      ffi.rs                      the C function Swift calls
    App/
      Core/        Engine (the FFI), MusicService (typed API), models, settings, sync monitor
      Playback/    Player, PlayQueue (the queue's rules), AudioTap (levelling + metering)
      Visualizer/  the photo slideshow: photos, lyrics, drawing with Metal
      Cast/        playing to a Chromecast, and sending it the slideshow
      ViewModels/  the screens' logic
      Views/       SwiftUI screens
      CarPlay/     the CarPlay scene
    prism/         the slideshow's effects and rules, shared with Auralis (see "Prism")
    docs/cast/     the page a Chromecast shows: the same slideshow, in WebGL
    Tests/         XCTest: queue rules, view models (against a fake service), engine contract
    tools/         icon, install-to-iPhone, simulator, mock AirSonic server

The Swift app links the engine as a static library and talks to it through a single C function
(`vy_call(method, json)`, see `core/include/veyra_core.h` and `core/src/api/`), the same pattern
as kaiboard. On the Swift side only `EngineMusicService` makes those calls. Screens, view
models, the player and CarPlay depend on the `MusicService` protocol, so tests can give them a
fake. Tests run at three levels:
- `cargo test` covers the engine against a scripted fake server, generated audio and the EBU
  reference tone.
- XCTest covers the queue rules and the view models.
- A contract test drives the real engine through the typed Swift service.

Enter your AirSonic (or any Subsonic API 1.15.0) server address, username and password in
Settings. It signs in with Subsonic token
authentication. The password is kept in the Keychain and is readable after the phone's first
unlock, so CarPlay can sync and stream with the phone locked. It never goes over the wire.

## Building

You need Rust (via rustup) with the iOS targets, Xcode 26 or later, and XcodeGen:

    git submodule update --init                    # prism/, in a checkout without it
    rustup target add aarch64-apple-ios aarch64-apple-ios-sim
    brew install xcodegen
    xcodebuild -downloadComponent MetalToolchain   # once, for the slideshow's effects
    xcodegen generate
    open Veyra.xcodeproj

Xcode builds the engine itself in a build phase (`scripts/build-rust.sh`).

    cd core && cargo test        # the engine's tests (Rust)
    xcodebuild test -project Veyra.xcodeproj -scheme Veyra \
      -destination 'platform=iOS Simulator,name=iPhone 18 Pro'   # the app's tests (Swift)

To put it on your iPhone:

    tools/ios-device.sh                   # the one paired iPhone
    tools/ios-device.sh "<name or UDID>"

The script installs with `xcrun devicectl`, which installs over the existing app and keeps its
data. Never uninstall Veyra to reinstall it: that deletes every synced song.

## CarPlay

iOS shows an app in CarPlay only if it's signed with the `com.apple.developer.carplay-audio`
entitlement. Apple has granted it to the team as an **Audio** app, it's turned on for the App ID
`au.com.sharpblue.veyra`, and the **Veyra App Store** profile carries it.

- **Locally**, builds are signed with `App/VeyraCarPlay.entitlements` (`VEYRA_ENTITLEMENTS` in
  `project.yml`). `VEYRA_ENTITLEMENTS=Veyra tools/ios-device.sh` builds without CarPlay.
- **CI** checks the profile: when it carries the entitlement, the build is signed with
  `App/VeyraCarPlay.entitlements`, and when it doesn't (say a reissued profile lost it), with
  `App/Veyra.entitlements` plus a warning, so the build still goes through.
- **Renewing the profile** must keep CarPlay on the App ID, or TestFlight builds drop out of
  CarPlay. The CarPlay screens can also be tried in Xcode's CarPlay Simulator (I/O → External
  Displays → CarPlay).

## Chromecast

Out of the box Veyra uses Google's own player, so a Chromecast plays the music with its title and
cover. For the slideshow and lyrics it has to load Veyra's page (`docs/cast/`), which Google
requires to be registered:

1. Put `docs/cast/` and `prism/web/prism.js` together on an https address. This repository publishes it to
   <https://hobleyd.github.io/veyra/> with GitHub Pages (`.github/workflows/cast-page.yml`). In a
   fork, set Settings → Pages → Source to GitHub Actions.
2. Register at the [Google Cast SDK Developer Console](https://cast.google.com/publish) (US$5,
   once). Add a **Custom Receiver** with that address, and add your Chromecast by serial number.
   Restart the Chromecast after about 15 minutes. Until the receiver is published, it only works
   on devices added there.
3. Put the application ID it gives you in `VEYRA_CAST_APP_ID` in `project.yml`, then run
   `xcodegen generate` and build.

How it works: the TV streams the songs from the AirSonic server itself, so it must be able to
reach the server's address as it's set in Veyra, and that address, with its login token, is given
to the TV. It gets the next 30 songs, so it carries on while the iPhone is locked. Photos, lyrics
and each downloaded song's levels (measured beforehand, so the effects land on the beat) go from
the phone straight to the TV over Cast's encrypted connection. While the phone is locked the TV
goes round the last 8 photos it was sent. Loudness levelling doesn't apply on a Chromecast.

`node --test tools/cast_test.js` tests how the page reads the phone's messages; the slideshow
itself is Prism's.

## Prism

[Prism](https://github.com/hobleyd/prism) is the slideshow's effects, its timing, and the measuring
of songs' levels, which the iPhone app, the Chromecast page, the TV app and Auralis's web player
all use. It's a git submodule in `prism/`. Change it in its own repository, where its tests are,
then take the new version here:

    git -C prism pull origin main && git add prism

## Android TV

`android/` is Veyra for TVs and boxes with Google TV or Android TV (8.0 or later), including
Chromecast with Google TV. Older Chromecasts have no apps, so it can't go on those. Nothing has to
be registered or paid for; it's installed straight from your computer:

    tools/android-tv.sh <the TV's IP address>

The script says how to allow that on the TV. It installs over the old version and keeps its music.
Building needs Rust (via rustup), Android Studio, and from its SDK Manager Android 37.2 and an NDK.

It does what the iPhone app does, from the same engine, with these differences:

- **Slideshow pictures** are album covers, the photos on the TV, or those of your own Jellyfin
  (see "Photos from Jellyfin") or Immich server (Settings → Photo Slideshow), since a TV can't
  see the iPhone's photos. Match the song works as on the iPhone.
- **Lyrics** come from the song's file or LRCLIB only; the TV doesn't transcribe songs.
- Each has its own library, settings, smart lists and shuffle cycles. Nothing passes between the
  phone and the TV.

Hold OK on a song for Play Next and Add to Queue. In the slideshow, left and right skip songs and
OK brings up the controls.

The slideshow is the Chromecast page's (`docs/cast/stage.js`, on `prism/web`) in a web view with no access to the
network. The tests use the real screens and the real engine with `tools/mock_airsonic.py`, pressing
only the remote's buttons, and leave pictures in `android/app/build/screenshots`:

    cd android && ./gradlew :app:testDebugUnitTest

## Photos from Jellyfin

The iPhone and the TV each sign in to Jellyfin (10.9 or later) themselves, under Settings → Photo
Slideshow. Veyra shows a Quick Connect code, and you approve it where you're already signed in to
Jellyfin (Settings → Quick Connect).

For a TV, first make a Jellyfin user for it: not an administrator, and with access to the photo
library only. Approve the code while signed in as that user. Then the most anyone could get out of
the TV is the photos it shows.

- **No password on the TV.** What it holds is a login that you can cancel in Jellyfin under
  Dashboard → Devices. Signing out in Veyra cancels it too.
- **No administrators on the TV.** It hands an administrator's login straight back. (The iPhone
  allows one.)
- **https only**, with a certificate from a public authority such as Let's Encrypt. It's checked
  against the list built into Veyra, not the TV's. Plain http and self-signed certificates are
  refused, so a Jellyfin without https needs a reverse proxy in front.
- **Kept encrypted**: by a key in the TV's keystore, or in the iPhone's Keychain, and no use on any
  other device. It's in no address or log, and only ever goes to the server it came from:
  redirects aren't followed.
- **Little trust in what comes back.** Photos have to be JPEGs of a sensible size, and the
  slideshow's page has no access to the network.

To try the engine's side against a server: `cd core && cargo run --example jellyfin -- <address>`.

## Releases

Every push to `main` runs `.github/workflows/release.yml`. It tests the engine, builds the app,
and uploads a signed build to TestFlight. The build number is the workflow run number. The
upload needs these repository secrets, the same ones kaiboard uses:

| Secret | Contents |
|---|---|
| `IOS_DIST_CERT_P12` | Apple Distribution certificate and key, as base64 of the `.p12` |
| `IOS_DIST_CERT_PASSWORD` | Password of that `.p12` |
| `IOS_PROVISIONING_PROFILE_B64` | App Store profile named `Veyra App Store` for `au.com.sharpblue.veyra`, base64 |
| `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` | App Store Connect API key used for the upload |

Push them from `../ansible` like the other apps. Add `hobleyd/veyra` with
`credentials: [distribution, asc_key]` to `roles/apple_signing/defaults/main.yml`, then run
`scripts/add_provisioning_profile.sh <profile> --repo hobleyd/veyra --secret IOS_PROVISIONING_PROFILE_B64`.
The upload also needs an app record for `au.com.sharpblue.veyra` in App Store Connect.

## Known limits

- **Syncing in the background.** A sync you start (Sync Now, or a Sync button) keeps going when
  you leave Veyra or lock the phone: iOS shows its progress in the Dynamic Island and on the Lock
  Screen, where you can also stop it. iOS can still end it early (low battery, heavy load), and
  may refuse to run it in the background at all when busy; then, like the sync Veyra starts by
  itself when it opens, it gets only the few seconds iOS allows after the app is put away. If iOS
  stops a sync, the next one carries on from the song it was on, so nothing is lost.
- **Mobile data.** The sync Veyra runs by itself when it opens waits for Wi-Fi ("Only on Wi-Fi",
  on by default). Sync Now always syncs, whatever the connection.
- **Levelling and streams.** Songs streamed without being synced haven't been measured, so they
  play at their own level (with the limiter still on) and show a live waveform instead of the
  whole song's.
- **Albums are levelled per track.** A quiet interlude on an album is brought up to the same
  loudness as the songs around it.
