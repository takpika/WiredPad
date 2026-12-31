import SwiftUI
import UIKit
import Network
import AVFoundation
import CoreMedia
import VideoToolbox
import MediaPlayer
import CryptoKit
import LocalAuthentication
#if canImport(WiFiAware)
import WiFiAware
#endif

@main
struct WiredPadPadApp: App {
    @StateObject private var session = PadSession()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ZStack {
                Color.black.ignoresSafeArea()
                ScreenReader(session: session).ignoresSafeArea()
                if session.connected {
                    PadConnectedView(session: session)
                } else if !session.setupDone {
                    PadWelcomeView(session: session)
                } else {
                    PadWaitingView(session: session).clearOfFold()
                }
            }
            .statusBarHidden()
            .hidingSystemOverlays()
            .onNew(scenePhase) { phase in
                session.sceneChanged(phase)
            }
        }
    }
}

/// Tells the session which screen the app is on, and whether that can become another one.
private struct ScreenReader: UIViewRepresentable {
    let session: PadSession

    func makeUIView(context: Context) -> Reader {
        let reader = Reader()
        reader.session = session
        return reader
    }

    func updateUIView(_ reader: Reader, context: Context) {}

    final class Reader: UIView {
        weak var session: PadSession?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            if #available(iOS 27.1, *) {
                addInteraction(UIHingeInteraction { [weak self] _, update in
                    if update.hinge != nil { self?.session?.folds = true }
                })
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        /// The screens of an iPhone that folds differ in size, so this follows every change.
        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        private func report() {
            // The session publishes the screen, which it cannot do in the middle of a layout.
            DispatchQueue.main.async { [weak self] in
                guard let self, let screen = self.window?.windowScene?.screen else { return }
                self.session?.screenChanged(to: screen)
            }
        }
    }
}

/// Where an iPhone that folds is bent, while it is half open.
private struct Fold {
    /// What to keep clear. The fold is in its middle.
    let band: CGRect

    /// Whether one half is above the other, as on a laptop, rather than beside it, as in a book.
    var isLaptop: Bool { band.width > band.height }
    /// What to keep clear on either side of the fold.
    var halfBand: CGFloat { min(band.width, band.height) / 2 }
}

private extension GeometryProxy {
    var fold: Fold? {
        guard #available(iOS 27.1, *), let region = reservedRegions(kind: .division).first else { return nil }
        return Fold(band: region.frame)
    }

    /// The camera, where it takes a part of the screen.
    var camera: CGRect? {
        guard #available(iOS 27.1, *) else { return nil }
        // The corner around the camera, where the status bar goes, is a region too.
        return reservedRegions(kind: .occlusion).map(\.frame).min { $0.width * $0.height < $1.width * $1.height }
    }
}

private extension View {
    /// Puts the view into the half above the fold, or before it, of an iPhone that is half open.
    func clearOfFold() -> some View {
        GeometryReader { proxy in
            let fold = proxy.fold
            frame(width: fold?.isLaptop == false ? fold?.band.minX : nil,
                  height: fold?.isLaptop == true ? fold?.band.minY : nil)
        }
    }
}

/// The Mac's screen, with the keyboard and trackpad under it while they are turned on in the
/// Mac's menu. The Mac's screen takes the size that is left, as when the window changes size.
///
/// An iPhone standing half open like a laptop always has them, on the half that lies on the table.
private struct PadConnectedView: View {
    @ObservedObject var session: PadSession

    var body: some View {
        GeometryReader { proxy in
            let safe = proxy.safeAreaInsets
            GeometryReader { screen in content(on: screen, safe: safe) }
                .ignoresSafeArea()
        }
    }

    private func content(on screen: GeometryProxy, safe: EdgeInsets) -> some View {
        let bent = screen.fold
        let deck = session.deck
        let arrangement = deck?.arrangement == .hidden && bent?.isLaptop == true ? .both : deck?.arrangement ?? .hidden
        // With nothing but the Mac's screen to show, there is nothing to divide.
        let fold = arrangement == .hidden ? nil : bent
        return halves(sideBySide: fold?.isLaptop == false) {
            ZStack {
                TouchScreen(session: session) { points in
                    session.sendTouches(points)
                }
                if session.captureStopped {
                    CaptureStoppedView()
                }
                if session.showDiagnostics {
                    VStack {
                        Spacer()
                        Text(session.videoStatus)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(6)
                            .background(.black.opacity(0.65))
                    }
                    .frame(maxWidth: .infinity)
                    .allowsHitTesting(false)
                }
            }
            .frame(width: fold.map { $0.isLaptop ? $0.band.width : $0.band.minX },
                   height: fold.map { $0.isLaptop ? $0.band.minY : $0.band.height })
            .padding(fold?.isLaptop == true ? .bottom : .trailing, fold?.halfBand ?? 0)
            if let deck, arrangement != .hidden {
                // The outer screen of an iPhone that folds keeps one side clear for the camera in its
                // corner, all the way down. Only what is next to the camera has to.
                let camera = session.folds && fold == nil ? screen.camera : nil
                let edges = deckEdges(safe: safe, fold: fold, camera: camera)
                let metrics = metrics(arrangement, on: screen, edges: edges, safe: safe, fold: fold)
                let top = screen.size.height - edges.bottom - metrics.height
                let besideTrackpad = camera.map { $0.maxY > top + metrics.keyboardHeight } ?? false
                InputDeck(layout: deck.keyboard, capsLock: session.capsLock, metrics: metrics, camera: camera?.offsetBy(dx: 0, dy: -top),
                          trackpadEdges: besideTrackpad ? EdgeInsets(top: 0, leading: safe.leading,
                                                                     bottom: 0, trailing: safe.trailing) : EdgeInsets(),
                          pointsPerInch: PadSession.pointsPerInch,
                          onKeys: { session.sendKeys($0) }, onTrackpad: { session.sendTrackpad($0) })
                    .frame(maxHeight: fold == nil ? nil : .infinity, alignment: .top)
                    .padding(edges)
                    .background(InputDeck.background)
            }
        }
    }

    /// What to keep clear around the keyboard and trackpad.
    private func deckEdges(safe: EdgeInsets, fold: Fold?, camera: CGRect?) -> EdgeInsets {
        var edges = safe
        if let fold, fold.isLaptop {
            edges.top = fold.halfBand
        } else if let fold {
            edges.top += 3
            edges.leading = fold.halfBand
        } else {
            edges.top = 3
            if camera != nil {
                edges.leading = 0
                edges.trailing = 0
            }
        }
        return edges
    }

    private func metrics(_ arrangement: Deck.Arrangement, on screen: GeometryProxy, edges: EdgeInsets,
                         safe: EdgeInsets, fold: Fold?) -> DeckMetrics {
        let whole = screen.size
        guard let fold else {
            return DeckMetrics(arrangement, in: CGSize(width: whole.width - edges.leading - edges.trailing,
                                                       height: whole.height - safe.top - safe.bottom))
        }
        let start = CGPoint(x: fold.isLaptop ? edges.leading : fold.band.maxX,
                            y: fold.isLaptop ? fold.band.maxY : edges.top)
        return DeckMetrics(arrangement, filling: CGSize(width: whole.width - start.x - edges.trailing,
                                                        height: whole.height - start.y - edges.bottom))
    }
}

/// Covers the last frame while the Mac is not capturing, so it is not taken for a live
/// screen that has stopped responding.
private struct CaptureStoppedView: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.7).ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: "pause.circle")
                    .font(.system(size: 54, weight: .light))
                Text(L10n.tr("ipad.capture.stopped.title"))
                    .font(.title2.weight(.semibold))
                Text(L10n.tr("ipad.capture.stopped.detail"))
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(.white)
            .padding(32)
        }
    }
}

/// The first screen: what else WiredPad needs, and what iPadOS will ask once it goes on. Until
/// then nothing listens, so iPadOS's questions come after this explains them.
private struct PadWelcomeView: View {
    @ObservedObject var session: PadSession
    private let device = UIDevice.current.model
    private let macApp = URL(string: "https://github.com/takpika/WiredPad/releases")!

