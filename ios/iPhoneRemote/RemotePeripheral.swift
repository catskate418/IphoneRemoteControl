import Foundation
import CoreBluetooth
import AVFAudio
import Darwin

/// iOS side of the bridge.
///
/// This app is a BLE **peripheral**: it advertises a service, the Mac connects
/// as central and writes one-byte commands. Commands are handed to the system
/// media session through MediaRemote's private `MRMediaRemoteSendCommand`,
/// which is ungated on stock iOS (verified on iOS 27.2).
///
/// `UIBackgroundModes: bluetooth-peripheral` keeps the advertisement alive in
/// the background, so the phone stays usable and no silent audio is needed.
///
/// Metadata direction: iOS withholds the now playing info from third-party
/// apps (entitlement `com.apple.mediaremote.now-playing-read-access`), so the
/// phone only reports *whether* audio is playing, never *what*.
final class RemotePeripheral: NSObject, CBPeripheralManagerDelegate {
    static let shared = RemotePeripheral()

    static let serviceUUID = CBUUID(string: "7A7E0001-6B3D-4E6A-9C2F-1D5B8A0C3E11")
    static let commandUUID = CBUUID(string: "7A7E0002-6B3D-4E6A-9C2F-1D5B8A0C3E11")
    static let stateUUID   = CBUUID(string: "7A7E0003-6B3D-4E6A-9C2F-1D5B8A0C3E11")

    private var manager: CBPeripheralManager!
    private var commandChar: CBMutableCharacteristic!
    private var stateChar: CBMutableCharacteristic!
    private var subscribers: [CBCentral] = []
    private var stateTimer: Timer?
    private var lastState: UInt8 = 0xFF

    /// Reported to the UI so the phone screen can show connection status.
    private(set) var isConnected = false
    var onConnectionChange: ((Bool) -> Void)?

    func start() {
        commandChar = CBMutableCharacteristic(
            type: Self.commandUUID,
            properties: [.write, .writeWithoutResponse],
            value: nil,
            permissions: [.writeable]
        )
        stateChar = CBMutableCharacteristic(
            type: Self.stateUUID,
            properties: [.read, .notify],
            value: nil,
            permissions: [.readable]
        )
        let service = CBMutableService(type: Self.serviceUUID, primary: true)
        service.characteristics = [commandChar, stateChar]
        pendingService = service
        manager = CBPeripheralManager(delegate: self, queue: nil, options: [
            CBPeripheralManagerOptionShowPowerAlertKey: true
        ])
        Log.write("peripheral starting")
    }

    private var pendingService: CBMutableService?

    // MARK: - Playback state

    /// 1 = playing, 2 = paused, 0 = nothing playing.
    private func currentState() -> UInt8 {
        let session = AVAudioSession.sharedInstance()
        return session.isOtherAudioPlaying ? 1 : 2
    }

    /// Push the state to the Mac.
    ///
    /// This doubles as the link heartbeat: it must fire even when the value has
    /// not changed, otherwise the Mac's watchdog sees silence and tears the
    /// connection down while the phone sits on a stable pause.
    private func publishState(force: Bool = false) {
        let value = currentState()
        let changed = value != lastState
        guard force || changed else {
            sendCurrent(value, logChange: false)
            return
        }
        lastState = value
        sendCurrent(value, logChange: true)
    }

    private func sendCurrent(_ value: UInt8, logChange: Bool) {
        guard !subscribers.isEmpty else { return }
        let ok = manager.updateValue(Data([value]), for: stateChar, onSubscribedCentrals: nil)
        if logChange || !ok {
            Log.write("state -> \(value == 1 ? "playing" : "paused") (\(ok ? "sent" : "queued"))")
        }
    }

    // MARK: - CBPeripheralManagerDelegate

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        Log.write("peripheral state=\(peripheral.state.rawValue) (5=poweredOn)")
        guard peripheral.state == .poweredOn else { return }
        if let service = pendingService {
            peripheral.add(service)
            pendingService = nil
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error {
            Log.write("add service failed: \(error.localizedDescription)")
            return
        }
        advertise()
    }

    private func advertise() {
        guard manager.state == .poweredOn else { return }
        manager.startAdvertising([
            CBAdvertisementDataLocalNameKey: "iPhone Remote",
            CBAdvertisementDataServiceUUIDsKey: [Self.serviceUUID],
        ])
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if let error {
            Log.write("advertising failed: \(error.localizedDescription)")
            // Retry: macOS may briefly hold the radio after disconnects.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.advertise() }
        } else {
            Log.write("advertising as iPhone Remote")
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager,
                           central: CBCentral,
                           didSubscribeTo characteristic: CBCharacteristic) {
        guard characteristic.uuid == Self.stateUUID else { return }
        if !subscribers.contains(where: { $0.identifier == central.identifier }) {
            subscribers.append(central)
        }
        Log.write("Mac subscribed (total \(subscribers.count))")
        isConnected = true
        onConnectionChange?(true)
        startStateTimer()
        publishState(force: true)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager,
                           central: CBCentral,
                           didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard characteristic.uuid == Self.stateUUID else { return }
        subscribers.removeAll { $0.identifier == central.identifier }
        Log.write("Mac unsubscribed (total \(subscribers.count))")
        if subscribers.isEmpty {
            isConnected = false
            onConnectionChange?(false)
            stateTimer?.invalidate()
            stateTimer = nil
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        if request.characteristic.uuid == Self.stateUUID {
            request.value = Data([currentState()])
            peripheral.respond(to: request, withResult: .success)
        } else {
            peripheral.respond(to: request, withResult: .readNotPermitted)
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for request in requests where request.characteristic.uuid == Self.commandUUID {
            guard let byte = request.value?.first else { continue }
            handle(command: byte)
        }
        if let first = requests.first {
            peripheral.respond(to: first, withResult: .success)
        }
        publishState(force: true)
    }

    private func startStateTimer() {
        guard stateTimer == nil else { return }
        stateTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.publishState()
        }
    }

    // MARK: - Commands

    private func handle(command byte: UInt8) {
        guard let command = MRBridge.Command(rawValue: UInt32(byte)) else {
            Log.write("unknown command byte \(byte)")
            return
        }
        Log.write("command from Mac: \(command.label)")
        MRBridge.shared.sendCommand(command)
    }
}
