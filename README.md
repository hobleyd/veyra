# Veyra

An iPhone music player for your own AirSonic server, with the music synced to the phone so it
plays anywhere, including in the car through CarPlay.

- **Sync what you choose.** Albums, artists, playlists and smart lists from the server, each with
  one Sync button. Veyra downloads them, keeps them up to date, and deletes songs once nothing you
  sync includes them.
- **Smart lists.** The 60s through the 2010s, Recently added, Most played and Starred are there
  from the start. You can make your own from genres (several at once, since tags vary),
  a range of years, and a size limit. Each one is looked up on the server again at every sync, so
  new music that fits arrives by itself. If more songs match than the limit, Veyra takes a
  sample, and the same songs stay in it from one sync to the next, so they aren't downloaded
  twice.
- **CarPlay.** Playlists, Smart lists, Albums and Artists tabs, covering everything on the phone.
  It works without signal, starts with nothing on the phone's screen, and has shuffle and repeat
  on Now Playing.
- **Plays offline first.** Synced songs play from the phone; anything else streams from the
  server. The lock screen, Control Centre, headphone and steering-wheel buttons all work. Plays
  are reported back to the server (queued while offline) so Most played stays right.
- **Formats.** The original files by default (FLAC stays FLAC). Choose a lower download quality
  in Settings and AirSonic converts to MP3. Formats the iPhone can't play (Ogg, Opus, WMA…) are
  always converted.

## How it's built

    core/      the engine, in Rust: Subsonic API, the phone's library (SQLite), smart lists, sync
    App/       the iOS app, in Swift: SwiftUI screens, the player, CarPlay
    Tests/     the app's unit tests (the play queue's rules)
    tools/     icon generator, install-to-iPhone and simulator scripts, a mock AirSonic server

The Swift app links the engine as a static library and talks to it through a single C function
(`vy_call(method, json)`, see `core/include/veyra_core.h` and `core/src/api.rs`), the same
pattern as kaiboard. Everything that can be tested without a phone lives in the engine and is
covered by `cargo test`. The tests use a scripted fake server, so they run anywhere.

The server is `https://airsonic.sharpblue.com.au` (the `airsonic` container from `../ansible`,
Subsonic API 1.15.0) unless you change it in Settings. It signs in with Subsonic token
authentication. The password is kept in the Keychain and is readable after the phone's first
unlock, so CarPlay can sync and stream with the phone locked. It never goes over the wire.

## Building

You need Rust (via rustup) with the iOS targets, Xcode 26 or later, and XcodeGen:

    rustup target add aarch64-apple-ios aarch64-apple-ios-sim
    brew install xcodegen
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

The CarPlay screens are built in, but iOS shows an app in CarPlay only if it's signed with the
`com.apple.developer.carplay-audio` entitlement, and Apple grants that entitlement per team on
request:

1. Ask for it at <https://developer.apple.com/contact/carplay/> as an **Audio** app.
2. Once it's granted, turn on CarPlay for the App ID `au.com.sharpblue.veyra` in the developer
   portal, and reissue the **Veyra App Store** profile (and your development profile).
3. **CI** works it out by itself: when the profile carries the entitlement, the build is signed
   with `App/VeyraCarPlay.entitlements`, and when it doesn't, with `App/Veyra.entitlements` plus a
   warning. **Locally**, run `VEYRA_ENTITLEMENTS=VeyraCarPlay tools/ios-device.sh`, or change
   `VEYRA_ENTITLEMENTS` in `project.yml`.

Until then everything else works, and the app can be tried in Xcode's CarPlay Simulator (I/O →
External Displays → CarPlay) with a development build signed with the entitlement.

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

- **Syncing in the background.** Downloads run while Veyra is open, plus the few minutes iOS
  allows after it's put away. If iOS stops it, the next sync carries on from the song it was on.
  Nothing is lost, but a big first sync is quickest with the app open on Wi-Fi.
- **Mobile data.** The sync Veyra runs by itself when it opens waits for Wi-Fi ("Only on Wi-Fi",
  on by default). Sync Now always syncs, whatever the connection.