    var body: some View {
        // An iPhone on its side is too short for all of it.
        GeometryReader { screen in
            ScrollView {
                content.frame(maxWidth: .infinity, minHeight: screen.size.height)
            }
            .scrollingOnlyIfNeeded()
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 28) {
            VStack(alignment: .leading, spacing: 8) {
                Image.macAndDevice
                    .font(.system(size: 48, weight: .ultraLight))
                    .foregroundStyle(.white.opacity(0.6))
                    .padding(.bottom, 6)
                Text("ipad.welcome.title")
                    .font(.largeTitle.weight(.semibold))
                Text(L10n.tr("ipad.welcome.detail", device))
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.7))
            }
            VStack(alignment: .leading, spacing: 20) {
                step(1, "ipad.welcome.mac", L10n.tr("ipad.welcome.mac.detail")) {
                    Link(destination: macApp) {
                        Text(verbatim: "github.com/takpika/WiredPad")
                    }
                    .font(.callout.weight(.medium))
                }
                step(2, "ipad.welcome.usb", L10n.tr("ipad.welcome.usb.detail", device)) { EmptyView() }
                step(3, "ipad.welcome.wifi", L10n.tr("ipad.welcome.wifi.detail")) { EmptyView() }
            }
            Button {
                session.finishSetup()
            } label: {
                Text("ipad.welcome.continue").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(.white)
            .foregroundStyle(.black)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: 520)
        .padding(32)
    }

    private func step<Extra: View>(_ number: Int, _ title: LocalizedStringKey, _ detail: String,
                                   @ViewBuilder extra: () -> Extra) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(verbatim: "\(number)")
                .font(.headline.monospacedDigit())
                .foregroundStyle(.white.opacity(0.5))
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.65))
                    .fixedSize(horizontal: false, vertical: true)
                extra()
            }
        }
    }
}

private struct PadWaitingView: View {
    @ObservedObject var session: PadSession
    @State private var managingMacs = false

    var body: some View {
        VStack(spacing: 22) {
            if let prompt = session.pairingPrompt {
                pairingCard(prompt)
            } else {
                waiting
            }
        }
        .frame(maxWidth: 480)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            if !session.pairedMacs.isEmpty, session.pairingPrompt == nil {
                Button(L10n.tr("ipad.paired.manage", session.pairedMacs.count)) { managingMacs = true }
                    .font(.footnote)
                    .tint(.white.opacity(0.45))
                    .padding(.bottom, 24)
            }
        }
        .sheet(isPresented: $managingMacs) {
            PairedMacsView(session: session)
        }
    }

    @ViewBuilder private var waiting: some View {
        Image.macAndDevice
            .font(.system(size: 64, weight: .ultraLight))
            .foregroundStyle(.white.opacity(0.4))
            .pulsing()
        VStack(spacing: 8) {
            Text(session.status)
                .font(.title3.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
                .multilineTextAlignment(.center)
            Text(verbatim: nativeMode)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.white.opacity(0.35))
        }
    }

    @ViewBuilder private func pairingCard(_ prompt: PadSession.PairingPrompt) -> some View {
        VStack(spacing: 14) {
            Text(L10n.tr("ipad.pair.title", prompt.macName))
                .font(.title3.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
                .multilineTextAlignment(.center)
            Text(verbatim: prompt.code)
                .font(.system(size: 56, weight: .light, design: .monospaced))
                .foregroundStyle(.white)
            Text("ipad.pair.message")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.5))
                .multilineTextAlignment(.center)
        }
        HStack(spacing: 12) {
            Button("ipad.pair.deny") { session.answerPairing(false) }
                .buttonStyle(.bordered)
            Button("ipad.pair.allow") { session.answerPairing(true) }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(.black)
        }
        .tint(.white)
        .controlSize(.large)
    }

    private var nativeMode: String {
        let screen = session.screen
        let size = screen.nativeBounds.size
        let width = Int(max(size.width, size.height))
        let height = Int(min(size.width, size.height))
        return "\(width) × \(height) · \(screen.maximumFramesPerSecond) Hz"
    }
}

private struct PairedMacsView: View {
    @ObservedObject var session: PadSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        navigation {
            List {
                Section {
                    ForEach(session.pairedMacs) { mac in
                        NavigationLink(mac.name) { MacAddressesView(session: session, mac: mac) }
                    }
                    .onDelete { offsets in offsets.map { session.pairedMacs[$0] }.forEach(session.forget) }
                } footer: {
                    Text("ipad.paired.footer")
                }
            }
            .navigationTitle(Text("ipad.paired.title"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("ipad.paired.done") { dismiss() }
                }
            }
        }
    }
}

/// Where this device calls a Mac while it is on another network.
private struct MacAddressesView: View {
    let session: PadSession
    let mac: PairingStore.Peer
    @State private var addresses: MacAddresses

    init(session: PadSession, mac: PairingStore.Peer) {
        self.session = session
        self.mac = mac
        _addresses = State(initialValue: MacAddresses.all[mac.id] ?? MacAddresses())
    }

