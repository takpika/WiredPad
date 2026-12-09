import Foundation

enum WireType: UInt8 {
    case frame = 1 // Legacy JPEG frame; protocol 2 does not send it.
    case touches = 2
    case hello = 3
    case videoFormat = 4
    case videoFrame = 5
    case telemetry = 6
    case diagnostics = 7
    case volumeStep = 8
    case pairingRequest = 9
    case pairingKey = 10
    /// Mac to iPad, one byte: 1 while the Mac wants the iPad reachable over AWDL.
    case peerToPeer = 11
    /// iPad to Mac, a `DisplaySize`: the area the video fills changed, after a rotation or
    /// a window resize.
    case displaySize = 12
    /// Mac to iPad, one byte: 0 when screen capture stops, as it does while the Mac is
    /// locked, and 1 when it runs again.
    case capture = 13
    /// Mac to iPad: a normalized physical-screen brightness request.
    case brightnessSet = 14
    /// iPad to Mac: the current physical-screen brightness.
    case brightnessState = 15
    /// iPad to Mac, a `PenPacket`: Apple Pencil samples since the last one.
    case pen = 16
    /// iPad to Mac, no payload: the side of the Apple Pencil was double-tapped.
    case penDoubleTap = 17
    /// iPad to Mac, a `BatteryState`: the iPad's battery charge changed.
    case battery = 18
    /// iPad to Mac, an `AccessoryBatteries`: the batteries of accessories paired with the iPad,
    /// such as Apple Pencil, which the Mac can't see itself.
    case accessoryBatteries = 19

    // Link layer: every connection starts with a hello/welcome exchange, then carries
    // numbered session data so a session can move between USB and Wi-Fi without loss.
    case linkHello = 20
    case linkWelcome = 21
    case data = 22
    case ack = 23
    case heartbeat = 24
    /// Per-link round-trip check: the receiver echoes the payload back as `linkPong`.
    case linkPing = 25
    case linkPong = 26
    /// Filler the receiver ignores. It keeps a standby link's radio and TCP connection
    /// busy enough to take over without a stall.
    case padding = 27

    // Wireless pairing by numeric comparison.
    case pairStart = 30
    case pairCommit = 31
    case pairNonce = 32
    case pairReveal = 33
    case pairSealedKey = 34

    // Signing with keys kept in the iPad's Secure Enclave, for SSH and sudo on the Mac.
    /// Mac to iPad, no payload: make this Mac's keys, once the user confirms on the iPad.
    case keySetup = 40
    /// iPad to Mac, a `DeviceKeys`: the answer to `keySetup`.
    case deviceKeys = 41
    /// Mac to iPad, a `SignRequest`.
    case signRequest = 42
    /// iPad to Mac, a `SignResponse`.
    case signResponse = 43
    /// Mac to iPad, a `SignCancel`: the prompt for a `SignRequest` is no longer wanted.
    case signCancel = 44
}

enum LinkKind: String, Codable {
    case usb
    case wifi
}

struct LinkHello: Codable {
    let sessionID: UUID
    let macID: String
    let macName: String
    let kind: LinkKind
    let received: UInt64
    /// True when this link should join an existing session rather than start one.
    let resume: Bool
}

struct LinkWelcome: Codable {
    let sessionID: UUID
    let iPadID: String
    let iPadName: String
    let received: UInt64
    let resumed: Bool
    /// How the iPad's end of this link is connected.
    var interface: InterfaceClass? = nil
}

/// How one end of a network link is attached.
enum InterfaceClass: String, Codable {
    case wired, wifi, peerToPeer, wifiAware, other
}

/// Network paths between the Mac and the iPad, best first. USB always comes before all of them.
enum NetworkPath: Int, Comparable, CaseIterable {
    case wiredLAN, peerToPeer, wifiAware, wifiLAN

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    /// Preference among all links, lower is better. USB is 0.
    var rank: Int { rawValue + 1 }

    init?(rank: Int) { self.init(rawValue: rank - 1) }

    /// A path counts as wired only when neither end uses a radio.
    init(mac: InterfaceClass, iPad: InterfaceClass?) {
        if mac == .peerToPeer || iPad == .peerToPeer {
            self = .peerToPeer
        } else if mac == .wifiAware || iPad == .wifiAware {
            self = .wifiAware
        } else if mac == .wired && iPad == .wired {
            self = .wiredLAN
        } else {
            self = .wifiLAN
        }
    }
}

struct PairingKeyMessage: Codable {
    let iPadID: String
    let iPadName: String
    let key: Data
}

struct TouchPoint: Codable {
    let id: Int
    let x: Double
    let y: Double
    let down: Bool
}

struct TouchPacket: Codable {
    let points: [TouchPoint]
}

