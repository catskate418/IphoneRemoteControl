import UIKit
import Darwin
import AVFAudio

// MARK: - Logging

enum Log {
    static var sink: ((String) -> Void)?

    private static let fileURL: URL = {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("remote.log")
    }()

    static func write(_ line: String) {
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        let formatted = "[\(stamp)] \(line)"
        NSLog("IPHONEREMOTE %@", line)
        DispatchQueue.main.async { sink?(formatted) }

        guard let data = (formatted + "\n").data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: fileURL) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: fileURL)
        }
    }
}

// MARK: - MediaRemote private API

final class MRBridge {
    typealias SendCommandFn = @convention(c) (UInt32, CFDictionary?) -> Bool

    enum Command: UInt32 {
        case play = 0
        case pause = 1
        case togglePlayPause = 2
        case stop = 3
        case nextTrack = 4
        case previousTrack = 5

        var label: String {
            switch self {
            case .play: return "play"
            case .pause: return "pause"
            case .togglePlayPause: return "toggle"
            case .stop: return "stop"
            case .nextTrack: return "next"
            case .previousTrack: return "previous"
            }
        }
    }

    static let shared = MRBridge()

    private var send: SendCommandFn?

    func load() {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW) else {
            Log.write("MediaRemote unavailable: \(dlerror().map { String(cString: $0) } ?? "?")")
            return
        }
        send = unsafeBitCast(dlsym(handle, "MRMediaRemoteSendCommand"), to: Optional<SendCommandFn>.self)
        Log.write("MediaRemote loaded, sendCommand=\(send != nil)")
    }

    func sendCommand(_ command: Command) {
        guard let send else {
            Log.write("command \(command.label) -> MediaRemote missing")
            return
        }
        // Returns true when the request is merely *queued*; the real effect is
        // confirmed by the playback-state byte we report back to the Mac.
        let queued = send(command.rawValue, nil)
        Log.write("command \(command.label) -> queued=\(queued)")
    }
}

// MARK: - UI

final class RemoteViewController: UIViewController {
    private let statusLabel = UILabel()
    private let logView = UITextView()
    private var lines: [String] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        statusLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        statusLabel.textAlignment = .center
        statusLabel.text = "Starting…"
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        logView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        logView.isEditable = false
        logView.alwaysBounceVertical = true
        logView.textColor = .secondaryLabel
        logView.translatesAutoresizingMaskIntoConstraints = false

        let hint = UILabel()
        hint.font = .systemFont(ofSize: 13)
        hint.textColor = .secondaryLabel
        hint.numberOfLines = 0
        hint.textAlignment = .center
        hint.text = "This app keeps a BLE link to your Mac in the background. Leave it running."
        hint.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(statusLabel)
        view.addSubview(hint)
        view.addSubview(logView)

        NSLayoutConstraint.activate([
            statusLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            hint.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 8),
            hint.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            hint.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),

            logView.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 16),
            logView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            logView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            logView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
        ])

        Log.sink = { [weak self] line in self?.append(line) }

        Log.write("=== iPhone Remote start ===")
        MRBridge.shared.load()
        RemotePeripheral.shared.start()
        RemotePeripheral.shared.onConnectionChange = { [weak self] connected in
            DispatchQueue.main.async { self?.refreshStatus(connected) }
        }

        NotificationCenter.default.addObserver(
            self, selector: #selector(refresh),
            name: UIApplication.didEnterBackgroundNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(refresh),
            name: UIApplication.didBecomeActiveNotification, object: nil
        )
        refreshStatus(RemotePeripheral.shared.isConnected)
    }

    @objc private func refresh() {
        refreshStatus(RemotePeripheral.shared.isConnected)
    }

    private func refreshStatus(_ connected: Bool) {
        statusLabel.text = connected ? "✓ Connected to Mac" : "Waiting for Mac…"
    }

    private func append(_ line: String) {
        lines.append(line)
        if lines.count > 300 { lines.removeFirst(lines.count - 300) }
        logView.text = lines.joined(separator: "\n")
        logView.scrollRangeToVisible(NSRange(location: logView.text.count, length: 0))
    }
}

// MARK: - Scene lifecycle

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene,
               willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let controller = RemoteViewController()
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        self.window = window
    }
}

// MARK: - Entry point

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(
            name: "Default Configuration",
            sessionRole: connectingSceneSession.role
        )
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}