    var body: some View {
        List {
            Section {
                let hosts = addresses.given?.hosts ?? []
                if hosts.isEmpty { Text("ipad.address.none").foregroundStyle(.secondary) }
                ForEach(hosts, id: \.self) { Text(verbatim: $0).monospacedDigit() }
            } header: {
                Text("ipad.address.given")
            } footer: {
                Text(L10n.tr("ipad.address.given.detail", UIDevice.current.model))
            }
            Section {
                TextField(L10n.tr("ipad.address.placeholder"), text: $addresses.added)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("ipad.address.added")
            } footer: {
                if addresses.added.isEmpty || MacAddresses.parse(addresses.added, port: Wire.callPort) != nil {
                    Text("ipad.address.added.detail")
                } else {
                    Text("ipad.address.invalid").foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(mac.name)
        .onDisappear { session.setAddress(addresses.added, for: mac) }
    }
}

final class PadSession: ObservableObject {
    @Published var status = L10n.tr("ipad.status.waiting")
    @Published var connected = false
    @Published var videoStatus = L10n.tr("ipad.video.waiting")
    @Published var showDiagnostics = false
    /// The Mac stopped capturing its screen, so the picture shown is no longer live.
    @Published var captureStopped = false
    /// The keyboard and trackpad to show, once the Mac has said so.
    @Published private(set) var deck: Deck?
    /// Whether caps lock is on, once the Mac has said so. WiredPad 0.2 does not.
    @Published private(set) var capsLock: Bool?
    @Published private(set) var pairingPrompt: PairingPrompt?
    @Published private(set) var pairedMacs: [PairingStore.Peer] = []
    private var macVideoStatus = L10n.tr("mac.telemetry.waiting")
    fileprivate weak var canvas: TouchCanvas?
    /// The screen the app is on. An iPhone that folds has two, and `UIScreen.main` stays the outer one.
    @Published private(set) var screen = UIScreen.main
    /// Whether this iPhone folds, so the app can move to its other screen.
    fileprivate var folds = false
    /// The Mac that was last told an iPhone's open size, or was due to be, and how that went.
    private var lastTry: (macID: String, openSize: Bool, sawVideo: Bool)?

    fileprivate func screenChanged(to screen: UIScreen) {
        guard screen !== self.screen else { return }
        self.screen = screen
        sendBrightnessState()
    }
    private lazy var decoder = HardwareVideoDecoder { [weak self] image in
        DispatchQueue.main.async {
            guard let self else { return }
            self.lastTry?.sawVideo = true
            if self.canvas?.display(image) == true { self.displayedFrames += 1 }
            else { self.droppedFrames += 1 }
        }
    }
    private var decodedFrames = 0
    private var displayedFrames = 0
    private var droppedFrames = 0
    private var totalDecodeMS = 0.0
    private var telemetryTimer: Timer?
    private var volumeObservation: NSKeyValueObservation?
    private var volumeView: MPVolumeView?
    private var originalVolume: Float?
    private var volumeSessionActive = false
    private var volumeBaseline: Float = 0.5
    private var volumeReady = false
    private var brightnessObservation: NSObjectProtocol?
    private var batteryObservations: [NSObjectProtocol] = []
#if !APP_STORE
    private var accessoryBatteryReader: AccessoryBatteryReader?
#endif
    private var sentAccessoryBatteries: [AccessoryBattery]?
    private var needsFreshConnection = false
    private let soundPlayer = SoundPlayer()
    private var isSoundOutput = false
    /// While the iPad is the Mac's sound output, the volume both have.
    private var sharedVolume: Float = 0
    private var sharedVolumeSetAt: TimeInterval = 0
    /// Whether the Mac has a volume for this output, which its audio driver gives.
    private var macHasVolume = false
    private var volumeAnswer: DispatchWorkItem?

    struct PairingPrompt: Equatable {
        let macName: String
        let code: String
    }

    private let queue = DispatchQueue(label: "WiredPad.network", qos: .userInteractive)
    private let sessionQueue = DispatchQueue(label: "WiredPad.session", qos: .userInteractive)
    private let pairing = PairingStore()
    private var usbListener: NWListener?
    private var wifiListener: NWListener?
    private var awareListener: NWListener?
    private var pairListener: NWListener?
    private var listenerRestartScheduled = false
    private var session: WireSession?
    private var sessionMacID: String?
    private var sessionMacName: String?
    private var route = WireSession.LinkStatus()
    private var linklessEnd: DispatchWorkItem?
    private lazy var caller: MacCaller = {
        let caller = MacCaller(queue: queue)
        caller.onAnswer = { [weak self] link, hello in
            guard let self, self.wantsCall else { return link.close() }
            self.accept(link, hello: hello)
        }
        return caller
    }()
    private var pairingServer: PairingServer?
    private var pairingFailures: [TimeInterval] = []
    private var pairingPausedUntil: TimeInterval = 0

    private var deviceName: String { UIDevice.current.name }

    /// Set once the welcome screen is passed. Nothing listens before, since listening is what
    /// makes iPadOS ask for the local network and Bluetooth.
    @Published private(set) var setupDone = UserDefaults.standard.bool(forKey: "WiredPad.setupDone")

    init() {
        pairedMacs = pairing.peers
        if setupDone { start() }
    }

    func finishSetup() {
        guard !setupDone else { return }
        UserDefaults.standard.set(true, forKey: "WiredPad.setupDone")
        setupDone = true
        start()
    }

    /// Offering AWDL keeps it running, which slows the Wi-Fi network. It is offered while this
    /// iPad is not on a Wi-Fi network, when AWDL is the only way to reach it, and in a session
    /// while the Mac asks for it.
    private var macWantsPeerToPeer = false
    private var onWiFiNetwork = true
    private var listenersOfferPeerToPeer = false
    private let wifiMonitor = NWPathMonitor(requiredInterfaceType: .wifi)
    private var offersPeerToPeer: Bool { !onWiFiNetwork || (session != nil && macWantsPeerToPeer) }

    private func updatePeerToPeer() {
        guard offersPeerToPeer != listenersOfferPeerToPeer else { return }
        // Links already accepted keep running when the listeners restart.
        restartWiFiListener()
        pairListener?.cancel()
        pairListener = nil
        updatePairingListener()
    }

    /// Tells nearby hosts over Bluetooth when this iPad joins or leaves a Wi-Fi network.
    private lazy var networkHint = UUID(uuidString: PairingStore.deviceID).map { NetworkHintBeacon(deviceID: $0) }

    private func refreshNetworkHint() {
        networkHint?.update(onWiFiNetwork: onWiFiNetwork, port: wifiListener?.port?.rawValue)
    }

    /// Whether no path but a call is left.
    private var wantsCall: Bool { setupDone && !route.usb && !route.wifi }

    /// Calls the Mac, or any paired one without a session, while nothing else connects.
    private func updateCalls(after delay: TimeInterval) {
        guard wantsCall, UIApplication.shared.applicationState != .background else { return caller.stop() }
        let addresses = MacAddresses.all
        let macs = pairing.peers.compactMap { peer -> MacCaller.Mac? in
            guard session == nil || peer.id == sessionMacID, let known = addresses[peer.id],
                  let key = pairing.key(for: peer.id) else { return nil }
            return MacCaller.Mac(id: peer.id, key: key, endpoints: known.endpoints)
        }
        caller.call(macs, after: delay)
    }

    /// Takes an address typed in for a Mac.
    fileprivate func setAddress(_ text: String, for mac: PairingStore.Peer) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard pairing.key(for: mac.id) != nil, text != MacAddresses.all[mac.id]?.added ?? "" else { return }
        MacAddresses.all[mac.id, default: MacAddresses()].added = text
        if session == nil { status = waitingStatus }
        updateCalls(after: 0)
    }

    /// What the waiting screen says. A Mac whose address is known need not be on USB.
    private var waitingStatus: String {
        let known = MacAddresses.all
        let canCall = pairing.peers.contains { known[$0.id]?.endpoints.isEmpty == false }
        return L10n.tr(canCall ? "ipad.status.waiting.any" : "ipad.status.waiting")
    }

    private func start() {
        guard setupDone else { return }
        if session == nil { status = waitingStatus }
        updateCalls(after: 2)
        wifiMonitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                guard let self else { return }
                self.onWiFiNetwork = path.status == .satisfied
                self.updatePeerToPeer()
                self.refreshNetworkHint()
            }
        }
        _ = networkHint
        refreshNetworkHint()
        wifiMonitor.start(queue: .main)
        startUSBListener()
        restartWiFiListener()
        updatePairingListener()
    }

    private func stopListeners() {
        caller.stop()
        for listener in [usbListener, wifiListener, awareListener, pairListener] { listener?.cancel() }
        usbListener = nil
        wifiListener = nil
        awareListener = nil
        pairListener = nil
    }

