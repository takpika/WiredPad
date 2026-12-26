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
    @Published private(set) var status = L10n.tr("driver.status.inactive")
    /// Runs once a new driver is active, for touch devices made before it to be made again.
    var onActivated: (() -> Void)?
    /// The request that asks for the driver's state, while it runs. Its answers are not those of
    /// an activation.
    private var propertiesRequest: OSSystemExtensionRequest?

    private var bundledURL: URL {
        Bundle.main.bundleURL
            .appendingPathComponent("Contents/Library/SystemExtensions", isDirectory: true)
            .appendingPathComponent("\(Self.identifier).dext", isDirectory: true)
    }

    var isBundled: Bool { FileManager.default.fileExists(atPath: bundledURL.path) }

    private var bundledVersion: String? {
        Bundle(url: bundledURL)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }

    /// Asks macOS for the driver's state. Answers come on the main queue.
    func refresh() {
        guard isBundled else {
            state = .notBundled
            return
        }
        guard propertiesRequest == nil else { return }
        let request = OSSystemExtensionRequest.propertiesRequest(forExtensionWithIdentifier: Self.identifier,
                                                                 queue: .main)
        request.delegate = self
        propertiesRequest = request
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func activate() {
        guard isBundled else {
            state = .notBundled
            status = L10n.tr("driver.error.notbundled")
            return
        }
        status = L10n.tr("driver.status.requesting")
        let request = OSSystemExtensionRequest.activationRequest(
            forExtensionWithIdentifier: Self.identifier,
            queue: .main
        )
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        guard request === propertiesRequest else { return }
        propertiesRequest = nil
        let present = properties.filter { !$0.isUninstalling }
        if let enabled = present.first(where: \.isEnabled) {
            state = bundledVersion.map { $0 == enabled.bundleVersion } ?? true ? .on : .outdated
        } else if present.contains(where: \.isAwaitingUserApproval) {
            state = .awaitingApproval
        } else {
            state = .off
        }
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        state = .awaitingApproval
        status = L10n.tr("driver.status.approval")
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        if request === propertiesRequest {
            propertiesRequest = nil
            return
        }
        switch result {
        case .completed:
            state = .on
            status = L10n.tr("driver.status.active")
            onActivated?()
        case .willCompleteAfterReboot:
            state = .rebootNeeded
            status = L10n.tr("driver.status.reboot")
        @unknown default:
            status = L10n.tr("driver.status.result", result.rawValue)
        }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        if request === propertiesRequest {
            propertiesRequest = nil
            return
        }
        status = L10n.tr("driver.error.activation", error.localizedDescription)
        refresh()
    }

    func request(_ request: OSSystemExtensionRequest,
                 actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        .replace
    }
}
