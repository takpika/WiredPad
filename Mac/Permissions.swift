import AppKit
import AVFoundation
import CoreBluetooth
import CoreGraphics
import dnssd
import Network
import SwiftUI

/// What WiredPad needs from macOS besides the driver, each with its state and the way to grant
/// it. The settings' Permissions pane and the first-run setup show these. macOS changes them in
/// System Settings, so they are looked at again whenever the app comes back to the front, and
/// every few seconds while either is open.
final class Permissions: NSObject, ObservableObject, CBCentralManagerDelegate {
    enum State: Equatable {
        case granted
        /// Never asked.
        case notAsked
        /// Asked and turned down, or turned off in System Settings.
        case denied
        /// Asked, waiting for the user or System Settings.
        case waiting
    }

    @Published private(set) var screenRecording = State.notAsked
    @Published private(set) var localNetwork = State.notAsked
    @Published private(set) var bluetooth = State.notAsked
    /// For the sound on macOS 12 only.
    @Published private(set) var microphone = State.notAsked
    @Published private(set) var openAtLogin = State.notAsked
    /// Screen Recording was granted in System Settings while the app ran: macOS applies it from
    /// the next launch.
    @Published private(set) var screenRecordingNeedsRelaunch = false

    /// Set once the first-run setup is closed. Until then the app does not connect on its own, so
    /// that macOS's questions come one at a time, after the setup explains them.
    static var setupDone: Bool {
        get { UserDefaults.standard.bool(forKey: "WiredPad.setupDone") }
        set { UserDefaults.standard.set(newValue, forKey: "WiredPad.setupDone") }
    }

    private var askedScreenRecording: Bool {
        get { UserDefaults.standard.bool(forKey: "WiredPad.askedScreenRecording") }
        set { UserDefaults.standard.set(newValue, forKey: "WiredPad.askedScreenRecording") }
    }

    private var askedLocalNetwork: Bool {
        get { UserDefaults.standard.bool(forKey: "WiredPad.askedLocalNetwork") }
        set { UserDefaults.standard.set(newValue, forKey: "WiredPad.askedLocalNetwork") }
    }

    /// Before macOS 15 every app may use the local network.
    static let asksForLocalNetwork: Bool = if #available(macOS 15, *) { true } else { false }

    private var networkProbe: NWBrowser?
    private var bluetoothProbe: CBCentralManager?
    private var activeObserver: NSObjectProtocol?
    /// Runs when Bluetooth is allowed while the app runs.
    var onBluetoothAllowed: (() -> Void)?

    override init() {
        super.init()
        refresh()
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        let screen = ScreenRecording.allowed
        screenRecording = screen ? .granted : askedScreenRecording ? .denied : .notAsked
        if screen { screenRecordingNeedsRelaunch = false }

        switch CBManager.authorization {
        case .allowedAlways:
            if bluetooth != .granted { onBluetoothAllowed?() }
            bluetooth = .granted
        case .denied, .restricted: bluetooth = .denied
        default: bluetooth = bluetoothProbe == nil ? .notAsked : .waiting
        }

        if RemoteSpeaker.needsMicrophone {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: microphone = .granted
            case .denied, .restricted: microphone = .denied
            default: microphone = .notAsked
            }
        }

        switch LoginItem.state {
        case .on: openAtLogin = .granted
        case .awaitingApproval: openAtLogin = .waiting
        case .off: openAtLogin = .notAsked
        }

