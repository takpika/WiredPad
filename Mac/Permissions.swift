import AppKit
import CoreBluetooth
import CoreGraphics
import dnssd
import Network
import ServiceManagement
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

    private var networkProbe: NWBrowser?
    private var bluetoothProbe: CBCentralManager?
    private var activeObserver: NSObjectProtocol?

    override init() {
        super.init()
        refresh()
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        let screen = CGPreflightScreenCaptureAccess()
        screenRecording = screen ? .granted : askedScreenRecording ? .denied : .notAsked
        if screen { screenRecordingNeedsRelaunch = false }

        switch CBManager.authorization {
        case .allowedAlways: bluetooth = .granted
        case .denied, .restricted: bluetooth = .denied
        default: bluetooth = bluetoothProbe == nil ? .notAsked : .waiting
        }

        switch SMAppService.mainApp.status {
        case .enabled: openAtLogin = .granted
        case .requiresApproval: openAtLogin = .waiting
        default: openAtLogin = .notAsked
        }

        // macOS has no call that reads the local network permission, so a browse for WiredPad's
        // own service tells: it waits with a policy error while the permission is not there. It
        // starts only once the question is expected, since the first browse is what asks it.
        if askedLocalNetwork || Self.setupDone { watchLocalNetwork() }
    }

    // MARK: Asking

    func requestScreenRecording() {
        if askedScreenRecording {
            openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
            screenRecordingNeedsRelaunch = true
        } else {
            askedScreenRecording = true
            // Shows macOS's question the first time; afterwards it only returns.
            _ = CGRequestScreenCaptureAccess()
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
        // Making a central manager is what asks; the app's own watcher then finds it allowed.
        bluetoothProbe = CBCentralManager(delegate: self, queue: .main)
        refresh()
    }

    func setOpenAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            linkLog.error("open at login: \(error.localizedDescription, privacy: .public)")
        }
        refresh()
        if openAtLogin == .waiting { SMAppService.openSystemSettingsLoginItems() }
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    /// Driver extensions are allowed under General › Login Items & Extensions.
    func openDriverSettings() {
        openSystemSettings("x-apple.systempreferences:com.apple.LoginItems-Settings.extension")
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
        LabeledContent {
            if !granted { action() }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle()
                    .fill(granted ? Color.green : required ? Color.orange : Color.secondary.opacity(0.5))
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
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
        Section {
            if driver.state != .notBundled {
                PermissionRow(title: "permission.driver", detail: driverDetail, granted: driver.state == .on,
                              required: true) {
                    switch driver.state {
                    case .awaitingApproval:
                        Button("permission.open") { permissions.openDriverSettings() }
                    case .outdated:
                        Button("permission.update") { driver.activate() }
                    case .rebootNeeded:
                        EmptyView()
                    default:
                        Button("permission.allow") { driver.activate() }
                    }
                }
            }
            PermissionRow(title: "permission.screen", detail: screenDetail,
                          granted: permissions.screenRecording == .granted, required: true) {
                if permissions.screenRecordingNeedsRelaunch && permissions.screenRecording != .notAsked {
                    Button("permission.open") { permissions.requestScreenRecording() }
                    Button("permission.relaunch") { permissions.relaunch() }
                } else {
                    Button(permissions.screenRecording == .denied ? "permission.open" : "permission.allow") {
                        permissions.requestScreenRecording()
                    }
                }
            }
        } header: {
            Text("permission.section.required")
        }

        middle()

        Section {
            PermissionRow(title: "permission.network",
                          detail: detail(permissions.localNetwork, L10n.tr("permission.network.note", deviceNoun)),
                          granted: permissions.localNetwork == .granted) {
                if permissions.localNetwork != .waiting {
                    Button(permissions.localNetwork == .denied ? "permission.open" : "permission.allow") {
                        permissions.requestLocalNetwork()
                    }
                }
            }
            PermissionRow(title: "permission.bluetooth",
                          detail: detail(permissions.bluetooth, L10n.tr("permission.bluetooth.note", deviceNoun)),
                          granted: permissions.bluetooth == .granted) {
                if permissions.bluetooth != .waiting {
                    Button(permissions.bluetooth == .denied ? "permission.open" : "permission.allow") {
                        permissions.requestBluetooth()
                    }
                }
            }
        } header: {
            Text("permission.section.wifi")
        } footer: {
            Text(L10n.tr("permission.section.wifi.note", deviceNoun))
                .font(.caption).foregroundStyle(.secondary)
        }

        SoundDriverSection(driver: .shared, deviceNoun: deviceNoun)

        Section {
            Toggle(isOn: Binding(get: { permissions.openAtLogin != .notAsked },
                                 set: { permissions.setOpenAtLogin($0) })) {
                Text("permission.login")
                Text(permissions.openAtLogin == .waiting ? L10n.tr("permission.login.waiting")
                     : L10n.tr("permission.login.note"))
            }
            if permissions.openAtLogin == .waiting {
                Button("permission.open") { permissions.openLoginItemsSettings() }
            }
        }
    }

    private var driverDetail: String {
        switch driver.state {
        case .on: return L10n.tr("permission.driver.on")
        case .awaitingApproval: return L10n.tr("permission.driver.approval")
        case .outdated: return L10n.tr("permission.driver.outdated")
        case .rebootNeeded: return L10n.tr("permission.driver.reboot")
        default: return L10n.tr("permission.driver.note", deviceNoun)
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
    let deviceNoun: String

    var body: some View {
        if driver.state != .notBundled {
            Section {
                PermissionRow(title: "sound.driver", detail: detail, granted: driver.state == .on) {
                    Button(driver.state == .outdated ? "permission.update" : "sound.driver.install") { driver.install() }
                        .disabled(driver.working)
                }
                if driver.state == .on {
                    Button("sound.driver.remove") { driver.remove() }
                        .disabled(driver.working)
                }
            } header: {
                Text("sound.section")
            } footer: {
                if let error = driver.error {
                    Text(error).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
    }

    private var detail: String {
        switch driver.state {
        case .on: return L10n.tr("sound.driver.on", deviceNoun)
        case .outdated: return L10n.tr("permission.driver.outdated")
        default: return L10n.tr("sound.driver.note", deviceNoun)
        }
    }
}

/// Keeps the permissions current while a view showing them is on screen: System Settings
/// changes them without telling the app.
struct RefreshingPermissions: ViewModifier {
    let permissions: Permissions
    let driver: DriverExtensionController

    func body(content: Content) -> some View {
        content.task {
            while !Task.isCancelled {
                permissions.refresh()
                driver.refresh()
                AudioDriverInstaller.shared.refresh()
                try? await Task.sleep(for: .seconds(2))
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
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    HStack(spacing: 14) {
                        Image(nsImage: NSApp.applicationIconImage)
                            .resizable()
                            .frame(width: 48, height: 48)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("setup.title").font(.headline)
                            Text(L10n.tr("setup.detail", model.deviceNoun)).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 6)
                }

                PermissionSections(permissions: permissions, driver: driver, deviceNoun: model.deviceNoun) {
                    Section {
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
            .formStyle(.grouped)

            Divider()
            HStack {
                Spacer()
                Button(allRequired ? "setup.done" : "setup.later") { finish() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 720, height: 560)
        .modifier(RefreshingPermissions(permissions: permissions, driver: driver))
        .onDisappear { finishWithoutClosing() }
    }

    private var allRequired: Bool {
        (driver.state == .on || driver.state == .notBundled) && permissions.screenRecording == .granted
            && model.running
    }

    private var connectDetail: String {
        if model.running { return L10n.tr("setup.connect.on") }
        if model.connecting { return L10n.tr("setup.connect.waiting", model.deviceNoun) }
        return L10n.tr("setup.connect.note", model.deviceNoun, model.deviceNoun)
    }

    private func finish() {
        finishWithoutClosing()
        dismissWindow(id: SetupView.windowID)
    }

    /// Closing the window by any way counts as done: the setup does not come back on its own,
    /// and the app starts connecting as it normally would.
    private func finishWithoutClosing() {
        guard !Permissions.setupDone else { return }
        Permissions.setupDone = true
        permissions.refresh()
        if !model.running && !model.connecting { model.start() }
    }

    static let windowID = "setup"
}
