import AppKit
import CoreAudio
import CoreBluetooth
import MediaPlayer
import ServiceManagement

// MARK: - Protocol

enum Bridge {
    static let service = CBUUID(string: "7A7E0001-6B3D-4E6A-9C2F-1D5B8A0C3E11")
    static let command = CBUUID(string: "7A7E0002-6B3D-4E6A-9C2F-1D5B8A0C3E11")
    static let state   = CBUUID(string: "7A7E0003-6B3D-4E6A-9C2F-1D5B8A0C3E11")
}

/// Wire values match MediaRemote's `MRMediaRemoteCommand` used on the iOS side.
/// They must stay in lockstep: dropping `stop` here once shifted every command
/// past `toggle` by one, so "next" arrived as stop and "previous" as next.
enum RemoteCommand: UInt8 {
    case play = 0
    case pause = 1
    case toggle = 2
    case stop = 3
    case next = 4
    case previous = 5
}

enum PlaybackState: UInt8 {
    case playing = 1
    case paused = 2
}

// MARK: - Logging

enum Log {
    static let url = URL(fileURLWithPath: "/tmp/macremote.log")

    static func write(_ line: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        let stamped = "[\(formatter.string(from: Date()))] \(line)"
        NSLog("MACREMOTE %@", line)

        guard let data = (stamped + "\n").data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}

// MARK: - Artwork placeholder

/// iOS withholds the real cover art (it lives in the gated now-playing
/// dictionary), so we draw our own. Without it the Control Center tile renders
/// an empty grey square, which reads as "broken".
enum Artwork {
    static let image: MPMediaItemArtwork = {
        let side: CGFloat = 512
        let renderer = NSImage(size: NSSize(width: side, height: side))
        renderer.lockFocus()

        let background = NSBezierPath(
            roundedRect: NSRect(x: 0, y: 0, width: side, height: side),
            xRadius: 96, yRadius: 96
        )
        NSColor(calibratedWhite: 0.12, alpha: 1).setFill()
        background.fill()

        if let symbol = NSImage(systemSymbolName: "iphone.radiowaves.left.and.right",
                                accessibilityDescription: nil) {
            let tinted = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
                symbol.draw(in: rect.insetBy(dx: rect.width * 0.28, dy: rect.height * 0.28))
                NSColor.white.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        }

        renderer.unlockFocus()
        return MPMediaItemArtwork(boundsSize: NSSize(width: side, height: side)) { _ in renderer }
    }()
}

// MARK: - Media session

/// Owns the Mac's Now Playing slot — but only while it should.
///
/// Setting `nowPlayingInfo = nil` is NOT enough to hand the slot back: the
/// system keeps routing media keys to a process that has command handlers
/// registered, even after it stops publishing. So the handlers are attached on
/// claim and detached on release. Detaching is what actually returns the media
/// keys to whatever app the user is playing on the Mac.
final class MediaSession {
    private static let metadata: [String: Any] = [
        MPMediaItemPropertyTitle: "iPhone",
        MPMediaItemPropertyArtist: "iPhone Remote",
        MPMediaItemPropertyAlbumTitle: "iPhone Remote",
        MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        MPNowPlayingInfoPropertyIsLiveStream: false,
        MPMediaItemPropertyArtwork: Artwork.image,
    ]

    private var claimed = false
    private var keepAlive: Timer?
    private var tokens: [(MPRemoteCommand, Any)] = []

    var onCommand: ((RemoteCommand) -> Void)?

    func start() {
        // Arbitration is left to the system: whoever has handlers attached and
        // reports "playing" owns the media keys. We only attach while the phone
        // is playing, so a Mac player keeps the keys whenever we are released.
        keepAlive = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self, self.claimed else { return }
            self.publishMetadata()
        }
        Log.write("media session prepared (detached)")
    }

