import CoreAudio
import Foundation
import Security

/// The driver that shows the iPad as a sound output with a volume. See AudioDriver/WiredPadAudio.c.
enum AudioDriver {
    /// The driver in Core Audio, or unknown when it is not installed.
    static var object: AudioObjectID {
        guard let identifier = bundled?.bundleIdentifier else { return AudioObjectID(kAudioObjectUnknown) }
        return translate(identifier, kAudioHardwarePropertyTranslateBundleIDToPlugIn)
    }

    /// Shows the device with this "uid" and "name", or none for an empty dictionary. With "input"
    /// WiredPad can record from the device what is played to it.
    static func show(_ device: [String: Any], on driver: AudioObjectID) -> OSStatus {
        var address = AudioObjectPropertyAddress(mSelector: 0x7770_6476 /* wpdv */, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value = device as CFPropertyList
        return withUnsafeMutablePointer(to: &value) {
            AudioObjectSetPropertyData(driver, &address, 0, nil, UInt32(MemoryLayout<CFPropertyList>.size), $0)
        }
    }

    /// The object Core Audio has for an identifier, or unknown.
    static func translate(_ identifier: String, _ selector: AudioObjectPropertySelector) -> AudioObjectID {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var identifier = identifier as CFString
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let result = withUnsafeMutablePointer(to: &identifier) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), $0, &size, &object)
        }
        return result == noErr ? object : AudioObjectID(kAudioObjectUnknown)
    }

    fileprivate static let bundled = Bundle.main.url(forResource: "WiredPadAudio", withExtension: "driver")
        .flatMap(Bundle.init(url:))
}

/// Puts the audio driver where Core Audio looks for it, and takes it out again. Both need an
/// administrator, and both start Core Audio again, which interrupts the Mac's sound for a moment.
final class AudioDriverInstaller: ObservableObject {
    static let shared = AudioDriverInstaller()

    enum State {
        /// This build has no driver in its bundle.
        case notBundled
        case off, on
        /// Installed, but an older version than the one in this app.
        case outdated
    }

    @Published private(set) var state = State.notBundled
    @Published private(set) var working = false
    @Published private(set) var error: String?

    private static let installed = URL(fileURLWithPath: "/Library/Audio/Plug-Ins/HAL/WiredPadAudio.driver")

    private init() { refresh() }

    func refresh() {
        let now = Self.currentState
        if now != state { state = now }
    }

    private static var currentState: State {
        guard let bundled = AudioDriver.bundled else { return .notBundled }
        // Read each time: a Bundle would remember what was there before.
        let info = NSDictionary(contentsOf: installed.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == bundled.bundleIdentifier else { return .off }
        let version = info?["CFBundleVersion"] as? String
        return version == bundled.object(forInfoDictionaryKey: "CFBundleVersion") as? String ? .on : .outdated
    }

    func install() {
        guard let bundled = AudioDriver.bundled, let identifier = bundled.bundleIdentifier else { return }
        run(Self.installScript, [bundled.bundlePath, Self.requirement(identifier)], prompt: L10n.tr("sound.driver.prompt"))
    }

    func remove() {
        run(Self.removeScript, [], prompt: L10n.tr("sound.driver.prompt.remove"))
    }

    // Core Audio looks for drivers as it starts. macOS 10.15's takes no notice of a plain kill.
    private static let restartCoreAudio = """
        audio=$(pgrep -x -u _coreaudiod coreaudiod)
        kill $audio
        for i in 1 2 3 4 5; do kill -0 $audio 2>/dev/null || break; sleep 0.2; done
        kill -9 $audio 2>/dev/null || true
        """

    // Root copies the driver to a folder of its own first and checks the signature there, so no
    // program of the user's can swap it in between.
    // killall would look at the real user, who is not root here.
    private static let installScript = """
        set -e
        folder=/Library/Audio/Plug-Ins/HAL
        mkdir -p "$folder"
        work=$(mktemp -d "$folder/.WiredPad.XXXXXX")
        trap 'rm -rf "$work"' EXIT
        ditto --noqtn "$1" "$work/WiredPadAudio.driver"
        chown -R root:wheel "$work"
        chmod -R go-w "$work/WiredPadAudio.driver"
        codesign --verify --strict -R="$2" "$work/WiredPadAudio.driver"
        rm -rf "$folder/WiredPadAudio.driver"
        mv "$work/WiredPadAudio.driver" "$folder/WiredPadAudio.driver"
        \(restartCoreAudio)
        echo done
        """

    private static let removeScript = """
        set -e
        rm -rf /Library/Audio/Plug-Ins/HAL/WiredPadAudio.driver
        \(restartCoreAudio)
        echo done
        """

    /// The driver has to be signed by whoever signed this app. An app nobody signed installs none.
    private static func requirement(_ identifier: String) -> String {
        var code: SecCode?, onDisk: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &onDisk) == errSecSuccess, let onDisk,
              SecCodeCopySigningInformation(onDisk, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let team = (info as? [CFString: Any])?[kSecCodeInfoTeamIdentifier] as? String
        else { return "never" }
        return "identifier \"\(identifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
    }

    private func run(_ script: String, _ arguments: [String], prompt: String) {
        guard !working else { return }
        working = true
        error = nil
        DispatchQueue.global(qos: .userInitiated).async {
            var status = OSStatus(0)
            // Without -p the shell gives root up again. Its messages come with the output.
            let output = WiredPadRunAsAdministrator("/bin/bash", ["-p", "-c", "exec 2>&1\n" + script, "WiredPad"] + arguments,
                                                    prompt, &status)
            let message: String? = if let output {
                output.hasSuffix("done\n") ? nil : output.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                status == errAuthorizationCanceled ? nil : SecCopyErrorMessageString(status, nil) as String? ?? "\(status)"
            }
            if let message { linkLog.error("audio driver: \(message, privacy: .public)") }
            DispatchQueue.main.async {
                self.working = false
                self.error = message
                self.refresh()
            }
        }
    }
}