    /// The USB tunnel arrives through usbmuxd on the loopback interface. Refusing every
    /// other interface keeps this unauthenticated port off the local network.
    private func startUSBListener() {
        guard usbListener == nil else { return }
        do {
            let parameters = NWParameters.tcp
            parameters.requiredInterfaceType = .loopback
            let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: Wire.port)!)
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                self.incoming(NetworkLink(kind: .usb, connection: connection, queue: self.queue))
            }
            listener.stateUpdateHandler = { [weak self] state in
                if case .failed(let error) = state {
                    DispatchQueue.main.async {
                        guard let self, self.usbListener === listener else { return }
                        self.status = L10n.tr("ipad.error.listener", error.localizedDescription)
                        self.usbListener = nil
                        listener.cancel()
                        self.scheduleListenerRestart()
                    }
                }
            }
            listener.start(queue: queue)
            usbListener = listener
        } catch {
            status = L10n.tr("ipad.error.listener.start", error.localizedDescription)
            scheduleListenerRestart()
        }
    }

    /// Encrypted Wi-Fi sessions, open only to Macs that hold a pairing key.
    private func restartWiFiListener() {
        wifiListener?.cancel()
        wifiListener = nil
        awareListener?.cancel()
        awareListener = nil
        let keys = pairing.peers.compactMap { peer in pairing.key(for: peer.id).map { (identity: peer.id, key: $0) } }
        guard !keys.isEmpty,
              let listener = try? NWListener(using: SecureTransport.serverParameters(keys: keys,
                                                                                     peerToPeer: offersPeerToPeer))
        else { return }
        listenersOfferPeerToPeer = offersPeerToPeer
        startAwareListener(keys: keys)
        listener.service = NWListener.Service(name: deviceName, type: Wire.sessionService, domain: nil,
                                              txtRecord: advertisement)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            self.incoming(NetworkLink(kind: .wifi, connection: connection, queue: self.queue))
        }
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state { linkLog.error("Wi-Fi listener failed: \(error.localizedDescription, privacy: .public)") }
            if case .ready = state { DispatchQueue.main.async { self?.refreshNetworkHint() } }
        }
        listener.start(queue: queue)
        wifiListener = listener
    }

    /// Wi-Fi Aware is a cross-vendor standard, so hosts other than a Mac can reach this iPad
    /// this way. macOS has no Wi-Fi Aware API, so a Mac never uses it. Hosts still need a
    /// WiredPad pairing key: the link uses the same encrypted transport as Wi-Fi.
    private func startAwareListener(keys: [(identity: String, key: Data)]) {
        #if canImport(WiFiAware)
        guard #available(iOS 26.0, *), WACapabilities.supportedFeatures.contains(.wifiAware),
              let service = WAPublishableService.allServices[Wire.sessionService] else { return }
        let provider = WAPublisherListener.wifiAware(.connecting(to: service, from: .allPairedDevices,
                                                                 datapath: .realtime))
        let parameters = SecureTransport.serverParameters(keys: keys, peerToPeer: false)
        provider.configureParameters(parameters)
        guard let listener = try? NWListener(service: provider.service, using: parameters) else { return }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            self.incoming(NetworkLink(kind: .wifi, connection: connection, queue: self.queue))
        }
        listener.stateUpdateHandler = { state in
            if case .failed(let error) = state { linkLog.error("Wi-Fi Aware listener failed: \(error.localizedDescription, privacy: .public)") }
        }
        listener.start(queue: queue)
        awareListener = listener
        #endif
    }

    /// Pairing is offered only while the waiting screen shows, one request at a time, and
    /// pauses after repeated declined or failed attempts.
    private func updatePairingListener() {
        let now = ProcessInfo.processInfo.systemUptime
        let wanted = !connected && pairingServer == nil && now >= pairingPausedUntil
        if !wanted {
            pairListener?.cancel()
            pairListener = nil
            if now < pairingPausedUntil {
                DispatchQueue.main.asyncAfter(deadline: .now() + (pairingPausedUntil - now) + 0.1) { [weak self] in
                    self?.updatePairingListener()
                }
            }
            return
        }
        guard pairListener == nil,
              let listener = try? NWListener(using: SecureTransport.pairingParameters(peerToPeer: offersPeerToPeer))
        else { return }
        listener.service = NWListener.Service(name: deviceName, type: Wire.pairingService, domain: nil,
                                              txtRecord: advertisement)
        listener.newConnectionHandler = { [weak self] connection in
            DispatchQueue.main.async {
                guard let self, self.pairingServer == nil, !self.connected else { connection.cancel(); return }
                self.beginPairing(NetworkLink(kind: .wifi, connection: connection, queue: self.queue))
            }
        }
        listener.stateUpdateHandler = { state in
            if case .failed(let error) = state { linkLog.error("pairing listener failed: \(error.localizedDescription, privacy: .public)") }
        }
        listener.start(queue: queue)
        pairListener = listener
    }

    private var advertisement: NWTXTRecord {
        NWTXTRecord(["id": PairingStore.deviceID, "name": deviceName])
    }

    private func beginPairing(_ link: NetworkLink) {
        let server = PairingServer(link: link, store: pairing, iPadName: deviceName)
        server.onPrompt = { [weak self] macName, code in
            self?.pairingPrompt = PairingPrompt(macName: macName, code: code)
        }
        server.onFinish = { [weak self] paired in
            guard let self else { return }
            self.pairingServer = nil
            self.pairingPrompt = nil
            if paired {
                self.pairedMacs = self.pairing.peers
                self.restartWiFiListener()
            } else {
                let now = ProcessInfo.processInfo.systemUptime
                self.pairingFailures = self.pairingFailures.filter { now - $0 < 60 } + [now]
                if self.pairingFailures.count >= 3 {
                    self.pairingFailures.removeAll()
                    self.pairingPausedUntil = now + 60
                }
            }
            self.updatePairingListener()
        }
        pairingServer = server
        pairListener?.cancel()
        pairListener = nil
        server.start()
    }

    func answerPairing(_ allow: Bool) {
        pairingServer?.answer(allow)
    }

    func forget(_ mac: PairingStore.Peer) {
        pairing.remove(peerID: mac.id)
        pairedMacs = pairing.peers
        MacAddresses.all[mac.id] = nil
        updateCalls(after: 0)
        restartWiFiListener()
        if mac.id == sessionMacID, let session {
            // Drop Wi-Fi paths from a removed Mac right away; USB stays trusted.
            sessionQueue.async { if !session.has(.usb) { DispatchQueue.main.async { self.endSession() } } }
        }
    }

    /// This end's view of a link's rank; the Mac ranks its links the same way.
    private static func rank(of link: NetworkLink) -> Int {
        if link.kind == .usb { return 0 }
        if link.isCall { return NetworkPath.remote.rank }
        switch link.interfaceClass {
        case .wired: return NetworkPath.wiredLAN.rank
        case .peerToPeer: return NetworkPath.peerToPeer.rank
        case .wifiAware: return NetworkPath.wifiAware.rank
        case .wifi, .other: return NetworkPath.wifiLAN.rank
        }
    }

    private func incoming(_ link: NetworkLink) {
        LinkHandshake.server(link) { [weak self] hello in
            DispatchQueue.main.async {
                guard let self, let hello, hello.kind == link.kind else { link.close(); return }
                self.accept(link, hello: hello)
            }
        }
    }

    private func accept(_ link: NetworkLink, hello: LinkHello) {
        if let session, session.id == hello.sessionID, hello.macID == sessionMacID {
            let received = sessionQueue.sync { session.receivedSequence }
            LinkHandshake.welcome(LinkWelcome(sessionID: session.id, iPadID: PairingStore.deviceID,
                                              iPadName: deviceName, received: received, resumed: true,
                                              interface: link.interfaceClass), on: link)
            sessionQueue.async {
                // A call is made only after the one before has ended for this end.
                if link.isCall { session.drop(rank: NetworkPath.remote.rank) }
                session.attach(link, peerReceived: hello.received, rank: Self.rank(of: link))
            }
            return
        }
        guard !hello.resume else {
            // The Mac is trying to resume a session this iPad no longer has; tell it to start over.
            LinkHandshake.welcome(LinkWelcome(sessionID: hello.sessionID, iPadID: PairingStore.deviceID,
                                              iPadName: deviceName, received: 0, resumed: false), on: link)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { link.close() }
            return
        }
        // Wi-Fi peers already proved a pairing key during the TLS handshake; this also
        // rejects a paired Mac claiming another Mac's identity.
        if link.kind == .wifi, pairing.key(for: hello.macID) == nil { link.close(); return }
        endSession()
        let created = WireSession(id: hello.sessionID, queue: sessionQueue)
        created.onMessage = { [weak self, weak created] type, data in
            guard let created else { return }
            self?.handleMessage(type, data, in: created)
        }
        created.onLinksChanged = { [weak self] status in
            DispatchQueue.main.async { self?.linksChanged(status) }
        }
        created.onGoodbye = { [weak self, weak created] in
            DispatchQueue.main.async {
                guard let self, let created, self.session === created else { return }
                self.endSession(status: L10n.tr("ipad.status.disconnected"))
            }
        }
        session = created
        macWantsPeerToPeer = false
        updatePeerToPeer()
        sessionMacID = hello.macID
        sessionMacName = hello.macName
        LinkHandshake.welcome(LinkWelcome(sessionID: created.id, iPadID: PairingStore.deviceID,
                                          iPadName: deviceName, received: 0, resumed: false,
                                          interface: link.interfaceClass), on: link)
        sessionQueue.async { [weak self] in
            self?.decoder.reset()
            created.attach(link, peerReceived: 0, rank: Self.rank(of: link))
        }
        beginSession(created, with: hello)
    }

    /// The size the Mac starts at, before it follows the canvas. WiredPad 0.1 on the Mac never
    /// goes beyond it, so there a closed iPhone that folds gives one that its open screen fits
    /// in. Opening at most doubles each side.
    private func startingSize(for mac: LinkHello) -> CGSize {
        let pixels = screen.nativeBounds
        let long = max(pixels.width, pixels.height), short = min(pixels.width, pixels.height)
        guard folds, screen === UIScreen.main, mac.letsVideoGrow != true else {
            lastTry = nil
            return CGSize(width: long, height: short)
        }
        // That Mac also keeps its display between connections. One made for a smaller screen
        // cannot take the open size, and the Mac gives up before any video, again and again. So
        // after a try with no video the next goes the other way, and one that worked is kept for
        // a day, by when the Mac may have started afresh.
        let refusedKey = "WiredPad.openSizeRefused." + mac.macID
        let defaults = UserDefaults.standard
        if let lastTry, lastTry.macID == mac.macID, !lastTry.sawVideo {
            defaults.set(lastTry.openSize ? Date() : nil, forKey: refusedKey)
        }
        let refused = defaults.object(forKey: refusedKey) as? Date
        let openSize = refused.map { Date().timeIntervalSince($0) > 24 * 60 * 60 } ?? true
        lastTry = (mac.macID, openSize, false)
        guard openSize else { return CGSize(width: long, height: short) }
        let limit = CGFloat(DisplaySize.limit)
        return CGSize(width: min(limit, long * 2), height: min(limit, short * 2))
    }

    private func beginSession(_ session: WireSession, with mac: LinkHello) {
        canvas?.resetVideo()
        connected = true
        status = L10n.tr("ipad.status.connected")
        stopVolumeForwarding()
        startVolumeForwarding()
        showDiagnostics = false
        captureStopped = false
        pairingServer?.answer(false)
        updatePairingListener()
        let pixels = startingSize(for: mac)
        let logicalScreen = screen.bounds
        var codecs: [String] = []
        if VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) { codecs.append("hevc") }
        if VTIsHardwareDecodeSupported(kCMVideoCodecType_H264) { codecs.append("h264") }
        guard !codecs.isEmpty else {
            status = L10n.tr("ipad.error.decoder.unavailable")
            endSession()
            return
        }
        // Before iOS 17 a video layer shows HDR without being asked to, where the device can. iOS 15
        // does not say by how much; the Mac only looks whether this is more than 1.
        let headroom: Double = if #available(iOS 17.0, *) {
            Double(screen.potentialEDRHeadroom)
        } else {
            AVPlayer.eligibleForHDRPlayback ? 2 : 1
        }
        // Even sizes, as the Mac requires, rounded like the canvas sizes; an iPhone's are odd.
        let hello = DisplayHello(width: Int(pixels.width) / 4 * 4, height: Int(pixels.height) / 4 * 4,
                                 logicalWidth: Int(max(logicalScreen.width, logicalScreen.height)),
                                 logicalHeight: Int(min(logicalScreen.width, logicalScreen.height)),
                                 protocolVersion: Wire.version,
                                 hardwareDecoders: codecs,
                                 maximumFramesPerSecond: screen.maximumFramesPerSecond,
                                 pixelsPerInch: Self.screenPixelsPerInch(),
                                 edrHeadroom: headroom,
                                 wideColor: screen.traitCollection.displayGamut == .P3,
                                 deviceKind: UIDevice.current.userInterfaceIdiom == .phone ? "iPhone" : "iPad",
                                 biometry: Self.biometry(), showsDeck: true, playsSound: true, playsSoundFrames: true, folds: folds)
        if let payload = try? JSONEncoder().encode(hello) { session.send(.hello, payload) }
        brightnessObservation = NotificationCenter.default.addObserver(
            forName: UIScreen.brightnessDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.sendBrightnessState() }
        sendBrightnessState()
        startBatteryReporting()
        // The Mac starts at the full screen; the canvas tells it the actual area.
        sentSize = nil
        if let canvas { canvasResized(canvas.bounds.size) }
        telemetryTimer?.invalidate()
        telemetryTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.sendTelemetry()
        }
    }

    /// A session outlives a lost link for a while, so a cable pull with no Wi-Fi path, or a
    /// brief Wi-Fi drop, resumes without starting over.
    private func linksChanged(_ status: WireSession.LinkStatus) {
        route = status
        linklessEnd?.cancel()
        linklessEnd = nil
        // Lost, the Mac tries every nearby path at once. Give those a moment.
        updateCalls(after: 0.7)
        guard !status.usb, !status.wifi, session != nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.endSession(status: L10n.tr("ipad.status.disconnected")) }
        linklessEnd = work
        DispatchQueue.main.asyncAfter(deadline: .now() + WireSession.patience, execute: work)
    }

    private func endSession(status newStatus: String? = nil) {
        linklessEnd?.cancel()
        linklessEnd = nil
        if let session {
            sessionQueue.async { session.invalidate() }
        }
        session = nil
        sessionMacID = nil
        sessionMacName = nil
        route = WireSession.LinkStatus()
        telemetryTimer?.invalidate()
        if let brightnessObservation { NotificationCenter.default.removeObserver(brightnessObservation) }
        brightnessObservation = nil
        stopBatteryReporting()
        captureStopped = false
        deck = nil
        capsLock = nil
        if isSoundOutput { stopSharingVolume() }
        isSoundOutput = false
        soundPlayer.stop()
        if connected {
            connected = false
            stopVolumeForwarding()
            canvas?.resetVideo()
        }
        if let newStatus { status = newStatus }
        macWantsPeerToPeer = false
        updatePeerToPeer()
        updatePairingListener()
        updateCalls(after: 2)
    }

    private func scheduleListenerRestart() {
        guard !listenerRestartScheduled else { return }
        listenerRestartScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            self.listenerRestartScheduled = false
            if UIApplication.shared.applicationState == .active { self.start() }
        }
    }

    /// The kind of Touch ID, Face ID or Optic ID this device has, for the Mac to name it.
    private static func biometry() -> String? {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return nil }
        switch context.biometryType {
        case .touchID: return "touchID"
        case .faceID: return "faceID"
        case .opticID: return "opticID"
        default: return nil
        }
    }

    /// How many points of this screen a finger crosses in an inch.
    static let pointsPerInch = UIDevice.current.userInterfaceIdiom == .phone
        ? 460.0 / 3 : Double(screenPixelsPerInch()) / UIScreen.main.scale

    private static func screenPixelsPerInch() -> Int {
        var machine = utsname()
        uname(&machine)
        let identifier = withUnsafeBytes(of: &machine.machine) { bytes in
            String(cString: bytes.baseAddress!.assumingMemoryBound(to: CChar.self))
        }
        // iPad mini 4, 5, 6 and A17 Pro have 326 ppi; supported full-size iPads use 264 ppi.
        if ["iPad5,1", "iPad5,2", "iPad11,1", "iPad11,2", "iPad14,1", "iPad14,2", "iPad16,1", "iPad16,2"]
            .contains(identifier) { return 326 }
        return 264
    }

    private func setSoundOutput(_ chosen: Bool) {
        if chosen, isSoundOutput {
            // The Mac made its output anew, which may have a volume now or no longer have one.
            forgetMacVolume()
            sendVolume(AVAudioSession.sharedInstance().outputVolume)
        } else if chosen {
            stopVolumeForwarding()
            isSoundOutput = true
            soundPlayer.setChosen(true)
            startSharingVolume()
        } else if isSoundOutput {
            stopSharingVolume()
            isSoundOutput = false
            soundPlayer.setChosen(false)
            startVolumeForwarding()
        }
    }

    /// Keeps this iPad's volume and the one the Mac shows for it the same.
    private func startSharingVolume() {
        makeVolumeView()
        forgetMacVolume()
        let audio = AVAudioSession.sharedInstance()
        // What stopVolumeForwarding() has just put back may take a moment.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.isSoundOutput, self.volumeObservation == nil else { return }
            self.sendVolume(audio.outputVolume)
            self.volumeObservation = audio.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
                guard let level = change.newValue else { return }
                DispatchQueue.main.async { self?.volumeChanged(to: level) }
            }
        }
    }

    private func stopSharingVolume() {
        volumeObservation = nil
        forgetMacVolume()
        volumeView?.removeFromSuperview()
        volumeView = nil
    }

    /// Until the Mac answers with a volume of its own, the buttons are for this speaker, as usual.
    private func forgetMacVolume() {
        volumeAnswer?.cancel()
        macHasVolume = false
        // Shown, the view would keep iPadOS from showing the volume when a button is pressed.
        volumeView?.isHidden = true
    }

    private func volumeChanged(to level: Float) {
        guard isSoundOutput else { return }
        let change = level - sharedVolume
        // The iPad may round what the Mac asked for, which is not a change of its own.
        let justSet = ProcessInfo.processInfo.systemUptime - sharedVolumeSetAt < 0.5
        guard abs(change) > (justSet ? 0.035 : 0.001) else {
            sharedVolume = level
            return
        }
        // Control Center's slider moves it while the app is inactive.
        guard macHasVolume, UIApplication.shared.applicationState == .active else { return sendVolume(level) }
        // The buttons are the Mac's volume keys, as with any other output. Held down, they move
        // the volume by several of the Mac's sixteenths at a time.
        sharedVolume = level
        for _ in 0..<max(1, Int((abs(change) * 16).rounded())) { sendVolumeStep(change > 0 ? 1 : -1) }
        // The Mac answers with the volume it has then. If it does not, it gets this one.
        volumeAnswer?.cancel()
        let answer = DispatchWorkItem { [weak self] in
            guard let self, self.isSoundOutput else { return }
            self.sendVolume(AVAudioSession.sharedInstance().outputVolume)
        }
        volumeAnswer = answer
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: answer)
    }

    private func sendVolume(_ level: Float) {
        sharedVolume = level
        guard let session, connected, let data = try? JSONEncoder().encode(SoundVolume(level: level)) else { return }
        session.send(.soundVolume, data)
    }

    /// The volume the Mac has for this iPad.
    private func takeVolume(_ volume: SoundVolume) {
        volumeAnswer?.cancel()
        soundPlayer.setMuted(volume.muted)
        // The Mac shows the changes, so the iPad need not.
        macHasVolume = true
        volumeView?.isHidden = false
        guard abs(volume.level - sharedVolume) > 0.001 else { return }
        sharedVolume = volume.level
        sharedVolumeSetAt = ProcessInfo.processInfo.systemUptime
        setIPadVolume(volume.level)
    }

    private func startVolumeForwarding() {
        guard connected, !isSoundOutput, UIApplication.shared.applicationState == .active,
              volumeObservation == nil else { return }
        let audio = AVAudioSession.sharedInstance()
        do {
            try audio.setCategory(.ambient)
            try audio.setActive(true)
            volumeSessionActive = true
        } catch {
            status = L10n.tr("ipad.error.volume", error.localizedDescription)
            return
        }
        originalVolume = audio.outputVolume
        volumeBaseline = min(0.9, max(0.1, audio.outputVolume))
        volumeReady = false
        makeVolumeView()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.volumeView?.layoutIfNeeded()
            self.setIPadVolume(self.volumeBaseline)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                guard let self, self.volumeObservation != nil else { return }
                self.volumeBaseline = audio.outputVolume
                self.volumeReady = true
            }
        }
        volumeObservation = audio.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let volume = change.newValue else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                guard self.volumeReady else {
                    self.volumeBaseline = volume
                    return
                }
                guard self.connected, UIApplication.shared.applicationState == .active,
                      self.volumeObservation != nil,
                      abs(volume - self.volumeBaseline) > 0.001 else { return }
                self.sendVolumeStep(volume > self.volumeBaseline ? 1 : -1)
                self.setIPadVolume(self.volumeBaseline)
            }
        }
    }

    /// Its slider is the only way an app can set the volume.
    private func makeVolumeView() {
        let view = MPVolumeView(frame: CGRect(x: -100, y: -100, width: 100, height: 20))
        if let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: { $0.isKeyWindow }) {
            window.addSubview(view)
        }
        volumeView = view
        view.layoutIfNeeded()
    }

    private func stopVolumeForwarding() {
        guard !isSoundOutput else { return }
        volumeObservation = nil
        volumeReady = false
        if let originalVolume { setIPadVolume(originalVolume) }
        originalVolume = nil
        volumeView?.removeFromSuperview()
        volumeView = nil
        if volumeSessionActive {
            try? AVAudioSession.sharedInstance().setActive(false)
            volumeSessionActive = false
        }
    }

    private func setIPadVolume(_ value: Float) {
        guard let slider = volumeSlider else { return }
        slider.value = value
        slider.sendActions(for: .valueChanged)
    }

    private var volumeSlider: UISlider? {
        guard let volumeView else { return nil }
        func find(in view: UIView) -> UISlider? {
            if let slider = view as? UISlider { return slider }
            for child in view.subviews {
                if let slider = find(in: child) { return slider }
            }
            return nil
        }
        return find(in: volumeView)
    }

    func sceneChanged(_ phase: ScenePhase) {
        switch phase {
        case .background:
            needsFreshConnection = true
            stopVolumeForwarding()
            caller.stop()
        case .inactive:
            stopVolumeForwarding()
        case .active:
            if needsFreshConnection {
                needsFreshConnection = false
                endSession(status: waitingStatus)
                stopListeners()
                sessionQueue.async { [weak self] in self?.decoder.reset() }
                scheduleListenerRestart()
            } else {
                startVolumeForwarding()
                updateCalls(after: 2)
            }
        @unknown default: break
        }
    }

    private func sendVolumeStep(_ direction: Int) {
        guard let session, connected,
              let data = try? JSONEncoder().encode(VolumeStep(direction: direction)) else { return }
        session.send(.volumeStep, data)
    }

    private func sendBrightnessState() {
        guard let session, connected,
              let data = try? JSONEncoder().encode(BrightnessLevel(value: Double(screen.brightness))) else { return }
        session.send(.brightnessState, data)
    }

    private func startBatteryReporting() {
        stopBatteryReporting()
        UIDevice.current.isBatteryMonitoringEnabled = true
        batteryObservations = [UIDevice.batteryLevelDidChangeNotification,
                               UIDevice.batteryStateDidChangeNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) { [weak self] _ in
                self?.sendBatteryState()
            }
        }
        sendBatteryState()
        sentAccessoryBatteries = nil