    /// Claim or release the Now Playing slot.
    ///
    /// `claimed == true` means the iPhone is playing, so the media keys should
    /// drive the phone. Anything else detaches, letting whatever the Mac plays
    /// own the keys again.
    func setClaimed(_ shouldClaim: Bool) {
        guard shouldClaim != claimed else {
            if claimed { publishMetadata() }
            return
        }
        claimed = shouldClaim
        shouldClaim ? attach() : detach()
    }

    private func attach() {
        guard tokens.isEmpty else {
            publishMetadata()
            return
        }
        let center = MPRemoteCommandCenter.shared()
        let handlers: [(MPRemoteCommand, RemoteCommand)] = [
            (center.playCommand, .play),
            (center.pauseCommand, .pause),
            (center.togglePlayPauseCommand, .toggle),
            (center.nextTrackCommand, .next),
            (center.previousTrackCommand, .previous),
            (center.stopCommand, .pause),
        ]
        for (command, mapped) in handlers {
            let token = command.addTarget { [weak self] _ in
                self?.onCommand?(mapped)
                return .success
            }
            tokens.append((command, token))
        }
        Log.write("claiming Now Playing slot")
        MPNowPlayingInfoCenter.default().playbackState = .playing
        publishMetadata()
        // Publish once more shortly after: the system may still be showing the
        // previous owner for a beat.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self, self.claimed else { return }
            self.publishMetadata()
        }
    }

    private func detach() {
        guard !tokens.isEmpty else { return }
        for (command, token) in tokens {
            command.removeTarget(token)
        }
        tokens.removeAll()
        Log.write("releasing Now Playing slot (handlers detached)")
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    private func publishMetadata() {
        // A paused session (rate 0) receives no hardware media keys on macOS, so
        // the claimed session always reports a playing state and rate.
        MPNowPlayingInfoCenter.default().playbackState = .playing
        var info = Self.metadata
        info[MPNowPlayingInfoPropertyPlaybackRate] = 1.0
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

// MARK: - BLE central

final class BLEClient: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private var manager: CBCentralManager!
    private var phone: CBPeripheral?
    private var commandChar: CBCharacteristic?

    private(set) var connected = false
    /// The phone pushes a state byte every 2 s; silence means the link is dead
    /// even if CoreBluetooth still reports the peripheral as connected.
    private var lastHeard = Date()

    var onConnectionChange: ((Bool) -> Void)?
    var onState: ((PlaybackState) -> Void)?

    func start() {
        manager = CBCentralManager(delegate: self, queue: nil, options: [
            CBCentralManagerOptionShowPowerAlertKey: false
        ])
        watchdog = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self, self.manager.state == .poweredOn else { return }
            if self.connected, Date().timeIntervalSince(self.lastHeard) > 10 {
                Log.write("watchdog: no heartbeat for 10s, dropping stale link")
                self.dropLink()
                self.scan()
                return
            }
            if self.phone == nil { self.scan() }
        }
    }

    private var watchdog: Timer?

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Log.write("central state=\(central.state.rawValue) (5=poweredOn)")
        guard central.state == .poweredOn else { return }
        scan()
    }

    private func scan() {
        guard manager.state == .poweredOn else { return }
        manager.scanForPeripherals(withServices: [Bridge.service], options: nil)
        Log.write("scanning for iPhone…")
    }

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any],
                        rssi RSSI: NSNumber) {
        guard phone == nil else { return }
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? "iPhone"
        Log.write("found \(name) rssi=\(RSSI)")
        phone = peripheral
        peripheral.delegate = self
        central.stopScan()
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Log.write("connected, discovering services")
        peripheral.discoverServices([Bridge.service])
    }

    func centralManager(_ central: CBCentralManager,
                        didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Log.write("connect failed: \(error?.localizedDescription ?? "?") — retrying")
        phone = nil
        scan()
    }

    func centralManager(_ central: CBCentralManager,
                        didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Log.write("disconnected (\(error?.localizedDescription ?? "clean"))")
        dropLink()
        scan()
    }

    private func dropLink() {
        if let phone, phone.state != .disconnected {
            manager.cancelPeripheralConnection(phone)
        }
        phone = nil
        commandChar = nil
        if connected {
            connected = false
            onConnectionChange?(false)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil else {
            Log.write("service discovery failed: \(error!.localizedDescription)")
            return
        }
        for service in peripheral.services ?? [] {
            peripheral.discoverCharacteristics([Bridge.command, Bridge.state], for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for characteristic in service.characteristics ?? [] {
            switch characteristic.uuid {
            case Bridge.command:
                commandChar = characteristic
            case Bridge.state:
                peripheral.setNotifyValue(true, for: characteristic)
                peripheral.readValue(for: characteristic)
            default:
                break
            }
        }
        if commandChar != nil {
            connected = true
            lastHeard = Date()
            onConnectionChange?(true)
            Log.write("ready (command char acquired)")
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == Bridge.state,
              let byte = characteristic.value?.first,
              let state = PlaybackState(rawValue: byte) else { return }
        lastHeard = Date()
        onState?(state)
    }

    func send(_ command: RemoteCommand) {
        guard let phone, let commandChar, phone.state == .connected else {
            Log.write("send \(command) -> iPhone not connected")
            return
        }
        phone.writeValue(Data([command.rawValue]), for: commandChar, type: .withResponse)
        Log.write("send \(command)")
    }
}

// MARK: - Menu bar app

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var client = BLEClient()
    private var media = MediaSession()

    private var connected = false
    private var phoneState: PlaybackState?
    private var userEnabled = true
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateTitle()

        media.onCommand = { [weak self] command in
            guard let self else { return }
            Log.write("media key -> \(command)")
            self.client.send(command)
        }

        client.onState = { [weak self] state in
            guard let self else { return }
            Log.write("phone state=\(state)")
            self.phoneState = state
            self.reconcile()
            self.updateTitle()
        }

        client.onConnectionChange = { [weak self] connected in
            guard let self else { return }
            self.connected = connected
            if !connected { self.phoneState = nil }
            self.reconcile()
            self.updateTitle()
        }

        media.start()
        client.start()

        // Test hooks: SIGUSR1 toggle, SIGUSR2 next, SIGHUP previous.
        let hooks: [(Int32, RemoteCommand, String)] = [
            (SIGUSR1, .toggle, "toggle"),
            (SIGUSR2, .next, "next"),
            (SIGHUP, .previous, "previous"),
        ]
        for (signalNumber, command, name) in hooks {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler { [weak self] in
                Log.write("signal -> test \(name)")
                self?.client.send(command)
            }
            source.resume()
            signalSources.append(source)
        }

        signal(SIGQUIT, SIG_IGN)
        let loginSource = DispatchSource.makeSignalSource(signal: SIGQUIT, queue: .main)
        loginSource.setEventHandler { [weak self] in
            self?.toggleLaunchAtLogin()
            Log.write("login item status=\(SMAppService.mainApp.status.rawValue) (1=enabled 0=notRegistered 2=requiresApproval 3=notFound)")
        }
        loginSource.resume()
        signalSources.append(loginSource)

        Log.write("=== MacRemote started ===")
    }

    /// The single rule that decides who owns the media keys.
    ///
    /// Who wins the Now Playing slot is decided by the system: the app that
    /// publishes most recently and is actually playing. So we claim only when
    /// the iPhone is playing, and we do it by publishing on every transition.
    /// While a Mac app plays, it republishes constantly and keeps the slot.
    /// When that app pauses, our periodic refresh takes the slot back.
    ///
    /// CoreAudio is deliberately NOT used as a gate: players such as Yandex
    /// Music keep an output stream open while paused, which reads as "the Mac
    /// is playing" forever and would permanently block the bridge.
    private func reconcile() {
        // The iPhone holds the Now Playing slot only while it is actually
        // playing. When it pauses we release the slot, and whatever the Mac
        // plays next owns the media keys. When the phone resumes we publish
        // immediately, so focus returns to the iPhone.
        let shouldClaim = connected && phoneState == .playing && userEnabled
        media.setClaimed(shouldClaim)
    }

    private func updateTitle() {
        guard let button = statusItem.button else { return }
        let symbol: String
        if !connected {
            symbol = "iphone.slash"
        } else {
            symbol = phoneState == .playing ? "iphone.radiowaves.left.and.right" : "iphone"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "MacRemote")
        if let image {
            image.isTemplate = true
            button.image = image
            button.imagePosition = .imageOnly
            button.title = ""
        } else {
            // Never leave the status item blank: fall back to a text glyph.
            Log.write("status symbol missing: \(symbol)")
            button.image = nil
            button.imagePosition = .noImage
            button.title = connected ? "i" : "i̸"
        }
        button.toolTip = toolTipText()
    }

    private func toolTipText() -> String {
        if !userEnabled { return "MacRemote: interception off" }
        if !connected { return "MacRemote: iPhone not connected" }
        return phoneState == .playing
            ? "MacRemote: controlling iPhone"
            : "MacRemote: iPhone paused — keys stay on Mac"
    }

    @objc private func toggleEnabled() {
        userEnabled.toggle()
        Log.write("proxy enabled=\(userEnabled)")
        reconcile()
        updateTitle()
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
                Log.write("launch at login: off")
            } else {
                try SMAppService.mainApp.register()
                Log.write("launch at login: on")
            }
        } catch {
            Log.write("launch at login failed: \(error.localizedDescription)")
            // Surface it: a silent failure here is invisible otherwise.
            let alert = NSAlert()
            alert.messageText = "Could not change login item"
            alert.informativeText = error.localizedDescription
                + "\n\nMove MacRemote to /Applications and try again."
            alert.alertStyle = .warning
            alert.runModal()
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let owner: String
        if !userEnabled {
            owner = "Interception off — keys stay on Mac"
        } else if !connected {
            owner = "Keys → Mac (iPhone not connected)"
        } else if phoneState == .playing {
            owner = "Keys → iPhone"
        } else {
            owner = "Keys → Mac (iPhone paused)"
        }
        let ownerItem = NSMenuItem(title: owner, action: nil, keyEquivalent: "")
        ownerItem.isEnabled = false
        menu.addItem(ownerItem)

        let link = NSMenuItem(
            title: connected ? "Link: connected" : "Link: none",
            action: nil, keyEquivalent: ""
        )
        link.isEnabled = false
        menu.addItem(link)

        let phone = NSMenuItem(
            title: "iPhone: \(phoneState == .playing ? "playing" : phoneState == .paused ? "paused" : "—")",
            action: nil, keyEquivalent: ""
        )
        phone.isEnabled = false
        menu.addItem(phone)

        menu.addItem(.separator())

        let toggleProxy = NSMenuItem(
            title: "Intercept media keys",
            action: #selector(toggleEnabled),
            keyEquivalent: ""
        )
        toggleProxy.target = self
        toggleProxy.state = userEnabled ? .on : .off
        menu.addItem(toggleProxy)

        let login = NSMenuItem(
            title: "Launch at Login",
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())

        let hint = NSMenuItem(title: "F7 / F8 / F9 — previous, play/pause, next", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }
}

// MARK: - Single instance

/// Two copies would fight over the same BLE connection and the Now Playing
/// slot, so a second launch just steps aside.
func exitIfAlreadyRunning() {
    guard let bundleID = Bundle.main.bundleIdentifier else { return }
    let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        .filter { $0.processIdentifier != getpid() }
    guard let first = others.first else { return }
    Log.write("another instance is running (pid \(first.processIdentifier)) — exiting")
    exit(0)
}

// MARK: - Entry point

exitIfAlreadyRunning()

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
