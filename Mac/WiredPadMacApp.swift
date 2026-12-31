import SwiftUI
import CoreMedia
import CoreGraphics
import Darwin
import IOKit.pwr_mgt
import Network

@main
private enum Launch {
    @MainActor static func main() {
        if #available(macOS 13, *) { WiredPadMacApp.main() } else { OlderApp.run() }
    }
}

@available(macOS 13, *)
struct WiredPadMacApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        MenuBarExtra {
            StatusMenu(model: delegate.model, wireless: delegate.model.wireless, driver: delegate.driver,
                       permissions: delegate.permissions)
        } label: {
            StatusIcon(model: delegate.model, driver: delegate.driver, permissions: delegate.permissions,
                       delegate: delegate)
        }
        Settings {
            SettingsView(model: delegate.model, driver: delegate.driver, permissions: delegate.permissions)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = MacSession()
    let driver = DriverExtensionController()
    let permissions = Permissions()
    private var driverWatch: VirtualHIDDevice.DriverWatch?
    private(set) static weak var current: AppDelegate?

    override init() {
        super.init()
        Self.current = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        driver.onActivated = { [weak model] version in
            Task { @MainActor in
                let isActive = model?.running == true || model?.connecting == true
                if isActive { model?.stop() }
                await VirtualHIDDevice.handOver(to: version)
                if isActive { model?.start() }
            }
        }
        driverWatch = VirtualHIDDevice.DriverWatch { [weak model, weak driver] in
            driver?.refresh()
            model?.driverArrived()
        }
        permissions.onBluetoothAllowed = { [weak model] in model?.listenForHints() }
        driver.refresh()
        // On first launch the setup comes first, and connecting waits for it.
        // The menu bar icon opens it once SwiftUI can open windows.
        model.startAutomatically(connect: Permissions.setupDone)
        if #unavailable(macOS 13) {
            statusItem = StatusItem(self)
            let settings = SettingsWindow(self)
            openSettings = { settings.show() }
            if !Permissions.setupDone { openSetup() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.sayGoodbye()
        WiredPadDestroyDisplay()
        RemoteSpeaker.removeLeftovers()
        RemoteSpeaker.finish()
    }

    var openSettings: (() -> Void)?

    @objc func showSettings() {
        openSettings?()
        NSApp.comeForward()
    }

    private var setupWindow: ViewWindow<SetupView>?
    private var statusItem: StatusItem?

    /// A window of AppKit's, since one of SwiftUI's would open at every launch before macOS 15.
    func openSetup() {
        if setupWindow == nil {
            setupWindow = ViewWindow { [unowned self] in
                SetupView(model: model, permissions: permissions, driver: driver) { [weak self] in
                    self?.setupWindow?.window.close()
                }
            }
            setupWindow?.window.title = L10n.tr("setup.window")
        }
        setupWindow?.show()
        NSApp.comeForward()
    }

    /// Opening the app again, from Finder or the Dock, shows its settings: it has no other window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }
}

/// A window of AppKit's around a SwiftUI view. It holds the view only while it is open: a view does
/// not notice that its window was closed, and would go on as if it were shown.
final class ViewWindow<Content: View>: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let view: () -> Content

    init(_ view: @escaping () -> Content) {
        self.view = view
        window = NSWindow(contentViewController: NSHostingController(rootView: view()))
        super.init()
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
    }

    func show() {
        if window.contentViewController == nil {
            window.contentViewController = NSHostingController(rootView: view())
        }
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        // A moment later, as the button that closed it is in there.
        DispatchQueue.main.async { [self] in
            if !window.isVisible && !window.isMiniaturized { window.contentViewController = nil }
        }
    }
}

extension NSApplication {
    func comeForward() {
        if #available(macOS 14, *) { activate() } else { activate(ignoringOtherApps: true) }
    }
}

/// Hands on SwiftUI's way to open Settings, which macOS 14 brought and made the only one.
private struct SettingsOpener<Content: View>: View {
    @ViewBuilder let content: (@escaping () -> Void) -> Content

    var body: some View {
        if #available(macOS 14, *) {
            Current(content: content)
        } else {
            content { NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) }
        }
    }

    @available(macOS 14, *)
    private struct Current: View {
        let content: (@escaping () -> Void) -> Content
        @Environment(\.openSettings) private var openSettings

        var body: some View { content { openSettings() } }
    }
}

@available(macOS 13, *)
struct StatusIcon: View {
    @ObservedObject var model: MacSession
    @ObservedObject var driver: DriverExtensionController
    @ObservedObject var permissions: Permissions
    let delegate: AppDelegate

    var body: some View {
        SettingsOpener { openSettings in
            icon
                // The icon is always there, so it lends the app delegate SwiftUI's way to open Settings.
                .onAppear {
                    delegate.openSettings = openSettings
                    if !Permissions.setupDone { delegate.openSetup() }
                }
        }
    }

    private var icon: some View {
        Image(systemName: statusSymbol(model: model, driver: driver, permissions: permissions))
    }
}

func statusSymbol(model: MacSession, driver: DriverExtensionController, permissions: Permissions) -> String {
    if model.hidError != nil || model.volumeError != nil
        || missingRequiredPermission(driver: driver, permissions: permissions) {
        if #available(macOS 14.4, *) { return "ipad.landscape.badge.exclamationmark" }
        return "exclamationmark.triangle"
    }
    return model.running ? "ipad.landscape.badge.play" : "ipad.landscape"
}

@available(macOS 13, *)
private struct StatusMenu: View {
    @ObservedObject var model: MacSession
    @ObservedObject var wireless: WirelessDirectory
    @ObservedObject var driver: DriverExtensionController
    @ObservedObject var permissions: Permissions

    var body: some View {
        SettingsOpener { items(openSettings: $0) }
    }

