# BLE protocol

The Mac is the **central**, the iPhone is the **peripheral**. That asymmetry is
forced by the platform: macOS cannot perform LE pairing in the peripheral role
(it fails with `Failed to encrypt connection STATUS 761`), whereas iOS can hold
an advertisement indefinitely in the background via `bluetooth-peripheral`.

## Service

| | UUID |
|---|---|
| Service | `7A7E0001-6B3D-4E6A-9C2F-1D5B8A0C3E11` |
| Command (Mac → iPhone) | `7A7E0002-6B3D-4E6A-9C2F-1D5B8A0C3E11` |
| State (iPhone → Mac) | `7A7E0003-6B3D-4E6A-9C2F-1D5B8A0C3E11` |

Advertised local name: `iPhone Remote`.

## Command characteristic

Write, one byte, no response required:

| Value | Command |
|---|---|
| 0 | play |
| 1 | pause |
| 2 | toggle play/pause |
| 3 | stop |
| 4 | next track |
| 5 | previous track |

**These values are `MRMediaRemoteCommand` constants** and are passed straight
through to `MRMediaRemoteSendCommand` on the phone. Both sides must define all
six. An early version omitted `stop` on the Mac, which shifted `next` to 3 and
`previous` to 4 — so "next" paused the music and "previous" skipped forward.
If you add a command, add it in both enums.

## State characteristic

Read / notify, one byte:

| Value | Meaning |
|---|---|
| 1 | playing |
| 2 | paused |

Derived on the phone from `AVAudioSession.isOtherAudioPlaying` — a public API.
It is not possible to say *what* is playing, only whether anything is.

### Heartbeat

The phone notifies this characteristic **every 2 seconds**, even when the value
has not changed.

This is load-bearing. The Mac treats 10 seconds of silence as a dead link and
reconnects. Without a heartbeat the phone's "only notify on change" behaviour
made the Mac tear down a perfectly healthy connection every 15 seconds.
Do not "optimise" the duplicate notifications away.

## Connection state machine (Mac side)

```
        ┌──────────────┐
        │   scanning   │◄────────────────┐
        └──────┬───────┘                 │
     discover  │                         │
               ▼                         │
        ┌──────────────┐   disconnect    │
        │  connecting  │─────────────────┤
        └──────┬───────┘                 │
       connected│                        │
               ▼                         │
        ┌──────────────┐  no heartbeat   │
        │     ready    │───── 10 s ──────┤
        └──────────────┘                 │
                                         │
   watchdog: if not ready → rescan ──────┘
```

The heartbeat check exists because CoreBluetooth can report a peripheral as
connected while the peer process is gone. After an iOS app relaunch the stale
handle never reconnects on its own.

## Session arbitration (Mac side)

The Now Playing slot — which app receives the hardware media keys — is claimed
by attaching `MPRemoteCommandCenter` handlers and released by detaching them.

```
phone state = playing  AND  connected  AND  proxy enabled
        │
        ├── true  → attach handlers, publish nowPlayingInfo every 5 s
        └── false → detach handlers, clear nowPlayingInfo
```

Detaching matters. `nowPlayingInfo = nil` alone does not move the keys: macOS
keeps routing to whichever process has handlers registered. The first version
only cleared the metadata and media keys vanished into a program that was
displaying nothing.

Arbitration is deliberately *not* driven by a "is the Mac playing audio" probe.
CoreAudio gives no reliable answer on macOS: Yandex Music and similar players
keep an output stream open while paused (`IsRunningOutput = 1`), and
`kAudioDevicePropertyDeviceIsRunningSomewhere` is permanently `1` on this
hardware. Instead the system arbitrates by recency: a playing Mac app
republishes its now-playing roughly once a second and keeps the slot, while this
app's 5-second refresh only wins once that app has gone quiet.