/// One Apple Pencil sample. Position is normalized to the video area like `TouchPoint`.
struct PenSample: Codable {
    let x: Double
    let y: Double
    /// 0...1, where 1 is the Pencil's maximum force.
    let pressure: Double
    /// Tilt from the screen, in degrees: 90 is upright.
    let altitude: Double
    /// Direction the Pencil points, in degrees clockwise from the screen's x axis.
    let azimuth: Double
    /// The tip touches the screen; without it the Pencil hovers.
    let touching: Bool
    /// The Pencil is over the screen, touching or hovering.
    let inRange: Bool
    /// Barrel roll in degrees, from Apple Pencil Pro; nil from iPads and Pencils without it.
    var roll: Double? = nil
}

struct PenPacket: Codable {
    let samples: [PenSample]
}

/// What a Secure Enclave key signs for. Each purpose has a key of its own, so a signature made
/// for one can never pass for the other.
enum SigningPurpose: String, Codable, CaseIterable {
    case ssh, sudo
}

/// The public keys the iPad made for this Mac, P-256 in ANSI X9.63 form, by purpose, or why
/// there are none.
struct DeviceKeys: Codable, Equatable {
    let keys: [SigningPurpose: Data]
    let deviceName: String
    let error: String?
}

/// Asks the iPad to sign `data` after the user confirms with Touch ID or Face ID.
struct SignRequest: Codable {
    let id: UUID
    let purpose: SigningPurpose
    /// Shown to the user, such as the command sudo is about to run.
    let reason: String
    let data: Data
}

/// An ECDSA signature over SHA-256 of the request's data, DER encoded, or why there is none.
struct SignResponse: Codable {
    let id: UUID
    let signature: Data?
    let error: String?
}

/// Takes back a `SignRequest`, such as when sudo was approved on the Mac first.
struct SignCancel: Codable {
    let id: UUID
}

struct DisplayHello: Codable {
    let width: Int
    let height: Int
    let logicalWidth: Int
    let logicalHeight: Int
    let protocolVersion: Int
    let hardwareDecoders: [String]
    let maximumFramesPerSecond: Int
    let pixelsPerInch: Int
    /// How far above SDR white the iPad's screen can go; 1 for an SDR screen. Older iPad
    /// apps leave it out.
    let edrHeadroom: Double?
    /// Whether the screen shows Display P3 rather than sRGB. Older iPad apps leave it out.
    let wideColor: Bool?
    /// "iPad" or "iPhone", for the Mac to name it. Older apps leave it out.
    let deviceKind: String?
    /// How the device confirms signatures: "touchID", "faceID" or "opticID", or nil without any.
    /// Older apps leave it out.
    var biometry: String? = nil
}

/// The video area in pixels, as it is oriented on the iPad, and in points.
struct DisplaySize: Codable, Equatable {
    let width: Int
    let height: Int
    let logicalWidth: Int
    let logicalHeight: Int
}

struct VideoFormat: Codable, Equatable {
    let codec: String
    let width: Int
    let height: Int
    let parameterSets: [Data]
}

struct VideoTelemetry: Codable {
    let side: String
    let frames: Int
    let droppedFrames: Int
    let averageProcessingMS: Double
    let queuedBytes: Int
    let bitRate: Int
}

struct DiagnosticsControl: Codable {
    let visible: Bool
}

struct VolumeStep: Codable {
    let direction: Int
}

struct BrightnessLevel: Codable {
    let value: Double
}

/// The iPad's battery, for the Mac to list beside its own.
struct BatteryState: Codable, Equatable {
    /// 0...1.
    let level: Double
    /// Plugged in and charging.
    let charging: Bool
    /// Plugged in and fully charged.
    let full: Bool
}

struct AccessoryBattery: Codable, Equatable {
    /// Stable while the accessory stays paired.
    let id: String
    let name: String
    /// The accessory category macOS uses to pick the icon, such as "Pencil".
    let category: String
    /// USB-IF or Bluetooth SIG vendor number, which macOS also needs for the icon: Apple's 76.
    var vendorID: Int? = nil
    var productID: Int? = nil
    let state: BatteryState
}

struct AccessoryBatteries: Codable, Equatable {
    let accessories: [AccessoryBattery]
}

enum Wire {
    static let version = 4
    static let port: UInt16 = 41027
    static let sessionService = "_wiredpad._tcp"
    static let pairingService = "_wiredpad-pair._tcp"
    static let maxPayload = 12 * 1024 * 1024

    static func packet(_ type: WireType, _ payload: Data) -> Data {
        var result = Data([type.rawValue])
        var length = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &length) { result.append(contentsOf: $0) }
        result.append(payload)
        return result
    }
}