    @ViewBuilder private func items(openSettings: @escaping () -> Void) -> some View {
        if missingRequiredPermission(driver: driver, permissions: permissions) {
            Button {
                SettingsPane.shared.pane = .permissions
                openSettings()
                NSApp.comeForward()
            } label: {
                Label(L10n.tr("mac.menu.permissions"), systemImage: "exclamationmark.triangle")
            }
            Divider()
        }
        Text(model.running ? "mac.state.connected" :
                (model.connecting ? "mac.state.connecting" : "mac.state.disconnected"))
        if model.running, let summary = model.displaySummary {
            Text(summary)
            Text(model.routeDescription)
        } else if !model.running {
            Text(model.status)
        }
        if model.hidError != nil {
            Label(L10n.tr("mac.error.hid"), systemImage: "exclamationmark.triangle")
        }
        if model.volumeError != nil {
            Label(L10n.tr("mac.error.volume"), systemImage: "exclamationmark.triangle")
        }

        Divider()

        Toggle(L10n.tr("mac.menu.use", model.deviceNoun), isOn: Binding(
            get: { model.running || model.connecting },
            set: { $0 ? model.start() : model.stop() }
        ))
        if model.running, model.deviceShowsDeck {
            Picker("mac.menu.deck", selection: $model.deckArrangement) {
                ForEach(Deck.Arrangement.allCases, id: \.self) { choice in
                    Text(L10n.tr("mac.menu.deck.\(choice.rawValue)")).tag(choice)
                }
            }
        }

        let unpaired = model.unpairedPads
        if !unpaired.isEmpty {
            Divider()
            Text("mac.menu.nearby")
            ForEach(unpaired) { pad in
                Button(L10n.tr("mac.menu.pair", pad.name)) { model.pair(with: pad) }
            }
        }

        Divider()

        Button("mac.menu.settings") {
            openSettings()
            NSApp.comeForward()
        }
        .keyboardShortcut(",")
        Button("mac.menu.about") {
            NSApp.orderFrontStandardAboutPanel(nil)
            NSApp.comeForward()
        }
        Button("mac.menu.quit") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

/// Whether something is missing without which WiredPad cannot work: Screen Recording, or the driver.
func missingRequiredPermission(driver: DriverExtensionController, permissions: Permissions) -> Bool {
    (driver.state != .on && driver.state != .unknown) || permissions.screenRecording != .granted
}

/// The figures the diagnostics pane shows, which change every second while a session runs.
/// They are apart from `MacSession` so that the menu bar and settings, which watch the session,
/// are not drawn again each second: SwiftUI and AppKit keep a little memory for every redraw of
/// an open settings window, and it added up to hundreds of megabytes a day.
final class SessionStats: ObservableObject {
    /// The last second's video figures from each side.
    @Published fileprivate(set) var macReport: VideoTelemetry?
    @Published fileprivate(set) var ipadReport: VideoTelemetry?
    @Published fileprivate(set) var maxReceivedTouches = 0
    @Published fileprivate(set) var maxSentTouches = 0
    @Published fileprivate(set) var links = ""
    fileprivate var nativeTouchEvents = 0
    fileprivate var maxNativeTouches = 0
}

final class MacSession: NSObject, ObservableObject {
    /// "iPad" or "iPhone": the device connected now, or the last one, for the app's wording.
    @Published private(set) var deviceNoun = UserDefaults.standard.string(forKey: "WiredPad.deviceKind") ?? "iPad"
    /// The connected device's Touch ID, Face ID or Optic ID, or the last one's.
    @Published private(set) var deviceBiometry = UserDefaults.standard.string(forKey: "WiredPad.deviceBiometry")
    /// Whether the connected device, or the last one, can show HDR.
    @Published private(set) var deviceSupportsHDR = UserDefaults.standard.bool(forKey: "WiredPad.deviceHDR")
    /// Whether the connected device's app can show a keyboard and trackpad.
    @Published private(set) var deviceShowsDeck = false
    /// The keyboard and trackpad to show on the device.
    @Published var deckArrangement = UserDefaults.standard.string(forKey: "WiredPad.deck")
        .flatMap(Deck.Arrangement.init) ?? .hidden {
        didSet {
            guard deckArrangement != oldValue else { return }
            UserDefaults.standard.set(deckArrangement.rawValue, forKey: "WiredPad.deck")
            sendDeck()
        }
    }
    private var keyboardLayout: KeyboardLayout?

    private func sendDeck() {
        guard let keyboardLayout,
              let data = try? JSONEncoder().encode(Deck(arrangement: deckArrangement, keyboard: keyboardLayout))
        else { return }
        session?.send(.deck, data)
    }

    /// What the light on the device's caps lock key was last told.
    private var sentCapsLock: Bool?

    private func sendCapsLock() {
        guard deviceShowsDeck, let session else { return }
        let isOn = CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
        guard isOn != sentCapsLock else { return }
        sentCapsLock = isOn
        session.send(.capsLock, Data([isOn ? 1 : 0]))
    }

    var biometrySymbol: String {
        switch deviceBiometry {
        case "faceID": return "faceid"
        case "opticID": return "opticid"
        default: return "touchid"
        }
    }

    /// The name of the device's biometry, for the app's wording.
    var biometryName: String {
        switch deviceBiometry {
        case "touchID": return "Touch ID"
        case "faceID": return "Face ID"
        case "opticID": return "Optic ID"
        default: return L10n.tr("mac.biometry.none")
        }
    }
    @Published var status = L10n.tr("mac.status.idle",
                                    UserDefaults.standard.string(forKey: "WiredPad.deviceKind") ?? "iPad")
    @Published var running = false
    @Published private(set) var connecting = false
    @Published var displayID: UInt32 = 0
    @Published var selfTestStatus = L10n.tr("mac.diagnostics.notrun")
    @Published var hidError: String?
    @Published var volumeError: String?
    @Published var brightnessDiagnostic = L10n.tr("mac.brightness.notrun")
    @Published var showDiagnostics = false
    @Published private(set) var displaySummary: String?
    @Published private(set) var route = WireSession.LinkStatus()
    @Published private(set) var pairedPads: [PairingStore.Peer] = []
    var unpairedPads: [WirelessDirectory.NearbyPad] {
        wireless.pairablePads.filter { pad in !pairedPads.contains { $0.id == pad.id } }
    }
    /// Figures that change every second, kept out of this object's own changes.
    let stats = SessionStats()

    let wireless = WirelessDirectory()
    /// SSH and sudo with keys on the iPad.
    let signer = DeviceSigner()
    private lazy var sshAgent = SSHAgent(signer: signer) {
        SSHConfig.upstream ?? ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"]
    }
    private lazy var sudoBridge = SudoBridge(signer: signer) { [signer] in
        // From the stored copies: this runs on the bridge's thread.
        let biometry = UserDefaults.standard.string(forKey: "WiredPad.deviceBiometry")
        let name = ["touchID": "Touch ID", "faceID": "Face ID", "opticID": "Optic ID"][biometry ?? ""]
            ?? L10n.tr("mac.biometry.none")
        return L10n.tr("mac.signing.sudo.wait", signer.setup?.deviceName ?? "iPad", name)
    }
    @Published private(set) var signingSetup: DeviceSigner.Setup?
    @Published private(set) var signingStatus = ""
    @Published private(set) var sshEnabled = SSHConfig.isEnabled
    @Published private(set) var sudoState = SudoSetup.state
    private let networkHints = NetworkHintWatcher()
    /// The iPad said over Bluetooth that it is not on a Wi-Fi network.
    private var iPadOffNetwork = false
    /// Where the iPad said it listens on its Wi-Fi network.
    private var hintedEndpoint: NWEndpoint?
    private let interfaces = LocalInterfaces()
    private let pairing = PairingStore()
    private var pairingClient: PairingClient?
    private let sessionQueue = DispatchQueue(label: "WiredPad.session", qos: .userInteractive)
    private let linkQueue = DispatchQueue(label: "WiredPad.links", qos: .userInteractive)
    private var session: WireSession?
    private var sessionIPadID: String?
    private var pendingSessionID: UUID?
    private var linkMonitor: Timer?
    private var usbAttempting = false
    /// Wi-Fi links being opened, with the path each one asked for.
    private var wifiAttempts: [ObjectIdentifier: NetworkPath?] = [:]
    private var wifiAttempting: Bool { !wifiAttempts.isEmpty }
    private var nextWiFiAttempt = 0.0
    /// Wi-Fi attempts alternate: a network path first, then peer-to-peer if that fails.
    /// The link in use, followed by the links standing by.
    var routeDescription: String {
        func name(_ rank: Int) -> String {
            path(rank).map { L10n.tr("mac.path.\(String(describing: $0))") } ?? L10n.tr("mac.route.usb")
        }
        guard let primary = route.primaryRank else { return L10n.tr("mac.route.none") }
        let standby = route.ranks.filter { $0 != primary }.map(name)
        if standby.isEmpty { return name(primary) }
        return L10n.tr("mac.route.standby", name(primary), standby.joined(separator: L10n.tr("mac.route.separator")))
    }
    /// The network path to show for a link's rank; none for USB. A call from within the Mac's own
    /// network, as when that network blocks Bonjour, is Wi-Fi like any other.
    func path(_ rank: Int) -> NetworkPath? {
        NetworkPath(rank: rank).map { $0 == .remote && callIsLocal ? .wifiLAN : $0 }
    }
    /// The path the Wi-Fi attempt in progress asked for.
    private var wifiTarget: NetworkPath?
    /// When a path that was not available may be tried again.
    private var pathRetry: [NetworkPath: TimeInterval] = [:]
    /// Measured steadiness per path: the 90th percentile of the slowest responses, in ms.
    private var pathScores: [NetworkPath: (ms: Double, at: TimeInterval)] = [:]
    /// Slowest-response samples by link rank, twice a second.
    private var qualitySamples: [Int: [(time: TimeInterval, ms: Double)]] = [:]
    /// A path being tried next to the current Wi-Fi link, and since when it has been up.
    private var trial: (path: NetworkPath, started: TimeInterval?, onUSB: Bool)?
    private var nextTrial = 0.0
    /// When the iPad last said over Bluetooth that it joined its Wi-Fi network.
    private var joinedNetworkAt: TimeInterval?
    private var nextRescue = 0.0
    private var lastNoLinkLog = 0.0
    /// A path was switched to without a fair measurement; compare again soon.
    private var recheckPending = false
    private var peerToPeerRequested = false
    private var peerToPeerRequestedAt = 0.0
    private var primaryChangedAt = 0.0
    private var cableInterfaces: [NWInterface] = []
    /// Takes the iPad's calls while it is on another network.
    private lazy var callReceiver = CallReceiver(queue: linkQueue)
    /// For trying calls at home: `defaults write <bundle id> WiredPad.callsOnly vpn` leaves out
    /// every other path, and `lan` takes only calls to the Mac's address on its own network.
    private var callsOnly: String? { UserDefaults.standard.string(forKey: "WiredPad.callsOnly") }
    /// The search for the iPad is on hold for a call that came in.
    private var answeringCall = false
    /// Links whose handshake has not ended.
    private var opening: [ObjectIdentifier: WireLink] = [:]
    /// Calls still to be answered by the iPad.
    private var calls = 0
    /// Neither end of the call in use goes through a VPN.
    private var callIsLocal = false
    /// Where the iPad was last told that it can call.
    private var sentReach: MacReach?
    private var nextReachCheck = 0.0
    /// Ranks of the links that found the iPad nearby, without USB and without its calls.
    private var nearbyRanks: [Int] { route.ranks.filter { $0 > 0 && $0 != NetworkPath.remote.rank } }
    private var linklessSince: TimeInterval?
    private var usbPausedUntil = 0.0
    /// Whether to send HDR to an iPad whose screen can show it.
    @Published var hdrEnabled = UserDefaults.standard.object(forKey: "WiredPad.hdr") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(hdrEnabled, forKey: "WiredPad.hdr")
            // The display, capture, and encoder all change, so start the session again.
            if running || connecting { stop(); start() }
        }
    }
    private var reconnectWanted = false
    private var reconnectScheduled = false
    private var manuallyStopped = false
    private var retrying = false
    private var connectionGeneration = 0
    private var capture: (any ScreenCapture)?
    private var captureSettings: ScreenCaptureSettings?
    private var captureRestarting = false
    /// The iPad's full screen, which the virtual display was made to fit.
    private var displayHello: DisplayHello?
    /// The video size now shown, as oriented on the iPad, and the one the iPad last asked for.
    private var displaySize: DisplaySize?
    private var wantedSize: DisplaySize?
    private var resizing = false
    private var displayModeName = "native"
    private var displayMemory: DisplayMemory?
    private var displayObserver: NSObjectProtocol?
    private var wakeObservers: [NSObjectProtocol] = []
    /// Since when no device uses the display that is still there.
    private var aloneSince: TimeInterval?
    /// Whether the Mac itself sleeps, however short it is up in between.
    private var asleep = false
    private let captureQueue = DispatchQueue(label: "WiredPad.capture")
    /// The rank of the link in use, for the rate control. Capture queue only.
    private var ratePrimaryRank: Int?
    /// The rate control for other paths. Capture queue only.
    private var nearbyRate = NearbyRate()
    /// The bit rate last written to the log, away from calls. Capture queue only.
    private var loggedNearbyRate = 0
    /// Capture queue only.
    private var decodableRate = DecodableRate()
    /// Whether the last link in use was a call. Capture queue only.
    private var lastPathWasCall = false
    /// The rate control for calls. Capture queue only.
    private var remoteRate = RemoteRate()
    private var loggedRemoteRate = RemoteRate.start
    private var lastFrame = 0.0
    /// The last picture captured, until the iPad has it in full. Capture queue only.
    private var latest: (sample: CMSampleBuffer, time: TimeInterval)?
    private var latestIsHeld = false
    private var refinements = 0
    private var refineTimer: DispatchSourceTimer?
    /// `defaults write <bundle id> WiredPad.logCalls -bool true` logs a call once a second.
    private let logsCalls = UserDefaults.standard.bool(forKey: "WiredPad.logCalls")
    private var callLogAt: TimeInterval = 0
    private var callSkips = 0
    private var callDrops = 0
    private var callFrames = 0
    private var callChange = 0.0
    /// Frames left out since the last look at the bit rate, because too much waited.
    private var leftOut = 0
    /// All frames since then.
    private var offered = 0
    private var callReport = ""
    private var encoder: HardwareVideoEncoder?
    /// Ready for the other sizes of the video on a call, since making one takes a few frames'
    /// time. Capture queue only.
    private var spareEncoders: [HardwareVideoEncoder] = []
    private let sendLock = NSLock()
    private var sendSession: WireSession?
    private var videoTimer: DispatchSourceTimer?
    private var targetFPS = 30
    private var displayMaximumFPS = 60
    private var captureDrops = 0
    /// The encoder whose first captured frame was logged, to see what capture delivers.
    private var loggedFrameEncoder: ObjectIdentifier?
    private var healthySeconds = 0
    private var touchDevice: CoreTouchDevice?
    private var penDevice: CorePenDevice?
    /// The driver that this connection's input devices were made on, zero for none.
    private var inputDriver: UInt64?
    /// The last queued touch or pen report. Each waits for the one before, so reports reach the
    /// devices in the order the iPad sent them even when one packet's sends are still running.
    private var hidSending: Task<Void, Never>?
    private var volumeDevice: CoreVolumeDevice?
    /// The keyboard and trackpad on the iPad's screen.
    private var remoteInput: RemoteInput?
    private var devicePlaysSound = false
    private var devicePlaysSoundFrames = false
    /// For `sendSound` only, which the speaker calls on its own queue.
    private let soundCompressor = SoundCompressor()
    private var speaker: RemoteSpeaker?
    private var brightnessDevice: CoreBrightnessDevice?
    private var batterySource: BatteryPowerSource?
    /// Accessories paired with the iPad, such as Apple Pencil, by the iPad's identifier for them.
    private var accessoryBatterySources: [String: BatteryPowerSource] = [:]
    private var sessionIPadName: String?
    private var lastIPadBrightness: Double?

    /// The replug stops the app for ten seconds on macOS 10.15, and on macOS 11 the display is out of
    /// reach for as long. One that brought no brightness control there is not tried again before the
    /// app or macOS has changed.
    private var replugIsFutile: Bool {
        get { UserDefaults.standard.string(forKey: "replugFutileOn") == Self.versions }
        set { UserDefaults.standard.set(newValue ? Self.versions : nil, forKey: "replugFutileOn") }
    }

