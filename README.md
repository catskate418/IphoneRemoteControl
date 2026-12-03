# MacRemote

**Control your iPhone's playback from your Mac keyboard.**

Your MacBook's media keys (F7 / F8 / F9, and the buttons on AirPods) drive
whatever is playing on your iPhone. A media session called *iPhone* appears on
the Mac, so the keys and Control Center behave exactly as you expect — while the
phone stays free and its screen stays off.

No iPhone Mirroring. No screen streaming. No battery drain.

```
   F8 on Mac
       │  MPRemoteCommandCenter  (public API, no permissions)
       ▼
   MacRemote.app ───────────── BLE ────────────► iPhone Remote
                                                      │
                                                      │ MRMediaRemoteSendCommand
                                                      │ (private, ungated)
                                                      ▼
                                              Spotify / Yandex Music /
                                               Apple Music / YouTube Music
       ▲                                            │
       └──────────── playback state (BLE) ──────────┘
```

## Features

| | |
|---|---|
| ✅ Play / pause / next / previous from Mac media keys | works |
| ✅ Accurate playing / paused state mirrored to the Mac | works |
| ✅ Media session in Control Center | works |
| ✅ Keys stay with the Mac when a Mac app is playing | works |
| ✅ Keys return to the phone when it resumes | works |
| ❌ Track title, artist, album | impossible on stock iOS |
| ❌ Cover art | impossible on stock iOS |

The two ❌ rows are platform restrictions, not missing features — see
[FINDINGS.md](docs/FINDINGS.md) for the evidence.

## Requirements

* macOS 14+ (tested on macOS 27.2.1)
* iOS 17+ (tested on iOS 27.2)
* Xcode 15+ to build the iOS half
* An Apple ID for signing — free accounts work, but expire after 7 days

## Install

### 1. Mac

```bash
make mac
open macos/build/MacRemote.app
```

A ⏯ icon appears in the menu bar. Click it for status and a kill switch for the
key interception.

### 2. iPhone

```bash
xcrun devicectl list devices          # find your UDID
make install DEVICE=<udid>
```

Open **iPhone Remote** once, grant Bluetooth, then leave it running in the
background. It reconnects to the Mac automatically.

### 3. Done

Press F8. The phone pauses. Press F8 again. It resumes.

## How the keys are routed

There is one rule: **whoever is playing owns the media keys.**

| Situation | Keys go to |
|---|---|
| iPhone playing, Mac silent | iPhone |
| iPhone paused | the Mac app that is playing |
| Mac playing, iPhone also playing | the Mac app |
| Mac pauses, iPhone resumes | iPhone (within ~5 s) |

The Mac side attaches its `MPRemoteCommandCenter` handlers when it claims the
session and **detaches them** when it releases it. Setting `nowPlayingInfo = nil`
is not enough — the system keeps routing keys to a process that still has
handlers registered, which is why a naive implementation breaks the moment
something starts playing on the Mac.

See [docs/PROTOCOL.md](docs/PROTOCOL.md) for the BLE protocol and the state
machine.

## Troubleshooting

Logs:

```bash
tail -f /tmp/macremote.log                  # Mac side
xcrun devicectl device copy from --device <udid> \
  --domain-type appDataContainer --domain-identifier com.example.iphoneremote \
  --source Documents/remote.log --destination /tmp/iphone.log
```

Test hooks, no keyboard needed:

```bash
kill -USR1 $(pgrep -f MacRemote.app)   # play/pause
kill -USR2 $(pgrep -f MacRemote.app)   # next
kill -HUP  $(pgrep -f MacRemote.app)   # previous
```

| Symptom | Cause |
|---|---|
| `⌐` in the menu bar | iPhone app not running, or Bluetooth off |
| Keys do nothing | a Mac player owns the session — expected |
| Stopped working after ~2 weeks | signing expired, rebuild and reinstall |
| App won't launch on iPhone | tap **Trust** in Settings → General → VPN & Device Management |

## Limits worth knowing

* The iOS app **must stay installed and running**. If iOS evicts it from memory,
  the link drops until you open it again. `bluetooth-peripheral` background mode
  makes eviction unlikely but cannot prevent it.
* Free Apple ID signatures last **7 days**. A paid account lasts a year.
* The private `MediaRemote` framework is used on the iOS side. It will never be
  accepted on the App Store; this is a personal-use tool.

## Layout

```
macos/
  Sources/main.swift    menu bar app: session arbitration, BLE central
  build.sh              builds and ad-hoc signs MacRemote.app
ios/
  iPhoneRemote/         app: UI, MediaRemote bridge, BLE peripheral
  iPhoneRemote.xcodeproj
docs/
  PROTOCOL.md           BLE protocol and state machine
  FINDINGS.md           what is and isn't possible on iOS, with evidence
```

## License

MIT — see [LICENSE](LICENSE).