#if !APP_STORE
        accessoryBatteryReader = AccessoryBatteryReader { [weak self] accessories in
            self?.sendAccessoryBatteries(accessories)
        }
#endif
    }

    private func stopBatteryReporting() {
#if !APP_STORE
        accessoryBatteryReader = nil
#endif
        sentAccessoryBatteries = nil
        batteryObservations.forEach { NotificationCenter.default.removeObserver($0) }
        batteryObservations = []
        UIDevice.current.isBatteryMonitoringEnabled = false
    }

    private func sendBatteryState() {
        let device = UIDevice.current
        // The level is -1 while the state is unknown.
        guard let session, connected, device.batteryState != .unknown, device.batteryLevel >= 0,
              let data = try? JSONEncoder().encode(BatteryState(level: Double(device.batteryLevel),
                                                                charging: device.batteryState == .charging,
                                                                full: device.batteryState == .full))
        else { return }
        session.send(.battery, data)
    }

    private func sendAccessoryBatteries(_ accessories: [AccessoryBattery]) {
        guard let session, connected, accessories != sentAccessoryBatteries,
              let data = try? JSONEncoder().encode(AccessoryBatteries(accessories: accessories)) else { return }
        sentAccessoryBatteries = accessories
        session.send(.accessoryBatteries, data)
    }

    /// Runs on the session queue.
    private func handleMessage(_ type: UInt8, _ data: Data, in session: WireSession) {
        if type == WireType.videoFormat.rawValue,
           let format = try? JSONDecoder().decode(VideoFormat.self, from: data) {
            do { try decoder.configure(format) }
            catch { DispatchQueue.main.async { self.videoStatus = error.localizedDescription } }
        } else if type == WireType.videoFrame.rawValue {
            let start = ProcessInfo.processInfo.systemUptime
            do {
                try decoder.decode(data)
                let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
                DispatchQueue.main.async {
                    self.decodedFrames += 1
                    self.totalDecodeMS += elapsed
                }
            } catch { DispatchQueue.main.async { self.videoStatus = error.localizedDescription; self.droppedFrames += 1 } }
        } else if type == WireType.telemetry.rawValue,
                  let report = try? JSONDecoder().decode(VideoTelemetry.self, from: data) {
            DispatchQueue.main.async {
                self.macVideoStatus = L10n.tr("ipad.telemetry.mac", report.frames,
                                              report.averageProcessingMS, report.queuedBytes / 1024)
            }
        } else if type == WireType.diagnostics.rawValue,
                  let control = try? JSONDecoder().decode(DiagnosticsControl.self, from: data) {
            DispatchQueue.main.async { self.showDiagnostics = control.visible }
        } else if type == WireType.brightnessSet.rawValue,
                  let request = try? JSONDecoder().decode(BrightnessLevel.self, from: data),
                  request.value.isFinite, (0...1).contains(request.value) {
            DispatchQueue.main.async {
                guard self.session === session, self.connected else { return }
                self.screen.brightness = CGFloat(request.value)
                self.sendBrightnessState()
            }
        } else if type == WireType.deck.rawValue,
                  let deck = try? JSONDecoder().decode(Deck.self, from: data) {
            DispatchQueue.main.async {
                guard self.session === session, self.connected else { return }
                self.deck = deck
            }
        } else if type == WireType.capsLock.rawValue, let flag = data.first {
            DispatchQueue.main.async {
                guard self.session === session, self.connected else { return }
                self.capsLock = flag == 1
            }
        } else if type == WireType.capture.rawValue, let flag = data.first {
            DispatchQueue.main.async { self.captureStopped = flag == 0 }
        } else if type == WireType.sound.rawValue {
            soundPlayer.play(data)
        } else if type == WireType.soundFrames.rawValue {
            soundPlayer.play(frames: data)
        } else if type == WireType.soundOutput.rawValue, let flag = data.first {
            DispatchQueue.main.async {
                guard self.session === session, self.connected else { return }
                self.setSoundOutput(flag == 1)
            }
        } else if type == WireType.soundVolume.rawValue,
                  let volume = try? JSONDecoder().decode(SoundVolume.self, from: data), (0...1).contains(volume.level) {
            DispatchQueue.main.async {
                guard self.session === session, self.connected, self.isSoundOutput else { return }
                self.takeVolume(volume)
            }
        } else if type == WireType.peerToPeer.rawValue, let flag = data.first {
            DispatchQueue.main.async {
                self.macWantsPeerToPeer = flag == 1
                self.updatePeerToPeer()
            }
        } else if type == WireType.reach.rawValue,
                  let reach = try? JSONDecoder().decode(MacReach.self, from: data) {
            DispatchQueue.main.async {
                guard self.session === session, let macID = self.sessionMacID,
                      self.pairing.key(for: macID) != nil else { return }
                MacAddresses.all[macID, default: MacAddresses()].given = reach
            }
        } else if type == WireType.keySetup.rawValue {
            DispatchQueue.main.async { self.setUpKeys(for: session) }
        } else if type == WireType.signRequest.rawValue,
                  let request = try? JSONDecoder().decode(SignRequest.self, from: data) {
            DispatchQueue.main.async { self.sign(request, for: session) }
        } else if type == WireType.signCancel.rawValue,
                  let cancel = try? JSONDecoder().decode(SignCancel.self, from: data) {
            DispatchQueue.main.async { self.signingContexts[cancel.id]?.invalidate() }
        } else if type == WireType.pairingRequest.rawValue {
            // Only over the USB tunnel: plugging in is what authorizes a new Mac.
            guard session.has(.usb) else { return }
            DispatchQueue.main.async { self.provideKey(to: session) }
        }
    }

    private let signingQueue = DispatchQueue(label: "WiredPad.signing")
    /// The prompts up or waiting for their turn, so the Mac can take them back.
    private var signingContexts: [UUID: LAContext] = [:]

    /// Makes this Mac's keys once the user confirms, and sends the Mac their public halves.
    private func setUpKeys(for session: WireSession) {
        guard session === self.session, let macID = sessionMacID else { return }
        let reason = L10n.tr("ipad.signing.setup", sessionMacName ?? "Mac", UIDevice.current.model)
        signingQueue.async { [deviceName] in
            let answer: DeviceKeys
            do {
                answer = DeviceKeys(keys: try DeviceKeyStore.setUp(mac: macID, reason: reason),
                                    deviceName: deviceName, error: nil)
            } catch {
                answer = DeviceKeys(keys: [:], deviceName: deviceName, error: error.localizedDescription)
            }
            if let data = try? JSONEncoder().encode(answer) { session.send(.deviceKeys, data) }
        }
    }

    /// Signs for the Mac once the user confirms with Touch ID or Face ID. One request at a time.
    private func sign(_ request: SignRequest, for session: WireSession) {
        guard session === self.session, let macID = sessionMacID else { return }
        let context = LAContext()
        signingContexts[request.id] = context
        signingQueue.async { [weak self] in
            defer { DispatchQueue.main.async { self?.signingContexts[request.id] = nil } }
            var response: SignResponse
            do {
                let signature = try DeviceKeyStore.sign(request.data, for: request.purpose, mac: macID,
                                                        reason: request.reason, context: context)
                response = SignResponse(id: request.id, signature: signature, error: nil)
            } catch {
                linkLog.error("signing failed: \(error.localizedDescription, privacy: .public)")
                response = SignResponse(id: request.id, signature: nil, error: error.localizedDescription)
            }
            if let data = try? JSONEncoder().encode(response) { session.send(.signResponse, data) }
        }
    }

    private func provideKey(to session: WireSession) {
        guard session === self.session, let macID = sessionMacID else { return }
        let key = pairing.key(for: macID) ?? PairingStore.newKey()
        pairing.save(peerID: macID, name: sessionMacName ?? "Mac", key: key)
        pairedMacs = pairing.peers
        let message = PairingKeyMessage(iPadID: PairingStore.deviceID, iPadName: deviceName, key: key)
        if let data = try? JSONEncoder().encode(message) { session.send(.pairingKey, data) }
        restartWiFiListener()
    }

    func sendTouches(_ points: [TouchPoint]) {
        guard let session, connected,
              let data = try? JSONEncoder().encode(TouchPacket(points: points)) else { return }
        session.send(.touches, data)
    }

    func sendPen(_ samples: [PenSample]) {
        guard let session, connected, !samples.isEmpty,
              let data = try? JSONEncoder().encode(PenPacket(samples: samples)) else { return }
        session.send(.pen, data)
    }

    func sendPenDoubleTap() {
        guard let session, connected else { return }
        session.send(.penDoubleTap, Data())
    }

    func sendKeys(_ keys: HeldKeys) {
        guard let session, connected, let data = try? JSONEncoder().encode(keys) else { return }
        session.send(.heldKeys, data)
    }

    func sendTrackpad(_ event: TrackpadEvent) {
        guard let session, connected, let data = try? JSONEncoder().encode(event) else { return }
        session.send(.trackpad, data)
    }

    private var sentSize: DisplaySize?
    private var pendingResize: DispatchWorkItem?

    /// Asks the Mac to match the video area once it has settled: a rotation or window
    /// resize passes through sizes on its way.
    fileprivate func canvasResized(_ points: CGSize) {
        guard points.width >= 120, points.height >= 120 else { return }
        let scale = screen.nativeScale
        // HiDPI needs exactly twice the points in pixels, so keep both even.
        func pixels(_ value: CGFloat) -> Int { max(4, Int(value * scale) / 4 * 4) }
        let width = pixels(points.width), height = pixels(points.height)
        let size = DisplaySize(width: width, height: height, logicalWidth: Int(Double(width) / scale),
                               logicalHeight: Int(Double(height) / scale))
        pendingResize?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let session = self.session, self.connected, size != self.sentSize,
                  let data = try? JSONEncoder().encode(size) else { return }
            self.sentSize = size
            session.send(.displaySize, data)
        }
        pendingResize = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func sendTelemetry() {
        guard let session, connected else { return }
        let report = VideoTelemetry(side: "ipad", frames: decodedFrames,
                                    droppedFrames: droppedFrames + max(0, decodedFrames - displayedFrames - droppedFrames),
                                    averageProcessingMS: decodedFrames > 0 ? totalDecodeMS / Double(decodedFrames) : 0,
                                    queuedBytes: 0, bitRate: 0, sound: soundPlayer.report)
        let path = route.primaryRank == NetworkPath.remote.rank ? "Remote"
            : route.usb ? (route.wifi ? "USB+Wi-Fi" : "USB") : (route.wifi ? "Wi-Fi" : "-")
        videoStatus = L10n.tr("ipad.telemetry.video", decodedFrames, report.averageProcessingMS,
                              displayedFrames, report.droppedFrames, macVideoStatus) + " / " + path
        if let data = try? JSONEncoder().encode(report) { session.send(.telemetry, data) }
        decodedFrames = 0
        displayedFrames = 0
        droppedFrames = 0
        totalDecodeMS = 0
    }
}