    private static let versions = "\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") \(ProcessInfo.processInfo.operatingSystemVersionString)"

    func probeBrightness() {
        guard displayID != 0 else { return }
        let capability = WiredPadNativeBrightnessCapability(displayID)
        brightnessDiagnostic = L10n.tr("mac.brightness.result", capability)
        if #unavailable(macOS 12), capability == 0 { replugIsFutile = true }
        NSLog("WiredPad display %u native brightness capability=%d", displayID, capability)
    }

    private var probeWindow: NSWindow?

    private static let capturesHDR: Bool = if #available(macOS 15, *) { true } else { false }

    func toggleDiagnostics() {
        showDiagnostics.toggle()
        sendDiagnosticsControl()
    }

    private func sendDiagnosticsControl() {
        guard let payload = try? JSONEncoder().encode(DiagnosticsControl(visible: showDiagnostics)) else { return }
        session?.send(.diagnostics, payload)
    }

    private func sendCaptureState(running: Bool) {
        session?.send(.capture, Data([running ? 1 : 0]))
    }

    private var queuedBytes: Int {
        sendLock.lock(); defer { sendLock.unlock() }
        return sendSession?.unackedBytes ?? 0
    }



    func sendTestTouches() {
        guard let touchDevice else { return }
        Task { @MainActor in
            let points = (0..<10).map { index in
                TouchPoint(id: index,
                           x: 0.15 + Double(index % 5) * 0.16,
                           y: 0.35 + Double(index / 5) * 0.3,
                           down: true)
            }
            do {
                try await touchDevice.send(points)
                selfTestStatus = L10n.tr("mac.diagnostics.success")
                try await Task.sleep(nanoseconds: 800_000_000)
                let moved = points.map { TouchPoint(id: $0.id, x: $0.x + 0.02, y: $0.y, down: true) }
                try await touchDevice.send(moved)
                try await Task.sleep(nanoseconds: 800_000_000)
                try await touchDevice.send([])
            } catch {
                selfTestStatus = L10n.tr("mac.diagnostics.failure")
                hidError = error.localizedDescription
            }
        }
    }


    func openTouchProbe() {
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }) else { return }
        if let probeWindow {
            probeWindow.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(contentRect: screen.frame.insetBy(dx: 60, dy: 60),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = L10n.tr("mac.probe.title")
        // This object keeps the window; AppKit must not release it again when it closes.
        window.isReleasedWhenClosed = false
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                               queue: .main) { [weak self] _ in self?.probeWindow = nil }
        let view = NSView(frame: window.contentLayoutRect)
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.darkGray.cgColor
        let movingBar = CALayer()
        movingBar.backgroundColor = if #available(macOS 12, *) { NSColor.systemCyan.cgColor } else { NSColor.cyan.cgColor }
        movingBar.cornerRadius = 8
        movingBar.bounds = CGRect(x: 0, y: 0, width: 80, height: 16)
        movingBar.position = CGPoint(x: 60, y: 150)
        let motion = CABasicAnimation(keyPath: "position.x")
        motion.fromValue = 60
        motion.toValue = max(60, view.bounds.width - 60)
        motion.duration = 1
        motion.autoreverses = true
        motion.repeatCount = .infinity
        movingBar.add(motion, forKey: "motion")
        view.layer?.addSublayer(movingBar)
        view.allowedTouchTypes = .direct
        let label = NSTextField(labelWithString: L10n.tr("mac.probe.instruction"))
        label.textColor = .white
        label.font = .systemFont(ofSize: 24)
        label.alignment = .center
        label.frame = CGRect(x: 20, y: 20, width: view.bounds.width - 40, height: 80)
        label.autoresizingMask = [.width, .maxYMargin]
        view.addSubview(label)
        let recognizer = TouchProbeRecognizer { [weak self] count in
            guard let self else { return }
            self.stats.nativeTouchEvents += 1
            self.stats.maxNativeTouches = max(self.stats.maxNativeTouches, count)
        }
        view.addGestureRecognizer(recognizer)
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        probeWindow = window
    }

    func startAutomatically(connect: Bool = true) {
        RemoteSpeaker.removeLeftovers()
        try? FileManager.default.createDirectory(at: DeviceSigner.directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        sshAgent.start()
        sudoBridge.start()
        signingSetup = signer.setup
        if connect && !manuallyStopped { start() }
    }

    /// Asks the connected iPad to make keys for this Mac, after its user confirms there.
    func setUpSigning() {
        let started = signer.beginSetup { [weak self] answer in
            DispatchQueue.main.async {
                guard let self else { return }
                self.signingSetup = self.signer.setup
                self.signingStatus = answer.error.map { L10n.tr("mac.signing.setup.failed", $0) } ?? ""
                self.sudoState = SudoSetup.state
            }
        }
        signingStatus = started ? L10n.tr("mac.signing.setup.waiting", deviceNoun, biometryName)
            : L10n.tr("mac.signing.setup.noipad", deviceNoun)
    }

    /// Removes the keys, and with them the SSH setup that used them. sudo's copy is removed from
    /// a terminal, so it must be gone first.
    func forgetSigning() {
        refreshSigning()
        guard !SudoSetup.hasInstalledKey else {
            signingStatus = L10n.tr("mac.signing.sudo.first")
            return
        }
        if sshEnabled { setSSH(false) }
        signer.forget()
        signingSetup = nil
        signingStatus = ""
    }

    func setSSH(_ on: Bool) {
        do {
            try on ? SSHConfig.enable() : SSHConfig.disable()
            signingStatus = ""
        } catch {
            signingStatus = L10n.tr("mac.signing.ssh.failed", error.localizedDescription)
        }
        sshEnabled = SSHConfig.isEnabled
    }

    func copiedSudoCommand() {
        signingStatus = L10n.tr("mac.signing.sudo.copied")
    }

    /// Reads the SSH and sudo setup again, which may have changed outside the app.
    func refreshSigning() {
        sshEnabled = SSHConfig.isEnabled
        let previous = sudoState
        sudoState = SudoSetup.state
        if sudoState != previous, signingStatus == L10n.tr("mac.signing.sudo.copied") { signingStatus = "" }
    }

    func listenForHints() {
        networkHints.onHint = { [weak self] state in self?.networkHint(state) }
        networkHints.start()
    }

    func start() {
        guard !running, !connecting else { return }
        manuallyStopped = false
        reconnectWanted = true
        watchForWake()
        connectionGeneration += 1
        let generation = connectionGeneration
        connecting = true
        pendingSessionID = UUID()
        wireless.start()
        listenForHints()
        callReceiver.onCall = { [weak self] link in self?.called(link) }
        refreshPairedPads()
        if !retrying { status = L10n.tr("mac.status.searching", deviceNoun) }
        let callsOnly = callsOnly != nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let fd = callsOnly ? -1 : WiredPadConnectUSB(Wire.port)
            DispatchQueue.main.async {
                guard let self else { if fd >= 0 { close(fd) }; return }
                guard self.connectionGeneration == generation, !self.manuallyStopped else {
                    if fd >= 0 { close(fd) }
                    return
                }
                if fd >= 0 {
                    self.open(USBLink(fd: fd), generation: generation)
                } else if !callsOnly, let pad = self.reachablePairedPad(), let link = self.wifiLink(to: pad, path: nil) {
                    self.wifiAttempts[ObjectIdentifier(link)] = .some(nil)
                    self.open(link, generation: generation)
                } else if self.calls > 0 {
                    self.answeringCall = true
                } else {
                    self.connecting = false
                    self.retrying = true
                    self.status = L10n.tr(String(cString: WiredPadUSBError()), self.deviceNoun)
                    // No cable and no iPad on the network: look over AWDL as well.
                    self.wireless.peerToPeer = true
                    self.scheduleReconnect()
                }
            }
        }
    }

    /// Starts a link's handshake. With no session yet this opens a new one; otherwise the
    /// link joins the running session as another path to the same iPad.
    private func open(_ link: WireLink, generation: Int) {
        guard let sessionID = session?.id ?? pendingSessionID else { link.close(); return }
        let received = session.map { current in sessionQueue.sync { current.receivedSequence } } ?? 0
        let hello = LinkHello(sessionID: sessionID, macID: PairingStore.deviceID,
                              macName: Host.current().localizedName ?? "Mac",
                              kind: link.kind, received: received, resume: session != nil,
                              letsVideoGrow: true)
        if session == nil { status = L10n.tr("mac.status.negotiating", deviceNoun) }
        let isCall = (link as? NetworkLink)?.isCall == true
        opening[ObjectIdentifier(link)] = link
        LinkHandshake.client(link, hello: hello, started: isCall, timeout: isCall ? 8 : 4) { [weak self] welcome in
            DispatchQueue.main.async {
                guard let self else { link.close(); return }
                self.opening[ObjectIdentifier(link)] = nil
                if isCall { return self.answered(link, welcome: welcome, generation: generation) }
                if link.kind == .usb {
                    self.usbAttempting = false
                } else {
                    self.wifiTarget = self.wifiAttempts.removeValue(forKey: ObjectIdentifier(link)) ?? nil
                }
                guard let welcome, self.connectionGeneration == generation, !self.manuallyStopped else {
                    linkLog.info("\(link.kind.rawValue, privacy: .public) handshake failed")
                    link.close()
                    if self.session == nil, self.connectionGeneration == generation, !self.manuallyStopped {
                        if self.calls > 0 {
                            // Bonjour can still list an iPad that has left, and it calls meanwhile.
                            self.answeringCall = true
                        } else {
                            self.status = L10n.tr("mac.error.handshake", self.deviceNoun)
                            self.disconnect()
                        }
                    }
                    if link.kind == .wifi {
                        let now = ProcessInfo.processInfo.systemUptime
                        self.nextWiFiAttempt = now + 1
                        // An unavailable path waits before it is tried again, so the next one
                        // gets its turn; Wi-Fi LAN comes back soonest.
                        if let target = self.wifiTarget { self.pathRetry[target] = now + (target == .wifiLAN ? 5 : 10) }
                        if self.trial?.started == nil, self.trial != nil {
                            self.trial = nil
                            let onAWDL = self.route.ranks.contains(NetworkPath.peerToPeer.rank)
                            self.nextTrial = now + (onAWDL ? (self.justJoinedNetwork(at: now) ? 2 : 15) : 120)
                        }
                    }
                    return
                }
                self.accept(link, welcome: welcome, generation: generation)
            }
        }
    }

    /// An iPad on another network called, and has proven its pairing key.
    /// Ends the attempts that belong to a session given up. One that still got through would make
    /// the iPad drop the session that took its place.
    private func closeOpening() {
        let links = opening.values
        opening = [:]
        for link in links { link.close() }
    }

    private func called(_ link: NetworkLink) {
        guard !manuallyStopped, callsOnly.map({ ($0 == "lan") == (link.interfaceClass != .other) }) ?? true else { link.close(); return }
        if session == nil, !connecting {
            // The search starts over every other second, which would cut the call off.
            closeOpening()
            connecting = true
            answeringCall = true
            connectionGeneration += 1
            pendingSessionID = UUID()
            calls = 0
        }
        calls += 1
        open(link, generation: connectionGeneration)
    }

    /// The iPad calls every address it knows at once and goes on with one of them, so a call
    /// that ends here says nothing about the others.
    private func answered(_ link: WireLink, welcome: LinkWelcome?, generation: Int) {
        guard connectionGeneration == generation, !manuallyStopped else { link.close(); return }
        calls -= 1
        if let welcome, pairing.key(for: welcome.iPadID) != nil {
            accept(link, welcome: welcome, generation: generation)
        } else {
            link.close()
        }
        if session != nil {
            answeringCall = false
        } else if answeringCall, calls == 0 {
            disconnect()
        }
    }

    /// Tells the iPad where to call this Mac once it is on another network.
    private func sendReach(at now: TimeInterval) {
        guard now >= nextReachCheck else { return }
        nextReachCheck = now + 5
        guard let reach = callReceiver.reach, reach != sentReach,
              let data = try? JSONEncoder().encode(reach) else { return }
        sentReach = reach
        session?.send(.reach, data)
    }

    private func accept(_ link: WireLink, welcome: LinkWelcome, generation: Int) {
        var path: NetworkPath?
        if let network = link as? NetworkLink, network.isCall {
            let local: [InterfaceClass] = [.wired, .wifi]
            callIsLocal = local.contains(network.interfaceClass) && welcome.interface.map(local.contains) == true
            path = .remote
            linkLog.info("the iPad called over \(network.isDatagram ? "UDP" : "TCP", privacy: .public) on \(network.interface?.name ?? "?", privacy: .public)")
        } else if let network = link as? NetworkLink {
            let local = network.interfaceClass
            // The USB cable carries a network of its own, which goes away with the cable.
            // Leave it out; USB is used directly.
            if local == .wired, let interface = network.interface,
               !LocalInterfaces.networkPorts().contains(interface.name) {
                linkLog.info("skipping the USB cable's network on \(interface.name, privacy: .public)")
                cableInterfaces.append(interface)
                link.close()
                if session == nil {
                    // It was the only attempt. Search again without that network.
                    let cables = cableInterfaces
                    disconnect()
                    cableInterfaces = cables
                }
                return
            }
            let found = NetworkPath(mac: local, iPad: welcome.interface)
            let now = ProcessInfo.processInfo.systemUptime
            // Asked for one path but got another: the one asked for is not there right now.
            if let target = wifiTarget, target != found { pathRetry[target] = now + 30 }
            // One Wi-Fi link at a time, except a second one on another path while trying it out.
            let networkRanks = nearbyRanks
            // When the iPad joins its network it drops AWDL, which often comes back before
            // Wi-Fi LAN does; Wi-Fi LAN arriving then is tried at once rather than turned away.
            let joining = found == .wifiLAN && trial == nil && justJoinedNetwork(at: now)
                && networkRanks == [NetworkPath.peerToPeer.rank]
            if session != nil, !networkRanks.isEmpty {
                guard joining || (trial != nil && trial?.started == nil), !networkRanks.contains(found.rank) else {
                    link.close()
                    if trial?.started == nil { trial = nil }
                    return
                }
                trial = (found, now, trial?.onUSB ?? (route.primaryRank == 0))
            } else if trial?.path == found, trial?.started == nil {
                // The path being tried became the only one: nothing left to compare.
                trial = nil
            }
            path = found
            // AWDL slows the network, so check sooner whether Wi-Fi LAN is back.
            if found == .peerToPeer, trial == nil { nextTrial = now + (justJoinedNetwork(at: now) ? 0 : 15) }
            linkLog.info("Wi-Fi link runs over \(String(describing: found), privacy: .public)")
        }
        let rank = path?.rank ?? 0
        if let session {
            guard welcome.iPadID == sessionIPadID, welcome.sessionID == session.id else { link.close(); return }
            guard welcome.resumed else {
                // The iPad no longer has this session, so start over.
                link.close()
                status = L10n.tr("mac.status.reconnecting")
                reconnectWanted = true
                disconnect()
                return
            }
            sessionQueue.async {
                // The iPad calls again only after the call before has ended for it.
                if path == .remote { session.drop(rank: rank) }
                session.attach(link, peerReceived: welcome.received, rank: rank)
            }
        } else {
            guard !welcome.resumed, welcome.sessionID == pendingSessionID else { link.close(); return }
            let created = WireSession(id: welcome.sessionID, queue: sessionQueue)
            // Off by default: acknowledgements over USB come back at once, so little is in
            // flight when the cable goes, and an idle Wi-Fi link takes over without a stall.
            // `defaults write <bundle id> WiredPad.standbyFillKbps <n>` turns filler on.
            let fillKbps = UserDefaults.standard.object(forKey: "WiredPad.standbyFillKbps") as? Int ?? 0
            created.standbyFillRate = fillKbps * 1000 / 8
            created.onMessage = { [weak self] type, data in self?.handleMessage(type, data, generation: generation) }
            created.onLinksChanged = { [weak self, weak created] status in
                let details = created.map { L10n.tr("mac.diagnostics.links", $0.handovers, $0.resentPackets,
                                                    $0.duplicatePackets) } ?? ""
                DispatchQueue.main.async { self?.linksChanged(status, details: details) }
            }
            session = created
            sessionIPadID = welcome.iPadID
            aloneSince = nil
            sessionIPadName = welcome.iPadName
            signer.connect({ [weak created] type, data in created?.send(type, data) }, iPadID: welcome.iPadID)
            sendLock.lock(); sendSession = created; sendLock.unlock()
            sessionQueue.async { created.attach(link, peerReceived: welcome.received, rank: rank) }
            nextTrial = ProcessInfo.processInfo.systemUptime + 20
            nextReachCheck = 0
            wireless.peerToPeer = false
            startLinkMonitor()
        }
        if link.kind == .usb, pairing.key(for: welcome.iPadID) == nil {
            session?.send(.pairingRequest, Data())
        }
    }

    private func linksChanged(_ status: WireSession.LinkStatus, details: String) {
        let wirelessBefore = route.primaryRank.map { $0 > NetworkPath.wiredLAN.rank } ?? false
        if status.primaryRank != route.primaryRank {
            primaryChangedAt = ProcessInfo.processInfo.systemUptime
            let rank = status.primaryRank
            captureQueue.async { [weak self] in
                // A new path has its own quickest round trip.
                self?.ratePrimaryRank = rank
                self?.nearbyRate = NearbyRate()
                self?.remoteRate = RemoteRate()
            }
            // Wi-Fi carries far less than a cable. Start it at a rate it can take, rather than
            // let the queue grow until the rate control catches up.
            captureQueue.async { [weak self] in
                // Any other path has room for the full size.
                if rank != nil, rank != NetworkPath.remote.rank, let self, let encoder = self.encoder {
                    if encoder.scale != 1, let full = self.spareEncoders.first(where: { $0.scale == 1 }) {
                        full.takeOver(from: encoder)
                        self.encoder = full
                        self.latestIsHeld = true
                    }
                    self.spareEncoders = []
                }
                self?.encoder?.keyFrameSeconds = rank == NetworkPath.remote.rank ? RemoteRate.keyFrameSeconds : 2
            }
            if rank == NetworkPath.remote.rank {
                captureQueue.async { [weak self] in
                    guard let encoder = self?.encoder else { return }
                    encoder.setBitRate(min(encoder.bitRate, RemoteRate.start), floor: RemoteRate.floor)
                }
            } else if let rank, rank > NetworkPath.wiredLAN.rank {
                captureQueue.async { [weak self] in
                    guard let self, let encoder = self.encoder else { return }
                    // What a call came down to says nothing about the Wi-Fi at home.
                    if self.lastPathWasCall {
                        encoder.setBitRate(NearbyRate.start)
                    } else if !wirelessBefore {
                        encoder.setBitRate(min(encoder.bitRate, NearbyRate.start))
                    }
                }
            }
            if let rank { captureQueue.async { [weak self] in self?.lastPathWasCall = rank == NetworkPath.remote.rank } }
        }
        route = status
        stats.links = details
        if status.usb || status.wifi {
            linklessSince = nil
        } else if linklessSince == nil {
            linklessSince = ProcessInfo.processInfo.systemUptime
            remoteInput?.releaseAll()
            self.status = L10n.tr("mac.status.reconnecting")
        }
    }

    /// While a session runs, keeps a second path ready: USB whenever the cable is in, and
    /// Wi-Fi whenever this iPad is paired and reachable.
    private func startLinkMonitor() {
        linkMonitor?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.checkLinks()
        }
        // Common modes, so it keeps running while the menu bar menu is open.
        RunLoop.main.add(timer, forMode: .common)
        linkMonitor = timer
    }

    private func checkLinks() {
        guard let session, let iPadID = sessionIPadID else { return }
        // Give a lost path time to come back, for example while the iPad joins a network, so
        // the session resumes instead of starting over.
        if let linklessSince, ProcessInfo.processInfo.systemUptime - linklessSince > WireSession.patience {
            reconnectWanted = true
            aloneSince = linklessSince
            disconnect()
            removeIdleDisplay()
            return
        }
        sendCapsLock()
        if callsOnly != nil {
            sendReach(at: ProcessInfo.processInfo.systemUptime)
            for rank in route.ranks where rank != NetworkPath.remote.rank && sentReach != nil {
                sessionQueue.async { session.drop(rank: rank) }
            }
            return
        }
        let generation = connectionGeneration
        if !route.usb, !usbAttempting, ProcessInfo.processInfo.systemUptime >= usbPausedUntil {
            usbAttempting = true
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let fd = WiredPadConnectUSB(Wire.port)
                DispatchQueue.main.async {
                    guard let self, fd >= 0, self.session === session else {
                        if fd >= 0 { close(fd) }
                        self?.usbAttempting = false
                        return
                    }
                    self.open(USBLink(fd: fd), generation: generation)
                }
            }
        }
        let now = ProcessInfo.processInfo.systemUptime
        sendReach(at: now)
        let remote = NetworkPath.remote
        let onCall = route.ranks.contains(remote.rank)
        if onCall, route.primaryRank != remote.rank, now - primaryChangedAt >= 5 {
            // The iPad is back, and calls again should it leave.
            sessionQueue.async { session.drop(rank: remote.rank) }
        }
        sessionQueue.async { [weak self] in
            let delays = session.worstDelays()
            DispatchQueue.main.async { self?.record(delays, at: now) }
        }
        // One Wi-Fi link at a time, on the steadiest path known. While USB carries the session,
        // another path is tried for a few seconds now and then, and the steadier one is kept.
        let networkRanks = nearbyRanks
        let onUSB = route.primaryRank == 0
        var attempt: NetworkPath?
        /// With no Wi-Fi link at all, every path is tried at once and the first one up is used.
        var parallel: [NetworkPath] = []
        if let current = trial {
            if let started = current.started {
                // A trial run on USB ends early if USB goes away, so the link in use is kept.
                // A network path next to AWDL cannot be measured fairly, so it is moved to as
                // soon as it answers steadily; there is nothing more to learn by waiting.
                let unfair = current.path != .peerToPeer && route.ranks.contains(NetworkPath.peerToPeer.rank)
                    && Self.cleanScore(pathScores[current.path], at: now) == nil
                    && score(rank: current.path.rank, since: started + 2) != nil
                if now - started >= 2, !route.ranks.contains(current.path.rank) {
                    // The path being tried went away, as Wi-Fi LAN may just after the iPad joins
                    // its network: try it again soon rather than judge it.
                    trial = nil
                    nextTrial = now + (justJoinedNetwork(at: now) ? 2 : 15)
                } else if now - started >= 10 || unfair || (current.onUSB && !onUSB) {
                    finishTrial(session: session, at: now)
                }
            } else if !wifiAttempting {
                attempt = current.path
            }
        } else if networkRanks.isEmpty {
            let pending = Set(wifiAttempts.values.compactMap { $0 })
            parallel = Self.macPaths.filter { isAvailable($0, at: now) && !pending.contains($0) }
            if onCall {
                // Look for the iPad nearby only once it shows up there. AWDL would slow the
                // network that carries the call.
                let near = networkHints.isNear(iPadID), found = near || wireless.sessionPads[iPadID] != nil
                parallel.removeAll { $0 == .peerToPeer ? !near : !found }
            }
        } else if networkRanks.count > 1 {
            // Two came up at once: keep the steadier one, or the preferred one before any are
            // measured.
            let attached = networkRanks.compactMap(NetworkPath.init(rank:))
            let keep = attached.min { a, b in
                (pathScores[a]?.ms ?? 200 + Double(Self.macPaths.firstIndex(of: a) ?? 9))
                    < (pathScores[b]?.ms ?? 200 + Double(Self.macPaths.firstIndex(of: b) ?? 9))
            }
            for path in attached where path != keep { sessionQueue.async { session.drop(rank: path.rank) } }
        } else if networkRanks.count == 1, let current = NetworkPath(rank: networkRanks[0]) {
            // Judge a Wi-Fi link in use only once it has settled after taking over. When it gets
            // much worse than it usually is, for example as both devices move away from the
            // router, try the other path: a direct AWDL link may be better by then.
            // The first seconds after connecting or switching are often slow; starting AWDL then
            // would slow the network for a minute and feed the problem.
            let settled = now - primaryChangedAt >= 30
            let usual = pathScores[current]?.ms ?? 100
            let struggling = !onUSB && settled && now >= nextRescue
                && (score(rank: current.rank, since: max(now - 8, primaryChangedAt + 5)) ?? 0) > max(300, usual * 2.5)
            if struggling { nextRescue = now + 30 }
            // Paths are compared now and then, both ways. Without USB, only from AWDL (trying a
            // network path does not disturb the AWDL link), or to re-check a path just switched
            // to without numbers for it.
            let onAWDL = current == .peerToPeer
            if ((onUSB || onAWDL || recheckPending) && now >= nextTrial) || struggling {
                recheckPending = false
                if let solo = score(rank: current.rank, since: now - 10) { pathScores[current] = (solo, now) }
                attempt = Self.macPaths.first { path in
                    path != current && isAvailable(path, at: now)
                        && (struggling || onAWDL || pathScores[path].map { now - $0.at > 600 } ?? true)
                        && !(onAWDL && !struggling && Self.cleanScore(pathScores[path], at: now)
                             .map { $0 >= (pathScores[current]?.ms ?? .infinity) * 0.8 } == true)
                }
                if let attempt { trial = (attempt, nil, onUSB) } else { nextTrial = now + (onAWDL ? 120 : 600) }
            }
        }
        let awdl = NetworkPath.peerToPeer
        let pendingAWDL = wifiAttempts.values.contains(awdl)
        requestPeerToPeer(attempt == awdl || parallel.contains(awdl) || pendingAWDL || trial?.path == awdl
                              || route.ranks.contains(awdl.rank),
                          session: session, at: now)
        let pad = wireless.sessionPads[iPadID] ?? wireless.lastSeenPads[iPadID]
        func connect(_ path: NetworkPath) -> Bool {
            // For Wi-Fi LAN, go straight to the address the iPad gave over Bluetooth.
            let direct = path == .wifiLAN ? hintedEndpoint : nil
            guard let pad, let link = wifiLink(to: pad, path: path, endpoint: direct) else { return false }
            wifiAttempts[ObjectIdentifier(link)] = path
            linkLog.info("connecting \(String(describing: path), privacy: .public) link to \(pad.name, privacy: .public)")
            open(link, generation: generation)
            return true
        }
        // The iPad offers AWDL only while asked, and needs a moment to start offering it.
        // Off its network, the iPad offers AWDL on its own, so there is nothing to wait for.
        let awdlReady = now - peerToPeerRequestedAt >= 1.5 || iPadOffNetwork
        if networkRanks.isEmpty, now - lastNoLinkLog >= 3 {
            lastNoLinkLog = now
            let retry = pathRetry.map { "\($0.key)+\(Int($0.value - now))" }.joined(separator: ",")
            linkLog.info("no Wi-Fi link: trial=\(String(describing: self.trial?.path), privacy: .public) pending=\(self.wifiAttempts.count) retry=\(retry, privacy: .public) pad=\(pad != nil) parallel=\(parallel.map { String(describing: $0) }.joined(separator: ","), privacy: .public)")
        }
        if !parallel.isEmpty, now >= nextWiFiAttempt {
            for path in parallel where path != awdl || awdlReady { _ = connect(path) }
        } else if attempt == awdl, !awdlReady {
            // Wait for the iPad, keeping the trial.
        } else if let attempt, !wifiAttempting, now >= nextWiFiAttempt, connect(attempt) {
        } else if attempt != nil, trial?.started == nil {
            trial = nil
        }
    }

    /// Diagnostics: drops the USB path for five seconds so the move to Wi-Fi and back can be
    /// checked without unplugging the cable.
    func testHandover() {
        guard let session, route.usb, route.wifi else { return }
        usbPausedUntil = ProcessInfo.processInfo.systemUptime + 5
        sessionQueue.async { session.drop(.usb) }
    }

    private func reachablePairedPad() -> WirelessDirectory.NearbyPad? {
        pairing.peers.lazy.compactMap { self.wireless.sessionPads[$0.id] }.first
    }

    /// Paths this Mac can open, in the order they are tried before anything is measured.
    /// Wi-Fi LAN comes before AWDL: once AWDL is up it slows the Wi-Fi network for close to a
    /// minute, so measuring Wi-Fi LAN first keeps that measurement fair. Wi-Fi Aware is not
    /// available on macOS.
    private static let macPaths: [NetworkPath] = [.wiredLAN, .wifiLAN, .peerToPeer]

    private func requestPeerToPeer(_ wanted: Bool, session: WireSession, at now: TimeInterval) {
        guard wanted != peerToPeerRequested else { return }
        peerToPeerRequested = wanted
        peerToPeerRequestedAt = now
        // Look for the iPad over AWDL too, and have it offer AWDL.
        wireless.peerToPeer = wanted
        session.send(.peerToPeer, Data([wanted ? 1 : 0]))
    }

    private func isAvailable(_ path: NetworkPath, at now: TimeInterval) -> Bool {
        (pathRetry[path] ?? 0) <= now && (path != .wiredLAN || interfaces.hasWiredNetwork)
            && (path != .wifiLAN || !iPadOffNetwork)
    }

    /// Acts on the iPad's word that it joined or left its Wi-Fi network, without waiting for a
    /// link to time out or for Bonjour to notice.
    private func networkHint(_ state: NetworkHint.State) {
        guard let session, state.deviceID.uuidString == sessionIPadID else { return }
        hintedEndpoint = state.address.flatMap { address in
            state.port.flatMap(NWEndpoint.Port.init(rawValue:)).map { .hostPort(host: .ipv4(address), port: $0) }
        }
        guard state.onWiFiNetwork == iPadOffNetwork else {
            // The address came in after the iPad joined: try it now if Wi-Fi LAN is not up yet.
            if hintedEndpoint != nil, !route.ranks.contains(NetworkPath.wifiLAN.rank) {
                nextTrial = 0
                checkLinks()
            }
            return
        }
        iPadOffNetwork = !state.onWiFiNetwork
        linkLog.info("iPad \(self.iPadOffNetwork ? "left" : "joined", privacy: .public) its Wi-Fi network (Bluetooth)")
        let lan = NetworkPath.wifiLAN
        if iPadOffNetwork {
            // Its Wi-Fi LAN link cannot carry on; close it now so another path takes over.
            if route.ranks.contains(lan.rank) { sessionQueue.async { session.drop(rank: lan.rank) } }
        } else {
            joinedNetworkAt = ProcessInfo.processInfo.systemUptime
            pathRetry[lan] = nil
            nextWiFiAttempt = 0
            // On AWDL: try Wi-Fi LAN right away, and measure it afresh.
            if route.ranks.contains(NetworkPath.peerToPeer.rank) {
                nextTrial = 0
                pathScores[lan] = nil
            }
        }
        checkLinks()
    }

    private func justJoinedNetwork(at now: TimeInterval) -> Bool {
        !iPadOffNetwork && joinedNetworkAt.map { now - $0 < 30 } == true
    }

    /// The available path with the best measurement; unmeasured paths in their default order.
    private func preferredPath(at now: TimeInterval) -> NetworkPath? {
        let candidates = Self.macPaths.enumerated().filter { isAvailable($0.element, at: now) }
        return candidates.min { a, b in
            func value(_ item: (offset: Int, element: NetworkPath)) -> Double {
                pathScores[item.element].map(\.ms) ?? 200 + Double(item.offset)
            }
            return value(a) < value(b)
        }?.element
    }

    private func record(_ delays: [Int: Double], at now: TimeInterval) {
        for (rank, ms) in delays { qualitySamples[rank, default: []].append((now, ms)) }
        for rank in qualitySamples.keys { qualitySamples[rank]?.removeAll { now - $0.time > 30 } }
    }

    /// How steady a link has been: the 90th percentile of its slowest responses, in ms.
    private func score(rank: Int, since: TimeInterval) -> Double? {
        let values = (qualitySamples[rank] ?? []).filter { $0.time >= since }.map(\.ms).sorted()
        guard values.count >= 4 else { return nil }
        return values[values.count * 9 / 10]
    }

    /// Ends a trial: keeps the steadier of the two Wi-Fi links and closes the other. The new
    /// path has to be clearly better to win, so measurement noise does not cause churn.
    private func finishTrial(session: WireSession, at now: TimeInterval) {
        guard let current = trial, let started = current.started else { return }
        trial = nil
        nextTrial = now + 600
        let others = nearbyRanks.filter { $0 != current.path.rank }
        guard let otherRank = others.first, let other = NetworkPath(rank: otherRank) else { return }
        let measured = score(rank: current.path.rank, since: started + 2)
        // No path is preferred; the steadier one wins. A network path measured while AWDL is
        // in use looks worse than it is, because AWDL slows the network, so for it only a
        // measurement taken without AWDL counts.
        let nextToAWDL = other == .peerToPeer && current.path != .peerToPeer
        let tried = nextToAWDL ? Self.cleanScore(pathScores[current.path], at: now) : measured
        if !nextToAWDL, let measured { pathScores[current.path] = (measured, now) }
        let known = pathScores[other]?.ms ?? score(rank: otherRank, since: started)
        let kept: NetworkPath
        if current.onUSB, route.primaryRank != 0,
           route.primaryRank == current.path.rank || route.primaryRank == other.rank {
            // USB went away during the trial: keep whichever link the session moved to.
            kept = route.primaryRank == current.path.rank ? current.path : other
        } else if nextToAWDL, tried == nil, measured != nil {
            // No fair number for the network path: move to it to measure it without AWDL, and
            // compare again shortly.
            kept = current.path
            recheckPending = true
            nextTrial = now + 60
        } else if let tried, let known {
            kept = tried < known * 0.8 ? current.path : other
        } else {
            // Without numbers for one side, keep the side that has them.
            kept = tried != nil ? current.path : other
        }
        let dropped = kept == other ? current.path : other
        // AWDL slows the network, so a network path is tried again sooner from it.
        if kept == .peerToPeer { nextTrial = now + 120 } else { joinedNetworkAt = nil }
        linkLog.info("path trial: \(String(describing: current.path), privacy: .public) \(tried ?? measured ?? -1, format: .fixed(precision: 0)) ms, \(String(describing: other), privacy: .public) \(self.pathScores[other]?.ms ?? -1, format: .fixed(precision: 0)) ms; keeping \(String(describing: kept), privacy: .public)")
        sessionQueue.async { session.drop(rank: dropped.rank) }
    }

    /// A network path's measurement if it is recent enough to go by. Conditions on the network
    /// change quickly, and while AWDL is in use there is no way to measure it fairly, so an old
    /// number is not trusted: the path is tried again instead.
    private static func cleanScore(_ entry: (ms: Double, at: TimeInterval)?, at now: TimeInterval) -> Double? {
        guard let entry, now - entry.at < 120 else { return nil }
        return entry.ms
    }

    /// A link to the iPad restricted to one path, or to any path when `path` is nil.
    private func wifiLink(to pad: WirelessDirectory.NearbyPad, path: NetworkPath?,
                          endpoint: NWEndpoint? = nil) -> NetworkLink? {
        guard let key = pairing.key(for: pad.id) else { return nil }
        let parameters = SecureTransport.clientParameters(identity: PairingStore.deviceID, key: key)
        parameters.prohibitedInterfaces = cableInterfaces
        switch path {
        case .wiredLAN:
            parameters.includePeerToPeer = false
            parameters.requiredInterfaceType = .wiredEthernet
        case .peerToPeer:
            // AWDL rides on the Wi-Fi radio, so rule out the network interfaces themselves.
            parameters.includePeerToPeer = true
            parameters.prohibitedInterfaceTypes = [.wiredEthernet]
            parameters.prohibitedInterfaces = cableInterfaces + interfaces.network
        case .wifiLAN:
            parameters.includePeerToPeer = false
            parameters.requiredInterfaceType = .wifi
        case .wifiAware, .remote, nil:
            break
        }
        let link = NetworkLink(kind: .wifi, connection: NWConnection(to: endpoint ?? pad.endpoint, using: parameters),
                               queue: linkQueue)
        link.closesWhenWaiting = true
        return link
    }

    private func refreshPairedPads() {
        pairedPads = pairing.peers
        guard !manuallyStopped, reconnectWanted || connecting || session != nil else { return }
        callReceiver.start(keys: Dictionary(uniqueKeysWithValues: pairedPads.compactMap { pad in
            pairing.key(for: pad.id).map { (pad.id, $0) }
        }))
    }

    func forget(_ pad: PairingStore.Peer) {
        pairing.remove(peerID: pad.id)
        refreshPairedPads()
    }

    /// Pairs with an iPad over Wi-Fi. Both screens show a six-digit code; the person confirms
    /// on each device that they match.
    func pair(with pad: WirelessDirectory.NearbyPad) {
        pairingClient?.cancel()
        let client = PairingClient(endpoint: pad.endpoint, store: pairing)
        client.onCode = { [weak client] code, name in
            NSApp.comeForward()
            let alert = NSAlert()
            alert.messageText = L10n.tr("mac.pair.title", name)
            alert.informativeText = L10n.tr("mac.pair.message", name, code)
            alert.addButton(withTitle: L10n.tr("mac.pair.confirm"))
            alert.addButton(withTitle: L10n.tr("mac.pair.cancel"))
            if alert.runModal() == .alertFirstButtonReturn { client?.approve() } else { client?.cancel() }
        }
        client.onFinish = { [weak self] outcome in
            guard let self else { return }
            self.pairingClient = nil
            self.refreshPairedPads()
            switch outcome {
            case .paired:
                if !self.running, !self.connecting { self.start() }
            case .failed:
                let alert = NSAlert()
                alert.messageText = L10n.tr("mac.pair.failed")
                alert.runModal()
            case .cancelled:
                break
            }
        }
        pairingClient = client
        client.start()
    }

    private func handleMessage(_ type: UInt8, _ payload: Data, generation: Int) {
        // macOS's HiDPI modes have twice the points in pixels, never three times, so the
        // display gets that even for a 3x iPhone; its own points would give the display
        // modes that disagree, and touches would land two-thirds of the way out.
        switch type {
        case WireType.hello.rawValue:
            guard let hello = try? JSONDecoder().decode(DisplayHello.self, from: payload),
                  hello.protocolVersion == Wire.version,
                  !hello.hardwareDecoders.isEmpty,
                  (640...4096).contains(hello.width),
                  (480...4096).contains(hello.height),
                  hello.width.isMultiple(of: 2), hello.height.isMultiple(of: 2),
                  (320...2048).contains(hello.logicalWidth),
                  (240...2048).contains(hello.logicalHeight),
                  hello.logicalWidth <= hello.width,
                  hello.logicalHeight <= hello.height,
                  (30...120).contains(hello.maximumFramesPerSecond),
                  (200...400).contains(hello.pixelsPerInch) else {
                DispatchQueue.main.async {
                    guard self.connectionGeneration == generation, !self.manuallyStopped else { return }
                    self.status = L10n.tr("mac.error.displayhello", self.deviceNoun); self.disconnect()
                }
                return
            }
            let shown = DisplayHello(width: hello.width, height: hello.height,
                                     logicalWidth: hello.width / 2, logicalHeight: hello.height / 2,
                                     protocolVersion: hello.protocolVersion,
                                     hardwareDecoders: hello.hardwareDecoders,
                                     maximumFramesPerSecond: hello.maximumFramesPerSecond,
                                     pixelsPerInch: hello.pixelsPerInch, edrHeadroom: hello.edrHeadroom,
                                     wideColor: hello.wideColor, deviceKind: hello.deviceKind, folds: hello.folds)
            DispatchQueue.main.async {
                guard self.connectionGeneration == generation, !self.manuallyStopped, !self.running else { return }
                if let kind = hello.deviceKind, ["iPad", "iPhone"].contains(kind), kind != self.deviceNoun {
                    self.deviceNoun = kind
                    UserDefaults.standard.set(kind, forKey: "WiredPad.deviceKind")
                }
                self.deviceShowsDeck = hello.showsDeck == true
                self.devicePlaysSound = hello.playsSound == true
                self.devicePlaysSoundFrames = hello.playsSoundFrames == true
                self.deviceBiometry = hello.biometry
                UserDefaults.standard.set(hello.biometry, forKey: "WiredPad.deviceBiometry")
                self.deviceSupportsHDR = Self.capturesHDR && (hello.edrHeadroom ?? 1) > 1 && hello.wideColor == true
                    && hello.hardwareDecoders.contains("hevc")
                UserDefaults.standard.set(self.deviceSupportsHDR, forKey: "WiredPad.deviceHDR")
                Task { await self.beginDisplay(hello: shown, generation: generation) }
            }
        case WireType.displaySize.rawValue:
            guard let size = try? JSONDecoder().decode(DisplaySize.self, from: payload),
                  (240...DisplaySize.limit).contains(size.width), (240...DisplaySize.limit).contains(size.height),
                  size.width.isMultiple(of: 2), size.height.isMultiple(of: 2),
                  (120...2048).contains(size.logicalWidth), (120...2048).contains(size.logicalHeight),
                  size.logicalWidth <= size.width, size.logicalHeight <= size.height else { return }
            let shown = DisplaySize(width: size.width, height: size.height,
                                    logicalWidth: size.width / 2, logicalHeight: size.height / 2)
            DispatchQueue.main.async {
                guard self.connectionGeneration == generation else { return }
                self.wantedSize = shown
                Task { await self.applyWantedSize() }
            }
        case WireType.touches.rawValue:
            if let packet = try? JSONDecoder().decode(TouchPacket.self, from: payload) {
                DispatchQueue.main.async { self.applyTouches(packet.points) }
            }
        case WireType.pen.rawValue:
            if let packet = try? JSONDecoder().decode(PenPacket.self, from: payload) {
                DispatchQueue.main.async { self.applyPen(packet.samples) }
            }
        case WireType.penDoubleTap.rawValue:
            DispatchQueue.main.async { self.applyPenDoubleTap() }
        case WireType.heldKeys.rawValue:
            if let keys = try? JSONDecoder().decode(HeldKeys.self, from: payload) {
                DispatchQueue.main.async {
                    self.remoteInput?.apply(keys)
                    // macOS has it a moment after the key.
                    guard keys.usages.contains(RemoteInput.capsLock) else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + RemoteInput.capsLockHold) { self.sendCapsLock() }
                }
            }
        case WireType.trackpad.rawValue:
            if let event = try? JSONDecoder().decode(TrackpadEvent.self, from: payload) {
                DispatchQueue.main.async { self.remoteInput?.apply(event) }
            }
        case WireType.soundVolume.rawValue:
            guard let volume = try? JSONDecoder().decode(SoundVolume.self, from: payload),
                  (0...1).contains(volume.level) else { return }
            DispatchQueue.main.async { self.speaker?.setVolume(volume.level) }
        case WireType.volumeStep.rawValue:
            guard let step = try? JSONDecoder().decode(VolumeStep.self, from: payload),
                  step.direction == 1 || step.direction == -1 else { return }
            DispatchQueue.main.async {
                guard let volumeDevice = self.volumeDevice else {
                    self.volumeError = L10n.tr("mac.error.volumedevice")
                    return
                }
                linkLog.info("volume key \(step.direction) from the iPad")
                Task {
                    do {
                        try await volumeDevice.send(step.direction)
                        self.volumeError = nil
                    } catch {
                        self.volumeError = error.localizedDescription
                    }
                }
            }
        case WireType.brightnessState.rawValue:
            guard let state = try? JSONDecoder().decode(BrightnessLevel.self, from: payload),
                  state.value.isFinite, (0...1).contains(state.value) else { return }
            DispatchQueue.main.async {
                guard self.connectionGeneration == generation else { return }
                self.lastIPadBrightness = state.value
                guard let device = self.brightnessDevice else { return }
                Task { await device.reportFromIPad(state.value) }
            }
        case WireType.battery.rawValue:
            guard let state = try? JSONDecoder().decode(BatteryState.self, from: payload),
                  state.level.isFinite, (0...1).contains(state.level) else { return }
            DispatchQueue.main.async {
                guard self.connectionGeneration == generation, let id = self.sessionIPadID else { return }
                let name = self.sessionIPadName.flatMap { $0.isEmpty ? nil : $0 } ?? self.deviceNoun
                if self.batterySource == nil {
                    self.batterySource = BatteryPowerSource(identifier: id, name: name)
                }
                self.batterySource?.update(state, name: name)
            }
        case WireType.accessoryBatteries.rawValue:
            guard let message = try? JSONDecoder().decode(AccessoryBatteries.self, from: payload) else { return }
            let accessories = message.accessories.filter { $0.state.level.isFinite && (0...1).contains($0.state.level) }
            DispatchQueue.main.async {
                guard self.connectionGeneration == generation, let iPadID = self.sessionIPadID else { return }
                let present = Set(accessories.map(\.id))
                self.accessoryBatterySources = self.accessoryBatterySources.filter { present.contains($0.key) }
                for accessory in accessories {
                    if self.accessoryBatterySources[accessory.id] == nil {
                        self.accessoryBatterySources[accessory.id] = BatteryPowerSource(
                            identifier: "\(iPadID)-\(accessory.id)", name: accessory.name,
                            category: accessory.category, transport: "Bluetooth LE",
                            vendorID: accessory.vendorID, productID: accessory.productID)
                    }
                    self.accessoryBatterySources[accessory.id]?.update(accessory.state, name: accessory.name)
                }
            }
        case WireType.telemetry.rawValue:
            guard let report = try? JSONDecoder().decode(VideoTelemetry.self, from: payload) else { return }
            updateForIPad(report)
            if let sound = report.sound {
                linkLog.info("sound waits \(sound.waitingMS, format: .fixed(precision: 0)) ms, output \(sound.outputMS, format: .fixed(precision: 0)) ms, \(sound.gaps) gaps")
            }
            DispatchQueue.main.async { self.stats.ipadReport = report }
        case WireType.deviceKeys.rawValue:
            if let keys = try? JSONDecoder().decode(DeviceKeys.self, from: payload) { signer.receive(keys) }
        case WireType.signResponse.rawValue:
            if let response = try? JSONDecoder().decode(SignResponse.self, from: payload) { signer.receive(response) }
        case WireType.pairingKey.rawValue:
            guard let message = try? JSONDecoder().decode(PairingKeyMessage.self, from: payload),
                  message.key.count == 32 else { return }
            DispatchQueue.main.async {
                guard message.iPadID == self.sessionIPadID else { return }
                self.pairing.save(peerID: message.iPadID, name: message.iPadName, key: message.key)
                linkLog.info("paired over USB; key stored: \(self.pairing.key(for: message.iPadID) != nil)")
                self.refreshPairedPads()
            }
        default:
            break
        }
    }

    @MainActor private func beginDisplay(hello: DisplayHello, generation: Int) async {
        await wakeScreens()
        guard connectionGeneration == generation, !manuallyStopped, let iPadID = sessionIPadID else { return }
        inputDriver = VirtualHIDDevice.driverID ?? 0
        let memory = DisplayMemory(deviceID: iPadID, display: displayID)
        displayMemory = memory
        let full = DisplaySize(width: hello.width, height: hello.height,
                               logicalWidth: hello.logicalWidth, logicalHeight: hello.logicalHeight)
        let start = memory.startingSize.flatMap { hello.fits($0) ? $0 : nil } ?? full
        let display = start.usable
        // iOS reports some EDR headroom on SDR screens too; HDR iPads and iPhones are also
        // the ones with Display P3, which macOS needs before it plays HDR video at all.
        let wantsHDR = Self.capturesHDR && hdrEnabled && (hello.edrHeadroom ?? 1) > 1 && hello.wideColor == true
            && hello.hardwareDecoders.contains("hevc")
        linkLog.info("\(hello.deviceKind ?? "?", privacy: .public) headroom \(hello.edrHeadroom ?? 0) wide \(hello.wideColor ?? false) hdr \(wantsHDR)")
        // An iPhone that folds may be opened to its larger screen later.
        let room = hello.mayGrow || !DisplaySize.anyIsUsable ? DisplaySize.limit : hello.width
        let id = WiredPadCreateDisplay(UInt32(display.width), UInt32(display.height), UInt32(hello.width), UInt32(hello.height),
                                       UInt32(room), UInt32(display.logicalWidth), UInt32(display.logicalHeight),
                                       UInt32(hello.maximumFramesPerSecond), UInt32(hello.pixelsPerInch),
                                       DisplayMemory.serial(for: iPadID), wantsHDR, hello.wideColor ?? false)
        guard id != 0 else {
            status = L10n.tr(String(cString: WiredPadDisplayError()))
            disconnect()
            return
        }
        displayID = id
        do {
            // A display kept from an earlier session may still have another size.
            guard let displayMode = try setDisplay(id, to: start, rate: hello.maximumFramesPerSecond) else {
                memory.failed()
                status = L10n.tr("mac.error.mode", deviceNoun)
                disconnect()
                return
            }
            brightnessDevice = CoreBrightnessDevice(displayID: id) { [weak self] value in
                DispatchQueue.main.async {
                    guard let self, let session = self.session,
                          let data = try? JSONEncoder().encode(BrightnessLevel(value: value)) else { return }
                    session.send(.brightnessSet, data)
                }
            }
            if let brightnessDevice {
                if let lastIPadBrightness { brightnessDevice.updateFromIPad(lastIPadBrightness) }
                await brightnessDevice.activate()
                // macOS only gives a display brightness control as it is plugged in, which a
                // new virtual display never is; a replug before capture starts does that.
                if WiredPadNativeBrightnessCapability(id) == 0, !replugIsFutile {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    let result = WiredPadReplugDisplay(id)
                    linkLog.info("replugged display \(id) for brightness, result \(result)")
                }
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    guard let self, self.connectionGeneration == generation, self.displayID == id else { return }
                    self.probeBrightness()
                }
            } else {
                brightnessDiagnostic = L10n.tr("mac.brightness.deviceerror")
            }
            let capture = makeCapture(of: id)
            guard try await capture.findDisplay() else {
                status = L10n.tr("mac.error.capture.display")
                disconnect(); return
            }
            guard connectionGeneration == generation, !manuallyStopped else { return }
            hidError = nil
            if CoreTouchDevice.isUseful {
                touchDevice = CoreTouchDevice(displayID: id)
                await touchDevice?.activate()
            }
            penDevice = CorePenDevice()
            await penDevice?.activate()
            volumeDevice = CoreVolumeDevice()
            if let volumeDevice {
                await volumeDevice.activate()
            }
            let input = RemoteInput()
            input.onLayout = { [weak self] layout in
                self?.keyboardLayout = layout
                self?.sendDeck()
            }
            input.onError = { [weak self] in self?.hidError = $0.localizedDescription }
            remoteInput = input
            await input.activate()
            guard connectionGeneration == generation, !manuallyStopped else { return }
            if devicePlaysSound, let id = sessionIPadID {
                let name = sessionIPadName.flatMap { $0.isEmpty ? nil : $0 } ?? deviceNoun
                speaker = RemoteSpeaker(iPadID: id, name: name, onSound: { [weak self] in
                    self?.sendSound($0)
                }, onSelected: { [weak self] in
                    self?.enqueue(.soundOutput, Data([$0 ? 1 : 0]))
                }, onVolume: { [weak self] in
                    if let data = try? JSONEncoder().encode($0) { self?.enqueue(.soundVolume, data) }
                })
            }
            var selectedEncoder: HardwareVideoEncoder?
            let candidateRates = Array(Set([hello.maximumFramesPerSecond, 60, 30]
                .filter { $0 <= hello.maximumFramesPerSecond })).sorted(by: >)
            // HDR first when wanted; plain HEVC and H.264 stay as fallbacks.
            let candidateFormats = (wantsHDR ? [("hevc", true)] : []) +
                ["hevc", "h264"].filter { hello.hardwareDecoders.contains($0) }.map { ($0, false) }
            for rate in candidateRates {
                for (codec, hdr) in candidateFormats {
                    if let candidate = try? HardwareVideoEncoder(codec: codec, hdr: hdr, width: start.width, height: start.height,
                                                                 frameRate: rate,
                                                                 onPacket: { [weak self] type, payload in
                        self?.enqueue(type, payload)
                    }) {
                        selectedEncoder = candidate
                        break
                    }
                }
                if selectedEncoder != nil { break }
            }
            guard let selectedEncoder else {
                status = L10n.tr("mac.error.codec")
                disconnect()
                return
            }
            captureQueue.sync { encoder = selectedEncoder }
            linkLog.info("video \(selectedEncoder.codec, privacy: .public) hdr=\(selectedEncoder.hdr) at \(selectedEncoder.frameRate) fps")
            // Over Wi-Fi, start at a rate it can take; the rate control raises it from there.
            if route.primaryRank == NetworkPath.remote.rank {
                selectedEncoder.setBitRate(RemoteRate.start, floor: RemoteRate.floor)
                selectedEncoder.keyFrameSeconds = RemoteRate.keyFrameSeconds
            } else if let rank = route.primaryRank, rank > NetworkPath.wiredLAN.rank {
                selectedEncoder.setBitRate(min(selectedEncoder.bitRate, NearbyRate.start))
            }
            displayMaximumFPS = selectedEncoder.frameRate
            targetFPS = selectedEncoder.frameRate
            lastFrame = 0
            let settings = ScreenCaptureSettings(size: start, frameRate: selectedEncoder.frameRate, hdr: selectedEncoder.hdr)
            captureSettings = settings
            self.capture = capture
            try await capture.start(settings)
            guard connectionGeneration == generation, !manuallyStopped else {
                await capture.stop()
                return
            }
            connecting = false
            reconnectWanted = false
            running = true
            displayHello = hello
            displaySize = start
            displayModeName = displayMode
            watchDisplay()
            sendDiagnosticsControl()
            let timer = DispatchSource.makeTimerSource(queue: captureQueue)
            timer.schedule(deadline: .now() + 1, repeating: 1)
            timer.setEventHandler { [weak self] in self?.sendVideoTelemetry() }
            timer.resume()
            videoTimer = timer
            let refine = DispatchSource.makeTimerSource(queue: captureQueue)
            refine.setEventHandler { [weak self] in self?.refine() }
            refine.schedule(deadline: .distantFuture)
            refine.resume()
            captureQueue.async { [weak self] in self?.refineTimer = refine }
            showDisplayStatus()
            // The iPad asks for its full screen first, and for less once it shows the keyboard.
            // Give it time to come to the size the display already has.
            if start != full, wantedSize != start { try? await Task.sleep(nanoseconds: 700_000_000) }
            // The iPad may have asked for another size, such as a portrait one.
            await applyWantedSize()
        } catch {
            guard connectionGeneration == generation, !manuallyStopped else { return }
            status = L10n.tr("mac.error.capture.start", error.localizedDescription)
            disconnect()
        }
    }

    private func showDisplayStatus() {
        guard let hello = displayHello, let size = displaySize,
              let encoder = captureQueue.sync(execute: { encoder }) else { return }
        displaySummary = L10n.tr("mac.menu.summary", size.width, size.height, hello.maximumFramesPerSecond,
                                 encoder.codec.uppercased() + (encoder.hdr ? " HDR" : ""))
        status = penDevice != nil
            ? L10n.tr("mac.status.connected", size.width, size.height, size.logicalWidth,
                      size.logicalHeight, hello.pixelsPerInch, hello.maximumFramesPerSecond,
                      displayModeName, encoder.codec.uppercased(), encoder.frameRate)
            : L10n.tr("mac.error.inputdevices")
    }

    /// Gives the display a mode for video of a size: the resolution last chosen at this size, or
    /// else twice the pixels for each point.
    private func setDisplay(_ display: CGDirectDisplayID, to size: DisplaySize, rate: Int) throws -> String? {
        let usable = size.usable
        guard WiredPadResizeDisplay(UInt32(usable.width), UInt32(usable.height), UInt32(usable.logicalWidth),
                                    UInt32(usable.logicalHeight), UInt32(rate)) else { return nil }
        for mode in displayMemory?.modes(at: size) ?? [usable] {
            if let name = try selectMode(display: display, width: mode.width, height: mode.height,
                                         logicalWidth: mode.logicalWidth, logicalHeight: mode.logicalHeight) {
                displayMemory?.applied(size, to: display)
                return name
            }
        }
        return nil
    }

    /// Picks the display mode with the given pixels, HiDPI if there is one. Returns which
    /// kind it picked, or nil if there was none.
    private func selectMode(display: CGDirectDisplayID, width: Int, height: Int,
                            logicalWidth: Int, logicalHeight: Int) throws -> String? {
        let helper = Process()
        helper.executableURL = Bundle.main.executableURL?.deletingLastPathComponent()
            .appendingPathComponent("WiredPadModeHelper")
        helper.arguments = [String(display), String(width), String(height),
                            String(logicalWidth), String(logicalHeight)]
        let output = Pipe()
        helper.standardOutput = output
        try helper.run()
        helper.waitUntilExit()
        guard helper.terminationStatus == 0 else { return nil }
        return String(data: output.fileHandleForReading.readDataToEndOfFile(),
                      encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "native"
    }

    /// Follows the iPad's video area, after a rotation or a window resize, by giving the
    /// display a mode of that size.
    @MainActor private func applyWantedSize() async {
        guard running, !resizing, let hello = displayHello, let current = displaySize,
              let wanted = wantedSize, wanted != current,
              let previousEncoder = captureQueue.sync(execute: { encoder }),
              let capture else { return }
        resizing = true
        defer { resizing = false }
        let generation = connectionGeneration
        guard hello.fits(wanted) else {
            linkLog.error("display size \(wanted.width)x\(wanted.height) is larger than the iPad screen")
            wantedSize = current
            return
        }
        do {
            guard let mode = try setDisplay(displayID, to: wanted, rate: hello.maximumFramesPerSecond) else {
                linkLog.error("could not set display mode \(wanted.width)x\(wanted.height)")
                // The display is left with some other mode, which the video does not show whole.
                _ = try setDisplay(displayID, to: current, rate: hello.maximumFramesPerSecond)
                wantedSize = current
                return
            }
            displayModeName = mode
            let encoder = try HardwareVideoEncoder(codec: previousEncoder.codec, hdr: previousEncoder.hdr,
                                                   width: wanted.width,
                                                   height: wanted.height, frameRate: previousEncoder.frameRate,
                                                   onPacket: { [weak self] type, payload in
                self?.enqueue(type, payload)
            })
            encoder.setBitRate(previousEncoder.bitRate, floor: RemoteRate.floor)
            encoder.keyFrameSeconds = previousEncoder.keyFrameSeconds
            guard connectionGeneration == generation, running else { return }
            captureQueue.sync { self.encoder = encoder }
            captureSettings?.size = wanted
            try await capture.resize(to: wanted)
            guard connectionGeneration == generation, running else { return }
            displaySize = wanted
            linkLog.info("display is now \(wanted.width)x\(wanted.height)")
            showDisplayStatus()
        } catch {
            linkLog.error("display resize failed: \(error.localizedDescription, privacy: .public)")
            wantedSize = current
            return
        }
        // The iPad may have asked again meanwhile.
        if wantedSize != displaySize {
            resizing = false
            await applyWantedSize()
        }
    }

    @MainActor private func makeCapture(of display: CGDirectDisplayID) -> any ScreenCapture {
        makeScreenCapture(of: display, ScreenCaptureEvents(queue: captureQueue, onPicture: { [weak self] in
            self?.captured($0)
        }, onStop: { [weak self] error in
            linkLog.info("screen capture stopped: \(error.localizedDescription, privacy: .public)")
            Task { @MainActor in self?.captureStopped(display) }
        }))
    }

    /// Notes what the person changes in System Settings.
    private func watchDisplay() {
        guard displayObserver == nil else { return }
        displayObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.running, !self.resizing, let size = self.displaySize else { return }
                self.displayMemory?.changed(self.displayID, at: size)
            }
        }
    }

    /// macOS ends the capture on its own when the displays turn off, as they do while the Mac is
    /// locked, and does not start it again. The links stay up meanwhile, so capture starts again
    /// once the displays are back.
    private func watchForWake() {
        guard wakeObservers.isEmpty else { return }
        let restart: (Notification) -> Void = { [weak self] _ in
            Task { @MainActor in
                self?.restartCapture()
                self?.aloneSince = nil
                self?.removeDisplayUnlessWanted()
            }
        }
        wakeObservers = [
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification,
                                                              object: nil, queue: .main) { [weak self] _ in self?.asleep = true },
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                              object: nil, queue: .main) { [weak self] _ in self?.asleep = false },
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification,
                                                              object: nil, queue: .main, using: restart),
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"),
                                                                object: nil, queue: .main, using: restart),
        ]
    }

    private static var screensAreOff: Bool { CGDisplayIsAsleep(CGMainDisplayID()) != 0 }

    /// Takes away the display of a device that is gone, as nobody can see what is on it. It comes
    /// back with the device. While the screens are off macOS would only half remove it, and then
    /// refuse the device a new one, so it stays until they are on.
    private func removeIdleDisplay() {
        guard displayID != 0, sessionIPadID == nil, !Self.screensAreOff,
              let aloneSince, ProcessInfo.processInfo.systemUptime - aloneSince >= WireSession.patience else { return }
        WiredPadDestroyDisplay()
        displayID = 0
    }

    private func removeDisplayUnlessWanted() {
        guard displayID != 0, sessionIPadID == nil else { return }
        // Every failed attempt to connect again comes by here.
        if aloneSince == nil { aloneSince = ProcessInfo.processInfo.systemUptime }
        DispatchQueue.main.asyncAfter(deadline: .now() + WireSession.patience) { [weak self] in self?.removeIdleDisplay() }
    }

    /// While the screens are off macOS doesn't bring up a new display either, so the device would
    /// stay black, with nothing to touch that could wake the Mac. Someone has just opened the app
    /// there, so they turn on, as for macOS's own screen sharing. A Mac that is asleep and only up
    /// for a moment to check its mail is left alone.
    @MainActor private func wakeScreens() async {
        guard Self.screensAreOff, !asleep else { return }
        var assertion = IOPMAssertionID(0)
        IOPMAssertionDeclareUserActivity("WiredPad" as CFString, kIOPMUserActiveLocal, &assertion)
        for _ in 0..<30 where Self.screensAreOff { try? await Task.sleep(nanoseconds: 100_000_000) }
        linkLog.info("woke the screens, off \(Self.screensAreOff)")
    }

    @MainActor private func captureStopped(_ display: CGDirectDisplayID) {
        guard capture != nil, display == displayID else { return }
        sendCaptureState(running: false)
        // While the displays are off a new capture would stop at once; their wake restarts it.
        if !Self.screensAreOff { restartCapture() }
    }

    @MainActor private func restartCapture(attempt: Int = 0) {
        guard running, !captureRestarting, let capture else { return }
        captureRestarting = true
        let generation = connectionGeneration
        Task { @MainActor in
            await capture.stop()
            var failure: Error?
            do {
                if let settings = captureSettings { try await capture.start(settings) }
                if connectionGeneration == generation, running {
                    linkLog.info("screen capture restarted")
                    sendCaptureState(running: true)
                } else {
                    await capture.stop()
                }
            } catch {
                failure = error
            }
            captureRestarting = false
            guard let failure, connectionGeneration == generation, attempt < 5 else { return }
            linkLog.error("screen capture restart failed: \(failure.localizedDescription, privacy: .public)")
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            restartCapture(attempt: attempt + 1)
        }
    }

    /// The input devices went with the driver they were made on, or there was none to make them. macOS
    /// has to see the display plugged in again after the brightness device, so all is made anew.
    func driverArrived() {
        guard let inputDriver, inputDriver != VirtualHIDDevice.driverID else { return }
        linkLog.info("connecting again for the driver")
        reconnectWanted = true
        disconnect()
    }

    private func disconnect() {
        // What is still under way for this connection must not go on in the next one.
        connectionGeneration += 1
        closeOpening()
        if let session {
            sessionQueue.async { session.invalidate() }
        }
        session = nil
        sessionIPadID = nil
        sessionIPadName = nil
        batterySource = nil
        accessoryBatterySources = [:]
        signer.connect(nil, iPadID: nil)
        sendLock.lock(); sendSession = nil; sendLock.unlock()
        linkMonitor?.invalidate()
        linkMonitor = nil
        linklessSince = nil
        sentCapsLock = nil
        usbAttempting = false
        wifiAttempts = [:]
        answeringCall = false
        calls = 0
        sentReach = nil
        route = WireSession.LinkStatus()
        pathRetry = [:]
        iPadOffNetwork = false
        joinedNetworkAt = nil
        hintedEndpoint = nil
        trial = nil
        peerToPeerRequested = false
        qualitySamples = [:]
        cableInterfaces = []
        wifiTarget = nil
        stats.links = ""
        if let capture {
            Task { await capture.stop() }
            self.capture = nil
        }
        captureSettings = nil
        displayHello = nil
        displaySize = nil
        wantedSize = nil
        captureQueue.sync {
            encoder = nil
            spareEncoders = []
        }
        videoTimer?.cancel()
        videoTimer = nil
        captureQueue.async { [weak self] in
            self?.refineTimer?.cancel()
            self?.refineTimer = nil
            self?.latest = nil
        }
        connecting = false
        running = false
        displaySummary = nil
        touchDevice = nil
        penDevice = nil
        volumeDevice = nil
        remoteInput?.releaseAll()
        remoteInput = nil
        speaker?.stop()
        speaker = nil
        brightnessDevice = nil
        inputDriver = nil
        removeDisplayUnlessWanted()
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        guard reconnectWanted, !reconnectScheduled else { return }
        reconnectScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            self.reconnectScheduled = false
            if self.reconnectWanted { self.start() }
        }
    }

    /// Lets the device know at once that the Mac is going, as it would wait for it otherwise.
    func sayGoodbye() {
        guard let session else { return }
        sessionQueue.sync { session.end() }
        usleep(100_000)
    }

    func stop() {
        manuallyStopped = true
        if let session {
            sessionQueue.async { session.end() }
            self.session = nil
        }
        reconnectWanted = false
        callReceiver.stop()
        connectionGeneration += 1
        retrying = false
        disconnect()
        touchDevice = nil
        penDevice = nil
        volumeDevice = nil
        remoteInput?.releaseAll()
        remoteInput = nil
        speaker?.stop()
        speaker = nil
        brightnessDevice = nil
        lastIPadBrightness = nil
        brightnessDiagnostic = L10n.tr("mac.brightness.notrun")
        probeWindow?.close()
        probeWindow = nil
        WiredPadDestroyDisplay()
        displayID = 0
        status = L10n.tr("mac.status.stopped")
    }

    private func captured(_ sampleBuffer: CMSampleBuffer) {
        // macOS 13 also reports, with no picture, every time that nothing has changed.
        guard let encoder, CMSampleBufferGetImageBuffer(sampleBuffer) != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // A picture left out here is sent once nothing newer has come. It might be the last for
        // a long time.
        latest = (sampleBuffer, now)
        latestIsHeld = true
        refinements = 0
        refineTimer?.schedule(deadline: .now() + 0.05)
        if targetFPS < displayMaximumFPS,
           now - lastFrame < 1.0 / Double(targetFPS) - 0.002 { return }
        let onRemote = ratePrimaryRank == NetworkPath.remote.rank
        // Before the check below, which holds back frames for as long as the rate is too high.
        if onRemote {
            adaptRemoteRate(now: now)
            scaleVideo(encoder, changed: changedShare(of: sampleBuffer), at: now)
        }
        guard let encoder = self.encoder else { return }
        offered += 1
        guard !isCongested(encoder) else { captureDrops += 1; leftOut += 1; return }
        lastFrame = now
        latestIsHeld = false
        if loggedFrameEncoder != ObjectIdentifier(encoder), let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) {
            loggedFrameEncoder = ObjectIdentifier(encoder)
            let format = CVPixelBufferGetPixelFormatType(pixel)
            let code = String(bytes: (0..<4).map { UInt8(truncatingIfNeeded: format >> (24 - $0 * 8)) }, encoding: .ascii) ?? "?"
            let key = kCVImageBufferTransferFunctionKey
            let transfer = if #available(macOS 12, *) {
                CVBufferCopyAttachment(pixel, key, nil) as? String ?? "none"
            } else {
                CVBufferGetAttachment(pixel, key, nil)?.takeUnretainedValue() as? String ?? "none"
            }
            linkLog.info("captured frame \(code, privacy: .public) transfer \(transfer, privacy: .public)")
        }
        if !onRemote { adaptBitRate(now: now) }
        do {
            try encoder.encode(sampleBuffer)
        } catch {
            DispatchQueue.main.async { [weak self] in self?.status = error.localizedDescription }
        }
    }

    /// Makes the video on a call smaller while much of it moves. Runs on the capture queue.
    private func scaleVideo(_ encoder: HardwareVideoEncoder, changed: Double, at now: TimeInterval) {
        if !spareEncoders.contains(where: encoder.isAlike) {
            spareEncoders = RemoteRate.scales.filter { $0 != encoder.scale }.compactMap { try? encoder.scaled(to: $0) }
        }
        let scale = remoteRate.scale(from: encoder.scale, pixels: encoder.width * encoder.height,
                                     rate: encoder.bitRate, changed: changed, at: now)
        callChange = max(callChange, changed)
        guard scale != encoder.scale, let index = spareEncoders.firstIndex(where: { $0.scale == scale }) else { return }
        let next = spareEncoders[index]
        next.takeOver(from: encoder)
        spareEncoders[index] = encoder
        self.encoder = next
        latestIsHeld = true
        refinements = 0
        if logsCalls {
            linkLog.info("video is now \(Int(scale * 100)) % of the display's size, \(Int(changed * 100)) % changed, at \(next.bitRate / 1000) kbps")
        }
    }

    private func isCongested(_ encoder: HardwareVideoEncoder) -> Bool {
        guard ratePrimaryRank == NetworkPath.remote.rank else {
            return queuedBytes > max(2_000_000, Int(Double(encoder.bitRate) / 8 * 0.15))
        }
        sendLock.lock(); let current = sendSession; sendLock.unlock()
        let path = current?.primaryPath
        return remoteRate.isFull(at: encoder.bitRate, missing: path?.missing ?? queuedBytes, lateness: current?.lateness(at: encoder.bitRate))
    }

    /// Sends the last picture again if it was left out. On a call also a few times more: the
    /// encoder makes a moving picture coarse to fit a low bit rate, and only gets it sharp with
    /// the frames after it, which a still picture has none of. Runs on the capture queue.
    private func refine() {
        let onRemote = ratePrimaryRank == NetworkPath.remote.rank, now = ProcessInfo.processInfo.systemUptime
        if onRemote, latest != nil {
            adaptRemoteRate(now: now)
            if let encoder { scaleVideo(encoder, changed: 0, at: now) }
        }
        guard let latest, let encoder else { self.latest = nil; return }
        encoder.finish()
        let size = encoder.lastFrameBytes
        let isLeftOut = latestIsHeld || size == nil
        guard isLeftOut || encoder.scale < 1 || (onRemote && refinements < 8 && size ?? 0 > 8_000) else {
            self.latest = nil
            return
        }
        refineTimer?.schedule(deadline: .now() + 0.05)
        // A smaller picture is soon followed by a sharp one.
        guard !isCongested(encoder), isLeftOut || refinements < (encoder.scale < 1 ? 2 : 8) else { return }
        if !isLeftOut { refinements += 1 }
        latestIsHeld = false
        lastFrame = now
        try? encoder.encode(latest.sample, after: max(0.001, now - latest.time - 0.01))
    }

    private func sendVideoTelemetry() {
        guard let encoder else { return }
        let queued = queuedBytes
        var report = encoder.takeTelemetry(queuedBytes: queued)
        report = VideoTelemetry(side: report.side, frames: report.frames,
                                droppedFrames: report.droppedFrames + captureDrops,
                                averageProcessingMS: report.averageProcessingMS,
                                queuedBytes: report.queuedBytes, bitRate: report.bitRate)
        captureDrops = 0
        if let data = try? JSONEncoder().encode(report) { enqueue(.telemetry, data) }
        DispatchQueue.main.async { [weak self] in self?.stats.macReport = report }
    }

    private func updateForIPad(_ report: VideoTelemetry) {
        captureQueue.async { [weak self] in
            guard let self, let encoder = self.encoder else { return }
            self.callReport = "\(report.frames) shown, \(report.droppedFrames) not, \(Int(min(max(0, report.averageProcessingMS), 99_999))) ms, of \(self.targetFPS)"
            if self.ratePrimaryRank != NetworkPath.remote.rank,
               max(encoder.bitRate, self.loggedNearbyRate) * 2 > min(encoder.bitRate, self.loggedNearbyRate) * 3 {
                self.loggedNearbyRate = encoder.bitRate
                linkLog.info("video at \(encoder.bitRate / 1000) kbps, iPad \(self.callReport, privacy: .public)")
            }
            let rates = Array(Set([30, 60, 90, 120, self.displayMaximumFPS]
                .filter { $0 <= self.displayMaximumFPS })).sorted()
            let previousRate = self.targetFPS
            // Without a cable frames arrive in bunches, and the iPad shows only the last of each.
            let wireless = self.ratePrimaryRank.map { $0 > NetworkPath.wiredLAN.rank } ?? false
            let missed = wireless ? 0 : report.droppedFrames
            let isLate = missed > 2 || report.averageProcessingMS > (1000.0 / Double(self.targetFPS)) * 0.75
            // Larger pictures take longer to decode. Rather give up some of that than frames.
            if isLate, encoder.bitRate > VideoRate.untested {
                self.healthySeconds = 0
                let less = self.decodableRate.fellBehind(at: encoder.bitRate)
                encoder.setBitRate(less)
                linkLog.info("the iPad is late, \(report.averageProcessingMS) ms a picture, \(missed) missed: video at \(less / 1000) kbps")
            } else if isLate {
                self.healthySeconds = 0
                self.targetFPS = rates.last(where: { $0 < self.targetFPS }) ?? self.targetFPS
            } else {
                self.healthySeconds += 1
                self.decodableRate.keptUp(enough: encoder.enoughBitRate)
                if self.healthySeconds >= 5 {
                    self.targetFPS = rates.first(where: { $0 > self.targetFPS }) ?? self.targetFPS
                    self.healthySeconds = 0
                }
            }
            if self.targetFPS != previousRate { encoder.setFrameRate(self.targetFPS) }
        }
    }

    /// Runs on the capture queue.
    private func adaptBitRate(now: TimeInterval) {
        let onAWDL = ratePrimaryRank == NetworkPath.peerToPeer.rank
        guard nearbyRate.isDue(onAWDL: onAWDL, at: now), let encoder else { return }
        sendLock.lock(); let current = sendSession; sendLock.unlock()
        guard let current else { return }
        let next = nearbyRate.next(after: encoder.bitRate, roundTrips: current.takeRoundTrips(),
                                   delivered: current.takeAcknowledgedBytes(), queued: queuedBytes,
                                   onAWDL: onAWDL, at: now)
        let rate = min(next, decodableRate.most ?? next)
        if rate != encoder.bitRate { encoder.setBitRate(rate) }
        if logsCalls, now - callLogAt >= 1 {
            callLogAt = now
            linkLog.info("nearby at \(rate / 1000) kbps, \(self.nearbyRate.summary, privacy: .public), \(self.queuedBytes / 1000) KB queued, link \(self.ratePrimaryRank ?? -1), iPad \(self.callReport, privacy: .public)")
        }
    }

    /// The same for a call. Runs on the capture queue.
    private func adaptRemoteRate(now: TimeInterval) {
        sendLock.lock(); let current = sendSession; sendLock.unlock()
        guard remoteRate.isDue(at: now), let current, let encoder else { return }
        let path = current.primaryPath, skipped = encoder.takeSkippedFrames()
        callSkips += skipped
        callDrops += leftOut
        callFrames += offered
        defer { leftOut = 0; offered = 0 }
        let next = remoteRate.next(after: encoder.bitRate, roundTrips: current.takeRoundTrips(),
                                   delivered: current.takeAcknowledgedBytes(),
                                   skipped: skipped, leftOut: leftOut, queued: path.missing ?? queuedBytes,
                                   path: path.bitRate, wait: path.wait, at: now)
        let rate = min(next, decodableRate.most ?? next)
        if rate != encoder.bitRate { encoder.setBitRate(rate, floor: RemoteRate.floor) }
        // Cuts, and every step up of half as much again.
        if rate < loggedRemoteRate || Double(rate) > Double(loggedRemoteRate) * 1.5 || (logsCalls && now - callLogAt >= 1) {
            callLogAt = now
            linkLog.info("call at \(rate / 1000) kbps, was \(self.loggedRemoteRate / 1000), \((path.missing ?? self.queuedBytes) / 1000) KB under way, \(path.summary, privacy: .public), left out \(self.callDrops)+\(self.callSkips) of \(self.callFrames), changed \(Int(self.callChange * 100)) %, iPad \(self.callReport, privacy: .public)")
            callChange = 0
            callSkips = 0
            callDrops = 0
            callFrames = 0
            loggedRemoteRate = rate
        }
    }

    private func enqueue(_ type: WireType, _ payload: Data) {
        sendLock.lock()
        let current = sendSession
        sendLock.unlock()
        current?.send(type, payload)
    }

    /// When a phone line stops for seconds, sound would go on piling up, and then hold up all that
    /// comes after it. Nobody wants to hear it that late either.
    private func sendSound(_ sound: SoundPacket) {
        sendLock.lock()
        let current = sendSession
        sendLock.unlock()
        guard let current else { return }
        if devicePlaysSoundFrames, current.hasLooseWay {
            for frames in soundCompressor.add(sound) { current.sendLoose(.soundFrames, frames.encoded()) }
        } else if devicePlaysSoundFrames, current.isOnCall {
            // Nothing gets lost over TCP, so the newest moment is enough.
            for frames in soundCompressor.add(sound) { current.send(.soundFrames, frames.newest.encoded()) }
        } else if current.primaryPath.lateness ?? 0 < 0.4 {
            current.send(.sound, sound.encoded())
        }
    }

    private func applyPen(_ samples: [PenSample]) {
        guard displayID != 0 else { return }
        let screen = CGDisplayBounds(displayID)
        guard let penDevice else { return }
        let previous = hidSending
        hidSending = Task { @MainActor [weak self] in
            // In order, so a lift is never overtaken by the next stroke.
            await previous?.value
            do {
                for sample in samples.prefix(64) { try await penDevice.send(sample, on: screen) }
            } catch {
                self?.hidError = error.localizedDescription
            }
        }
    }

    private func applyPenDoubleTap() {
        guard let penDevice else { return }
        let previous = hidSending
        hidSending = Task { @MainActor [weak self] in
            await previous?.value
            do {
                try await penDevice.sendDoubleTap()
            } catch {
                self?.hidError = error.localizedDescription
            }
        }
    }

    private func applyTouches(_ points: [TouchPoint]) {
        let active = Array(points.filter(\.down).prefix(10))
        // Only a new highest count is published, not every touch frame.
        if active.count > stats.maxReceivedTouches { stats.maxReceivedTouches = active.count }
        if let touchDevice {
            let previous = hidSending
            hidSending = Task { @MainActor [weak self] in
                await previous?.value
                do {
                    try await touchDevice.send(active)
                    if let stats = self?.stats, active.count > stats.maxSentTouches {
                        stats.maxSentTouches = active.count
                    }
                } catch {
                    self?.hidError = error.localizedDescription
                }
            }
        }
    }
}

private final class TouchProbeRecognizer: NSGestureRecognizer {
    private let onTouch: (Int) -> Void
    private var lastLocation = NSPoint.zero

    init(onTouch: @escaping (Int) -> Void) {
        self.onTouch = onTouch
        super.init(target: nil, action: nil)
        allowedTouchTypes = .direct
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func location(in view: NSView?) -> NSPoint {
        guard let window = self.view?.window else { return lastLocation }
        return view?.convert(lastLocation, from: nil) ?? window.contentView?.convert(lastLocation, from: nil) ?? lastLocation
    }

    override func touchesBegan(with event: NSEvent) {
        lastLocation = event.locationInWindow
        onTouch(event.touches(matching: .any, in: view).count)
        state = state == .possible ? .began : .changed
    }

    override func touchesMoved(with event: NSEvent) {
        lastLocation = event.locationInWindow
        onTouch(event.touches(matching: .any, in: view).count)
        state = .changed
    }

    override func touchesEnded(with event: NSEvent) {
        state = .ended
    }

    override func touchesCancelled(with event: NSEvent) {
        state = .cancelled
    }
}