        // macOS has no call that reads the local network permission, so a browse for WiredPad's
        // own service tells: it waits with a policy error while the permission is not there. It
        // starts only once the question is expected, since the first browse is what asks it.
        if askedLocalNetwork || Self.setupDone || !Self.asksForLocalNetwork { watchLocalNetwork() }
    }

    // MARK: Asking

    func requestScreenRecording() {
        if askedScreenRecording {
            openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
            screenRecordingNeedsRelaunch = true
        } else {
            askedScreenRecording = true
            // Shows macOS's question the first time; afterwards it only returns.
            ScreenRecording.ask()
            screenRecordingNeedsRelaunch = true
        }
        refresh()
    }

    func requestLocalNetwork() {
        if localNetwork == .denied {
            openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")
            return
        }
        askedLocalNetwork = true
        localNetwork = .waiting
        watchLocalNetwork()
    }

    func requestBluetooth() {
        if bluetooth == .denied {
            openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")
            return
        }
        guard bluetoothProbe == nil else { return }
        // Making a central manager is what asks.
        bluetoothProbe = CBCentralManager(delegate: self, queue: .main)
        refresh()
    }

    func requestMicrophone() {
        if microphone == .denied {
            openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
            return
        }
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
            DispatchQueue.main.async { self?.refresh() }
        }
    }

    func setOpenAtLogin(_ on: Bool) {
        do {
            try LoginItem.set(on)
        } catch {
            linkLog.error("open at login: \(error.localizedDescription, privacy: .public)")
        }
        refresh()
        if openAtLogin == .waiting { LoginItem.openSettings() }
    }

    func openLoginItemsSettings() {
        LoginItem.openSettings()
    }

    /// Where drivers are allowed: Login Items & Extensions, and in Privacy & Security before macOS 15.
    func openDriverSettings() {
        if #available(macOS 15, *) {
            openSystemSettings("x-apple.systempreferences:com.apple.LoginItems-Settings.extension")
        } else if #available(macOS 13, *) {
            openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Security")
        } else {
            openSystemSettings("x-apple.systempreferences:com.apple.preference.security?General")
        }
    }

    /// Starts this app again, for Screen Recording granted while it ran to take effect.
    func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        refresh()
    }

    private func watchLocalNetwork() {
        guard networkProbe == nil else { return }
        let browser = NWBrowser(for: .bonjour(type: Wire.sessionService, domain: nil), using: NWParameters())
        browser.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.localNetwork = .granted
            case .waiting(let error), .failed(let error):
                if case .dns(let code) = error, code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) {
                    // Before the user answers macOS's question, the browse waits the same way.
                    self.localNetwork = self.localNetwork == .waiting ? .waiting : .denied
                }
            default:
                break
            }
        }
        browser.start(queue: .main)
        networkProbe = browser
    }

    private func openSystemSettings(_ address: String) {
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }
}

/// Screen Recording's own calls came with macOS 11, though the headers say 10.15, so they are
/// looked up as the app runs.
private enum ScreenRecording {
    private typealias Call = @convention(c) () -> Bool

    private static func call(_ name: String) -> Call? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: Call.self) }
    }

    static var allowed: Bool {
        if let call = call("CGPreflightScreenCaptureAccess") { return call() }
        // macOS 10.15 tells the titles of other apps' windows only to those who may see them. The
        // Dock's are told to everyone.
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[CFString: Any]] ?? []
        return windows.contains { window in
            guard window[kCGWindowName] != nil, let owner = window[kCGWindowOwnerPID] as? pid_t,
                  owner != ProcessInfo.processInfo.processIdentifier,
                  let app = NSRunningApplication(processIdentifier: owner) else { return false }
            return app.bundleIdentifier != "com.apple.dock"
        }
    }

    /// Shows macOS's question the first time.
    static func ask() {
        if let call = call("CGRequestScreenCaptureAccess") {
            _ = call()
        } else {
            // Trying to capture the screen is what asks.
            _ = CGDisplayStream(dispatchQueueDisplay: CGMainDisplayID(), outputWidth: 1, outputHeight: 1,
                                pixelFormat: Int32(kCVPixelFormatType_32BGRA), properties: nil,
                                queue: .main) { _, _, _, _ in }
        }
    }
}

// MARK: - Views

/// A permission's row: its name and state on the left, the way to grant it on the right. A green
/// dot when granted; orange when something needed is missing; gray for what is optional.
struct PermissionRow<Action: View>: View {
    let title: LocalizedStringKey
    let detail: String
    let granted: Bool
    var required = false
    @ViewBuilder let action: () -> Action