private struct TouchScreen: UIViewRepresentable {
    let session: PadSession
    let onTouches: ([TouchPoint]) -> Void

    func makeUIView(context: Context) -> TouchCanvas {
        let canvas = TouchCanvas()
        canvas.onTouches = onTouches
        canvas.onPen = { [weak session] samples in session?.sendPen(samples) }
        canvas.onPenDoubleTap = { [weak session] in session?.sendPenDoubleTap() }
        canvas.onResize = { [weak session] size in session?.canvasResized(size) }
        session.canvas = canvas
        return canvas
    }

    func updateUIView(_ uiView: TouchCanvas, context: Context) {
        session.canvas = uiView
        uiView.onTouches = onTouches
    }
}

private final class TouchCanvas: UIView {
    private let videoLayer = AVSampleBufferDisplayLayer()
    var onTouches: (([TouchPoint]) -> Void)?
    var onPen: (([PenSample]) -> Void)?
    var onPenDoubleTap: (() -> Void)?
    var onResize: ((CGSize) -> Void)?
    private var fingers: [ObjectIdentifier: (Int, CGPoint)] = [:]
    private var penHovering = false
    private var penTouching = false
    /// The size of the last frame, whose shape the layer keeps.
    private var pictureSize = CGSize.zero

    /// Where the Mac's screen is seen: all of the view, unless the Mac has not made its screen
    /// this shape. Then there are black bars beside it.
    private var picture: CGRect {
        pictureSize == .zero ? bounds : AVMakeRect(aspectRatio: pictureSize, insideRect: bounds)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .black
        // While the Mac catches up with a rotation or window resize, frames of the old shape
        // are fitted rather than stretched.
        videoLayer.videoGravity = .resizeAspect
        // Video in a layer is tone mapped to SDR unless the layer asks for the full range.
        if #available(iOS 26.0, *) {
            videoLayer.preferredDynamicRange = .high
        } else if #available(iOS 17.0, *) {
            videoLayer.wantsExtendedDynamicRangeContent = true
        }
        layer.addSublayer(videoLayer)
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))
        let pencil = UIPencilInteraction()
        pencil.delegate = self
        addInteraction(pencil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layoutSubviews() {
        super.layoutSubviews()
        videoLayer.frame = bounds
        onResize?(bounds.size)
    }

    func display(_ image: CVPixelBuffer) -> Bool {
        guard videoLayer.isReadyForMoreMediaData else { return false }
        var description: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault,
                                                           imageBuffer: image,
                                                           formatDescriptionOut: &description) == noErr,
              let description else { return false }
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: .invalid,
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault,
                                                       imageBuffer: image,
                                                       formatDescription: description,
                                                       sampleTiming: &timing,
                                                       sampleBufferOut: &sample) == noErr,
              let sample else { return false }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        videoLayer.enqueue(sample)
        pictureSize = CMVideoFormatDescriptionGetPresentationDimensions(description, usePixelAspectRatio: true,
                                                                        useCleanAperture: true)
        return true
    }

    func resetVideo() {
        videoLayer.flushAndRemoveImage()
        pictureSize = .zero
    }

    /// Whether a touch is on the Mac's screen rather than in a black bar. Sizes are rounded for
    /// the video, so the picture can end just short of the edge.
    private func isOnPicture(_ location: CGPoint) -> Bool {
        picture.insetBy(dx: -4, dy: -4).contains(location)
    }

    /// The place on the Mac's screen, from 0 to 1. A finger that slides off it stays at its edge.
    private func place(_ location: CGPoint) -> CGPoint {
        let picture = picture
        return CGPoint(x: max(0, min(1, (location.x - picture.minX) / max(1, picture.width))),
                       y: max(0, min(1, (location.y - picture.minY) / max(1, picture.height))))
    }

    private func penSample(at location: CGPoint, pressure: Double, altitude: CGFloat, azimuth: CGFloat,
                           roll: CGFloat?, touching: Bool, inRange: Bool) -> PenSample {
        let place = place(location)
        return PenSample(x: place.x, y: place.y,
                         pressure: pressure, altitude: Double(altitude) * 180 / .pi,
                         azimuth: Double(azimuth) * 180 / .pi, touching: touching, inRange: inRange,
                         roll: roll.map { Double($0) * 180 / .pi })
    }

    /// Sends the Pencil's samples since the last event, so fast strokes keep their shape.
    private func pen(_ touches: Set<UITouch>, with event: UIEvent?, ended: Bool) {
        guard let touch = touches.first(where: { $0.type == .pencil }),
              penTouching || isOnPicture(touch.preciseLocation(in: self)) else { return }
        penTouching = !ended
        let moves = ended ? [touch] : (event?.coalescedTouches(for: touch) ?? [touch])
        let samples = moves.map { move in
            penSample(at: move.preciseLocation(in: self),
                      pressure: move.maximumPossibleForce > 0 ? min(1, Double(move.force / move.maximumPossibleForce)) : 1,
                      altitude: move.altitudeAngle, azimuth: move.azimuthAngle(in: self),
                      roll: { if #available(iOS 17.5, *) { move.rollAngle } else { nil } }(),
                      touching: !ended, inRange: !ended)
        }
        onPen?(samples)
    }

    /// A Pencil above the screen, on iPads that sense it; a pointer hovers at no height.
    @objc private func hovered(_ recognizer: UIHoverGestureRecognizer) {
        guard #available(iOS 16.4, *) else { return }
        // Touching ends the hover; the touch itself carries the Pencil until it lifts.
        guard !penTouching else { penHovering = false; return }
        let inRange = (recognizer.state == .began || recognizer.state == .changed) && recognizer.zOffset > 0
            && isOnPicture(recognizer.location(in: self))
        guard inRange || penHovering else { return }
        penHovering = inRange
        onPen?([penSample(at: recognizer.location(in: self), pressure: 0,
                          altitude: recognizer.altitudeAngle, azimuth: recognizer.azimuthAngle(in: self),
                          roll: { if #available(iOS 17.5, *) { recognizer.rollAngle } else { nil } }(),
                          touching: false, inRange: inRange)])
    }

    private func update(_ touches: Set<UITouch>, ended: Bool) {
        let touches = touches.filter { $0.type != .pencil }
        guard !touches.isEmpty else { return }
        for touch in touches {
            let key = ObjectIdentifier(touch)
            if ended { fingers.removeValue(forKey: key); continue }
            // One that began in a black bar counts from where it reaches the Mac's screen.
            guard fingers[key] != nil || isOnPicture(touch.location(in: self)) else { continue }
            let id = fingers[key]?.0 ?? (0..<10).first(where: { n in !fingers.values.contains(where: { $0.0 == n }) })
            guard let id else { continue }
            fingers[key] = (id, touch.location(in: self))
        }
        let points = fingers.values.map { id, location in
            let place = place(location)
            return TouchPoint(id: id, x: place.x, y: place.y, down: true)
        }
        onTouches?(points)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        pen(touches, with: event, ended: false); update(touches, ended: false)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        pen(touches, with: event, ended: false); update(touches, ended: false)
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        pen(touches, with: event, ended: true); update(touches, ended: true)
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        pen(touches, with: event, ended: true); update(touches, ended: true)
    }
}

// A double tap goes to the Mac, which hands it to apps as a change of mode, as Sidecar does;
// what it changes is up to each Mac app, not the iPad's double-tap setting.
extension TouchCanvas: UIPencilInteractionDelegate {
    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        onPenDoubleTap?()
    }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        onPenDoubleTap?()
    }
}

