import Foundation
import SystemExtensions

final class DriverExtensionController: NSObject, ObservableObject, OSSystemExtensionRequestDelegate {
    static var identifier: String {
        // The build writes the driver's ID into Info.plist; by default it is the app's ID plus ".driver".
        if let id = Bundle.main.object(forInfoDictionaryKey: "WiredPadDriverBundleIdentifier") as? String, !id.isEmpty {
            return id
        }
        return (Bundle.main.bundleIdentifier ?? "com.example.wiredpad.macos") + ".driver"
    }

    /// Where the driver stands with macOS, as last asked.
    enum State: Equatable {
        case unknown
        /// This build has no driver in its bundle.
        case notBundled
        case off
        /// Activated, waiting for the user to allow it in System Settings.
        case awaitingApproval
        case on
        /// On, but an older version than the one in this app.
        case outdated
        case rebootNeeded
    }

    @Published private(set) var state = State.unknown
    /// Why macOS did not take the driver the last time.
    @Published private(set) var failure: String?
    /// Runs once a new driver is active, with its version, for the app to change over to it.
    var onActivated: ((String) -> Void)?
    private var hasChangedOver = false
    private var hasUpdated = false
    /// When macOS said that the driver is on.
    private var activated: TimeInterval?
    /// The request that asks for the driver's state, while it runs. Its answers are not those of
    /// an activation.
    private var propertiesRequest: OSSystemExtensionRequest?

    private var bundledURL: URL {
        Bundle.main.bundleURL
            .appendingPathComponent("Contents/Library/SystemExtensions", isDirectory: true)
            .appendingPathComponent("\(Self.identifier).dext", isDirectory: true)
    }

    private var isBundled: Bool { FileManager.default.fileExists(atPath: bundledURL.path) }

    private var bundledVersion: String? {
        Bundle(url: bundledURL)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }

    /// Asks macOS for the driver's state. Answers come on the main queue.
    func refresh() {
        guard isBundled else {
            state = .notBundled
            return
        }
        guard #available(macOS 12, *) else { return lookForDriver() }
        guard propertiesRequest == nil else { return }
        let request = OSSystemExtensionRequest.propertiesRequest(forExtensionWithIdentifier: Self.identifier,
                                                                 queue: .main)
        request.delegate = self
        propertiesRequest = request
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    /// Before macOS 12 nothing tells the driver's state, only whether one is at work.
    private func lookForDriver() {
        if let atWork = VirtualHIDDevice.driverVersion {
            // One that was replaced and is still there stays until the Mac starts again.
            state = atWork == bundledVersion ? .on : hasChangedOver ? .rebootNeeded : .outdated
            if state == .outdated { update() }
        } else if let activated {
            // On macOS 10.15 one that took over from another may only run from the next start on.
            state = ProcessInfo.processInfo.systemUptime - activated < 10 ? .on : .rebootNeeded
        } else if state != .awaitingApproval, state != .rebootNeeded {
            state = .off
        }
    }

    func activate() {
        guard isBundled else {
            state = .notBundled
            return
        }
        failure = nil
        let request = OSSystemExtensionRequest.activationRequest(
            forExtensionWithIdentifier: Self.identifier,
            queue: .main
        )
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    @available(macOS 12, *)
    func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        guard request === propertiesRequest else { return }
        propertiesRequest = nil
        let present = properties.filter { !$0.isUninstalling }
        if let enabled = present.first(where: \.isEnabled) {
            state = bundledVersion.map { $0 == enabled.bundleVersion } ?? true ? .on : .outdated
            // The app may have quit before it could change over.
            if state == .on, let atWork = VirtualHIDDevice.driverVersion, atWork != bundledVersion { changeOver() }
            if state == .outdated { update() }
        } else if present.contains(where: \.isAwaitingUserApproval) {
            state = .awaitingApproval
        } else {
            state = .off
        }
    }

    /// A driver that was allowed once may be replaced without asking the user again. Nothing on the iPad
    /// works the Mac before that, so it is not left to the user. The button remains for when it fails.
    private func update() {
        guard !hasUpdated else { return }
        hasUpdated = true
        activate()
    }

    private func changeOver() {
        guard !hasChangedOver, let bundledVersion else { return }
        hasChangedOver = true
        onActivated?(bundledVersion)
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        state = .awaitingApproval
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        if request === propertiesRequest {
            propertiesRequest = nil
            return
        }
        switch result {
        case .completed:
            state = .on
            activated = ProcessInfo.processInfo.systemUptime
            hasChangedOver = false
            changeOver()
        case .willCompleteAfterReboot:
            state = .rebootNeeded
        @unknown default:
            refresh()
        }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        if request === propertiesRequest {
            propertiesRequest = nil
            return
        }
        // The part of macOS 10.15 that takes a newer driver in ends while doing so, and only an unknown error
        // is heard of it. The driver before stays at work, and the newer one takes over as the Mac starts.
        if #unavailable(macOS 11), (error as? OSSystemExtensionError)?.code == .unknown, state == .outdated {
            hasChangedOver = true
            return refresh()
        }
        // Also said of an app that macOS runs from a copy elsewhere, as one opened in its disk image.
        failure = (error as? OSSystemExtensionError)?.code == .unsupportedParentBundleLocation
            ? L10n.tr("driver.error.location")
            : L10n.tr("driver.error.activation", error.localizedDescription)
        if state == .awaitingApproval { state = .off }
        refresh()
    }

    func request(_ request: OSSystemExtensionRequest,
                 actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        .replace
    }
}