    var body: some View {
        LabeledRow {
            if !granted { action() }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle()
                    .fill(granted ? Color.green : required ? Color.orange : Color.secondary.opacity(0.5))
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(detail).font(.caption).secondaryColor()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Every permission, grouped as needed, for Wi‑Fi, and the rest. The setup adds the device's
/// connection between the groups.
struct PermissionSections<Middle: View>: View {
    @ObservedObject var permissions: Permissions
    @ObservedObject var driver: DriverExtensionController
    let deviceNoun: String
    @ViewBuilder var middle: () -> Middle

    var body: some View {
        FormSection {
            PermissionRow(title: "permission.driver", detail: driverDetail, granted: driver.state == .on,
                          required: true) {
                switch driver.state {
                case .awaitingApproval:
                    Button(L10n.tr("permission.open")) { permissions.openDriverSettings() }
                case .outdated:
                    Button("permission.update") { driver.activate() }
                case .rebootNeeded, .notBundled:
                    EmptyView()
                default:
                    Button("permission.allow") { driver.activate() }
                }
            }
            PermissionRow(title: "permission.screen", detail: screenDetail,
                          granted: permissions.screenRecording == .granted, required: true) {
                if permissions.screenRecordingNeedsRelaunch && permissions.screenRecording != .notAsked {
                    Button(L10n.tr("permission.open")) { permissions.requestScreenRecording() }
                    Button("permission.relaunch") { permissions.relaunch() }
                } else {
                    Button(permissions.screenRecording == .denied ? L10n.tr("permission.open") : L10n.tr("permission.allow")) {
                        permissions.requestScreenRecording()
                    }
                }
            }
        } header: {
            Text("permission.section.required")
        }

        middle()

        FormSection {
            if Permissions.asksForLocalNetwork {
                PermissionRow(title: "permission.network",
                              detail: detail(permissions.localNetwork, L10n.tr("permission.network.note", deviceNoun)),
                              granted: permissions.localNetwork == .granted) {
                    if permissions.localNetwork != .waiting {
                        Button(permissions.localNetwork == .denied ? L10n.tr("permission.open") : L10n.tr("permission.allow")) {
                            permissions.requestLocalNetwork()
                        }
                    }
                }
            }
            PermissionRow(title: "permission.bluetooth",
                          detail: detail(permissions.bluetooth, L10n.tr("permission.bluetooth.note", deviceNoun)),
                          granted: permissions.bluetooth == .granted) {
                if permissions.bluetooth != .waiting {
                    Button(permissions.bluetooth == .denied ? L10n.tr("permission.open") : L10n.tr("permission.allow")) {
                        permissions.requestBluetooth()
                    }
                }
            }
        } header: {
            Text("permission.section.wifi")
        } footer: {
            Text(L10n.tr("permission.section.wifi.note", deviceNoun))
                .font(.caption).secondaryColor()
        }

        SoundDriverSection(driver: .shared, permissions: permissions, deviceNoun: deviceNoun)

        FormSection {
            Toggle(isOn: Binding(get: { permissions.openAtLogin != .notAsked },
                                 set: { permissions.setOpenAtLogin($0) })) {
                Text("permission.login")
                Text(permissions.openAtLogin == .waiting ? L10n.tr("permission.login.waiting")
                     : L10n.tr("permission.login.note"))
                    .switchNote()
            }
            if permissions.openAtLogin == .waiting {
                Button(L10n.tr("permission.open")) { permissions.openLoginItemsSettings() }
            }
        }
    }

    private var driverDetail: String {
        switch driver.state {
        case .on: return L10n.tr("permission.driver.on")
        case .awaitingApproval:
            if #available(macOS 15, *) { return L10n.tr("permission.driver.approval") }
            return L10n.tr("permission.driver.approval.privacy")
        case .outdated: return driver.failure ?? L10n.tr("permission.driver.outdated")
        case .rebootNeeded: return L10n.tr("permission.driver.reboot")
        case .notBundled: return L10n.tr("driver.error.notbundled")
        case .off, .unknown:
            return driver.failure ?? L10n.tr(CoreTouchDevice.isUseful ? "permission.driver.note.touch" : "permission.driver.note", deviceNoun)
        }
    }

    private var screenDetail: String {
        switch permissions.screenRecording {
        case .granted: return L10n.tr("permission.screen.on")
        case .denied where permissions.screenRecordingNeedsRelaunch: return L10n.tr("permission.screen.relaunch")
        case .denied: return L10n.tr("permission.denied")
        default: return L10n.tr("permission.screen.note", deviceNoun)
        }
    }

    private func detail(_ state: Permissions.State, _ note: String) -> String {
        switch state {
        case .granted: return L10n.tr("permission.granted")
        case .denied: return L10n.tr("permission.denied")
        case .waiting: return L10n.tr("permission.waiting")
        case .notAsked: return note
        }
    }
}

extension PermissionSections where Middle == EmptyView {
    init(permissions: Permissions, driver: DriverExtensionController, deviceNoun: String) {
        self.init(permissions: permissions, driver: driver, deviceNoun: deviceNoun) { EmptyView() }
    }
}

/// The audio driver, which nothing else needs: the way to install it, and to remove it again.
private struct SoundDriverSection: View {
    @ObservedObject var driver: AudioDriverInstaller
    @ObservedObject var permissions: Permissions
    let deviceNoun: String

    var body: some View {
        if driver.state != .notBundled {
            FormSection {
                PermissionRow(title: "sound.driver", detail: detail, granted: driver.state == .on) {
                    Button(driver.state == .outdated ? "permission.update" : "sound.driver.install") { driver.install() }
                        .disabled(driver.working)
                }
                if RemoteSpeaker.needsMicrophone {
                    PermissionRow(title: "permission.microphone",
                                  detail: permissions.microphone == .granted ? L10n.tr("permission.granted")
                                      : permissions.microphone == .denied ? L10n.tr("permission.denied")
                                      : L10n.tr("permission.microphone.note", deviceNoun),
                                  granted: permissions.microphone == .granted) {
                        Button(permissions.microphone == .denied ? L10n.tr("permission.open") : L10n.tr("permission.allow")) {
                            permissions.requestMicrophone()
                        }
                    }
                }
                if driver.state == .on {
                    Button("sound.driver.remove") { driver.remove() }
                        .disabled(driver.working)
                }
            } header: {
                Text("sound.section")
            } footer: {
                if let error = driver.error {
                    Text(error).font(.caption).secondaryColor().selectable()
                }
            }
        }
    }

    private var detail: String {
        switch driver.state {
        case .on: return L10n.tr("sound.driver.on", deviceNoun)
        case .outdated: return L10n.tr("permission.driver.outdated")
        default:
            if #available(macOS 14.2, *) { return L10n.tr("sound.driver.note", deviceNoun) }
            return L10n.tr("sound.driver.note.needed", deviceNoun)
        }
    }
}

/// Keeps the permissions current while a view showing them is on screen: System Settings
/// changes them without telling the app.
struct RefreshingPermissions: ViewModifier {
    let permissions: Permissions
    let driver: DriverExtensionController

    func body(content: Content) -> some View {
        content.whileShown {
            while !Task.isCancelled {
                permissions.refresh()
                driver.refresh()
                AudioDriverInstaller.shared.refresh()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }
}

// MARK: - First-run setup

/// The window shown on first launch: what WiredPad needs, in the order to grant it, with the
/// device's connection after the permissions it needs.
struct SetupView: View {
    @ObservedObject var model: MacSession
    @ObservedObject var permissions: Permissions
    @ObservedObject var driver: DriverExtensionController
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            GroupedForm {
                FormSection {
                    HStack(spacing: 14) {
                        Image(nsImage: NSApp.applicationIconImage)
                            .resizable()
                            .frame(width: 48, height: 48)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("setup.title").font(.headline)
                            Text(L10n.tr("setup.detail", model.deviceNoun)).font(.callout).secondaryColor()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 6)
                }

                PermissionSections(permissions: permissions, driver: driver, deviceNoun: model.deviceNoun) {
                    FormSection {
                        PermissionRow(title: LocalizedStringKey(L10n.tr("setup.connect", model.deviceNoun)),
                                      detail: connectDetail, granted: model.running, required: true) {
                            if !model.connecting {
                                Button("setup.connect.start") { model.start() }
                            }
                        }
                    } header: {
                        Text(L10n.tr("setup.section.device", model.deviceNoun))
                    }
                }
            }

            Divider()
            HStack {
                Spacer()
                DefaultButton(title: L10n.tr(allRequired ? "setup.done" : "setup.later")) { finish() }
            }
            .padding(14)
        }
        .frame(width: 720, height: 560)
        .modifier(RefreshingPermissions(permissions: permissions, driver: driver))
        .onDisappear { finishWithoutClosing() }
    }

    private var allRequired: Bool {
        !missingRequiredPermission(driver: driver, permissions: permissions) && driver.state != .unknown && model.running
    }

    private var connectDetail: String {
        if model.running { return L10n.tr("setup.connect.on") }
        if model.connecting { return L10n.tr("setup.connect.waiting", model.deviceNoun) }
        return L10n.tr("setup.connect.note", model.deviceNoun, model.deviceNoun)
    }

    private func finish() {
        finishWithoutClosing()
        close()
    }

    /// Closing the window by any way counts as done: the setup does not come back on its own,
    /// and the app starts connecting as it normally would.
    private func finishWithoutClosing() {
        guard !Permissions.setupDone else { return }
        Permissions.setupDone = true
        permissions.refresh()
        if !model.running && !model.connecting { model.start() }
    }
}