/// The iPad side of numeric-comparison pairing. The iPad commits to its nonce first, shows
/// the code, and hands over this Mac's key, encrypted, only after the person allows it here.
private final class PairingServer {
    var onPrompt: ((String, String) -> Void)?
    var onFinish: ((Bool) -> Void)?

    private let link: NetworkLink
    private let store: PairingStore
    private let iPadName: String
    private let privateKey = Curve25519.KeyAgreement.PrivateKey()
    private let iPadNonce = PairingCrypto.nonce()
    private var request: PairStart?
    private var macNonce: Data?
    private var finished = false
    private let queue = DispatchQueue(label: "WiredPad.pairing")

    init(link: NetworkLink, store: PairingStore, iPadName: String) {
        self.link = link
        self.store = store
        self.iPadName = iPadName
    }

    func start() {
        link.inbox.setHandler { [weak self] type, data in self?.queue.async { self?.receive(type, data) } }
        link.onClose = { [weak self] in self?.queue.async { self?.finish(false) } }
        link.start()
        queue.asyncAfter(deadline: .now() + 120) { [weak self] in self?.finish(false) }
    }

    func answer(_ allow: Bool) {
        queue.async { [weak self] in
            guard let self, !self.finished else { return }
            guard allow, let start = self.request, let macNonce = self.macNonce,
                  let macKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: start.publicKey),
                  let shared = try? self.privateKey.sharedSecretFromKeyAgreement(with: macKey) else {
                return self.finish(false)
            }
            let key = self.store.key(for: start.macID) ?? PairingStore.newKey()
            let sealingKey = PairingCrypto.sealingKey(shared: shared, macNonce: macNonce, iPadNonce: self.iPadNonce)
            guard let sealed = try? AES.GCM.seal(key, using: sealingKey).combined,
                  let data = try? JSONEncoder().encode(PairSealedKey(sealed: sealed)) else { return self.finish(false) }
            self.link.send(Wire.packet(.pairSealedKey, data))
            self.store.save(peerID: start.macID, name: start.macName, key: key)
            self.finish(true)
        }
    }

    private func receive(_ type: UInt8, _ data: Data) {
        let decoder = JSONDecoder()
        switch type {
        case WireType.pairStart.rawValue where request == nil:
            guard let message = try? decoder.decode(PairStart.self, from: data), message.publicKey.count == 32 else {
                return finish(false)
            }
            request = message
            let publicKey = privateKey.publicKey.rawRepresentation
            let commit = PairCommit(iPadID: PairingStore.deviceID, iPadName: iPadName, publicKey: publicKey,
                                    commitment: PairingCrypto.commitment(iPadKey: publicKey, macKey: message.publicKey,
                                                                         iPadNonce: iPadNonce))
            send(.pairCommit, commit)
        case WireType.pairNonce.rawValue where request != nil && macNonce == nil:
            guard let start = request, let message = try? decoder.decode(PairNonce.self, from: data),
                  message.nonce.count == 32 else { return finish(false) }
            macNonce = message.nonce
            send(.pairReveal, PairNonce(nonce: iPadNonce))
            let code = PairingCrypto.code(macKey: start.publicKey, iPadKey: privateKey.publicKey.rawRepresentation,
                                          macNonce: message.nonce, iPadNonce: iPadNonce)
            let name = start.macName
            DispatchQueue.main.async { [weak self] in self?.onPrompt?(name, code) }
        default:
            finish(false)
        }
    }

    private func send<T: Encodable>(_ type: WireType, _ value: T) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        link.send(Wire.packet(type, data))
    }

    private func finish(_ paired: Bool) {
        guard !finished else { return }
        finished = true
        link.onClose = nil
        if paired {
            queue.asyncAfter(deadline: .now() + 1) { [link] in link.close() }
        } else {
            link.close()
        }
        DispatchQueue.main.async { [weak self] in self?.onFinish?(paired) }
    }
}
