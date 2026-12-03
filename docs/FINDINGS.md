# What is and isn't possible

Everything here was verified on real hardware — **iPhone 15 (iOS 27.2)** and
**MacBook Pro 14" (macOS 27.2.1)** — not inferred from documentation. Where a
claim comes from a source rather than a local test, it says so.

## Summary

| Capability | iOS | Notes |
|---|---|---|
| Send play/pause/next/previous | ✅ | private API, no entitlement needed |
| Read whether audio is playing | ✅ | `AVAudioSession.isOtherAudioPlaying`, public |
| Read track title / artist / album | ❌ | entitlement-gated |
| Read cover art | ❌ | same gate, and absent from AMS entirely |
| Stay alive in background | ✅ | `bluetooth-peripheral` |
| Be a BLE central instead | ✅ | works, but macOS can't be peripheral anyway |
| Receive metadata via AMS | ❌ | iOS won't publish AMS to a Mac |

## 1. Sending commands works, with no entitlement

`MRMediaRemoteSendCommand` is reachable from an app signed with an ordinary
Apple Development certificate:

```
dlopen OK -> /System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote
symbols: getInfo=true getPlaying=true sendCommand=true register=true
COMMAND togglePlayPause(2) -> returned true
```

`returned true` only means *queued*, so it was verified against actual audio:

| Step | `isOtherAudioPlaying` |
|---|---|
| baseline | `true` |
| toggle | `true` → **`false`** (playback stopped) |
| toggle | `false` → **`true`** (playback resumed) |

This is a real effect on Yandex Music's playback, not a no-op acknowledgement.

## 2. Reading metadata does not work, and cannot be made to work

While audio was audibly playing:

```
ENQUEUE isPlaying=false
ENQUEUE nowPlayingInfo -> nil/empty (no visible session)
CLIENT calling MRMediaRemoteGetNowPlayingClient...
CLIENT -> nil
```

Note that even `MRMediaRemoteGetNowPlayingApplicationIsPlaying` reports `false`
while audio is playing — the whole read side is closed off by
`com.apple.mediaremote.now-playing-read-access`. This entitlement is reserved
for Apple-signed binaries; it cannot be attached to a self-signed or paid-account
build.

The public alternatives are equally blind:

```
AUTH mediaLibrary=0            (not authorized)
PLAYBACK_STATE=0               (unknown)
SYSMUSIC nowPlayingItem -> nil
APPMUSIC nowPlayingItem -> nil
LIBRARY songs.count=-1
OWN nowPlayingInfo -> nil
```

`MPMusicPlayerController.systemMusicPlayer` would only ever expose Apple Music,
and even that requires library authorization. Yandex Music and Spotify are out
of reach by construction.

## 3. AMS is the real mechanism — but closed to a Mac

Apple Media Service (`89D3502B-0F36-433A-8EF4-C502AD55F8DC`) is the legitimate
channel that watches and AirPods use to show the current track. The spec is
public: Entity Update notifications carry title/artist/album, and Remote Command
writes control playback.

Building it for the Mac was attempted and fails at the boundary:

| Test | Result |
|---|---|
| iPhone peripheral + Mac central, pairing | ✅ bonding succeeds |
| AMS in iPhone's GATT database after bonding | ❌ absent, 5 re-reads |
| Explicit GATT + AMS service request | ❌ absent |
| `1801` Generic Attribute / Service Changed | ❌ not exposed at all |
| Mac peripheral + iPhone central | ❌ `Failed to encrypt connection STATUS 761` |

Only 7 services are visible on the iPhone's GATT server (`Device Information`,
`Continuity`, `Battery`, `Current Time`, plus internal Apple services). AMS never
appears, so iOS does not consider a Mac a media-remote accessory.

AMS is also text-only. There is no artwork attribute in the specification, so
even a successful AMS implementation would not deliver cover art.

## 4. Cover art

Cover art lives in the same now-playing dictionary as the title
(`kMRMediaRemoteNowPlayingInfoArtworkData`), so it is blocked by the same
entitlement. For that reason MacRemote draws a **placeholder tile** instead of
leaving Control Center with an empty grey square, which reads as a bug.

Getting real artwork would require knowing the track and querying the service's
own API (Spotify Web API, etc.). Since the track is unreadable, that path is
circular.

## 5. Background execution

`UIBackgroundModes: bluetooth-peripheral` keeps the advertisement alive without
a silent-audio hack. This matters beyond battery: holding an active audio
session would perturb the very now-playing state the tool is meant to control.

iOS can still evict the app under memory pressure. There is no supported way to
guarantee permanent residency as a third-party app.

## 6. macOS side: what worked and what didn't

| Attempt | Result |
|---|---|
| `MPNowPlayingInfoCenter` + `MPRemoteCommandCenter`, no entitlements | ✅ session published, hardware keys received |
| `MRMediaRemoteGetNowPlayingInfo` from an unsandboxed app | ❌ `nil`, same gate as iOS |
| Determining the current now-playing owner on macOS | ❌ `MRMediaRemoteGetNowPlayingClient` → `nil` |
| CoreAudio "is something playing" probe | ❌ false positives (see below) |
| Releasing the session via `nowPlayingInfo = nil` | ❌ keys still routed to us |
| Releasing by detaching command handlers | ✅ keys return to the Mac app |

### Why CoreAudio cannot arbitrate

Both obvious signals are permanently wrong on this machine:

```
pid | IsRunning | IsRunningOutput | name
34252 | 1 | 1 | Yandex Music Helper        ← paused, still "running"
kAudioDevicePropertyDeviceIsRunningSomewhere = 1  ← even when silent
```

An `AudioDeviceIOProc` tap on the default output device also reported
`peak = 0.0` even with audible playback, so level metering is not an option.
Arbitration is therefore delegated to the system's own recency rule: a playing
app republishes now-playing constantly and keeps the keys.

## 7. Mirrored from shipping projects

A shipping, sideloaded app ([ScooterLink](https://github.com/gdorgian/ScooterLink))
uses the same technique — `MRMediaRemoteSendCommand` via `dlopen` from a
normally signed app — to turn handlebar buttons into system-wide transport
controls for any player. Its own documentation confirms the read side is closed:
*"iOS hides the current track from third-party apps."*

KDE Connect's iOS implementation also calls `MRMediaRemoteSendCommand`, but that
repository targets jailbroken/TrollStore devices and is not evidence for stock
iOS.

## Conclusion

Command control is achievable and reliable. Metadata — including artwork — is
not obtainable by any third-party app on stock iOS, by any route: not the public
API, not the private read API, not AMS, and not entitlements. Any tool claiming
otherwise is either jailbroken-only, or scraping the streaming service's own API
and therefore works for one service at most.
