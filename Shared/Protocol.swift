import AVFAudio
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
    /// No payload: the session is over, so there is nothing to wait for. WiredPad 0.2 leaves this out.
    case goodbye = 28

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

    // The keyboard and trackpad on the iPad's screen.
    /// Mac to iPad, a `Deck`: what to show under the Mac's screen.
    case deck = 50
    /// iPad to Mac, a `HeldKeys`: a key went down or up, or is still held.
    case heldKeys = 51
    /// iPad to Mac, a `TrackpadEvent`.
    case trackpad = 52
    /// Mac to iPad, one byte: 1 while caps lock is on.
    case capsLock = 53

    // The iPad as a sound output of the Mac.
    /// Mac to iPad, one byte: 1 while the iPad is the Mac's chosen sound output, when its
    /// volume buttons are for its own volume.
    case soundOutput = 60
    /// Mac to iPad, a `SoundPacket`.
    case sound = 61
    /// A `SoundVolume`. iPad to Mac when the Mac chooses it and when its volume changes; Mac to
    /// iPad when the volume changes on the Mac.
    case soundVolume = 62
    /// Mac to iPad, a `SoundFrames`: the sound on a call, sent loose.
    case soundFrames = 63

    // Reaching the Mac from another network, such as over a VPN.
    /// Mac to iPad, a `MacReach`.
    case reach = 70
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
    /// True when the video area may outgrow the screen this Mac is first told, as when an iPhone
    /// that folds is opened. WiredPad 0.1 leaves this out.
    var letsVideoGrow: Bool? = nil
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

/// Where a paired iPad can call this Mac while it is on another network. The Mac sends it in
/// every session, and again when an address changes.
struct MacReach: Codable, Equatable {
    /// The most addresses the Mac gives.
    static let limit = 8

    /// IP addresses.
    let hosts: [String]
    let port: UInt16
}

/// How one end of a network link is attached.
enum InterfaceClass: String, Codable {
    case wired, wifi, peerToPeer, wifiAware, other
}

/// Network paths between the Mac and the iPad, best first. USB always comes before all of them.
enum NetworkPath: Int, Comparable, CaseIterable {
    case wiredLAN, peerToPeer, wifiAware, wifiLAN
    /// The iPad called the Mac at an address it was given, over a VPN or through a router. It is used
    /// only while no other path is there.
    case remote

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
    /// Whether the app can show a `Deck`. Older apps leave it out.
    var showsDeck: Bool? = nil
    /// Whether the app plays the Mac's sound. Older apps leave it out.
    var playsSound: Bool? = nil
    /// Whether it also plays `SoundFrames`. Older apps leave it out.
    var playsSoundFrames: Bool? = nil
    /// Whether the device folds, so its video area can outgrow the screen it started on. Older
    /// apps leave it out.
    var folds: Bool? = nil

    /// Whether the video area can outgrow the screen given here. WiredPad 0.1 does not say, and
    /// on an iPhone that folds it always gives the outer screen, so any iPhone may.
    var mayGrow: Bool { folds ?? (deviceKind == "iPhone") }

    /// Whether the display made for this device can have a size.
    func fits(_ size: DisplaySize) -> Bool {
        mayGrow || (max(size.width, size.height) <= width && min(size.width, size.height) <= height)
    }
}

/// The video area in pixels, as it is oriented on the iPad, and in points.
struct DisplaySize: Codable, Equatable {
    /// The most pixels to a side.
    static let limit = 4096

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
    /// The iPad's playing of the Mac's sound, while there is some.
    var sound: SoundReport? = nil
}

struct DiagnosticsControl: Codable {
    let visible: Bool
}

struct VolumeStep: Codable {
    let direction: Int
}

/// What the iPad shows under the Mac's screen, as on a laptop. It is chosen on the Mac; an iPhone
/// that stands half open like one shows it anyway.
struct Deck: Codable, Equatable {
    enum Arrangement: String, Codable, CaseIterable {
        case both, keyboard, trackpad, hidden
    }

    let arrangement: Arrangement
    let keyboard: KeyboardLayout
}

/// The Mac's keyboard, for the iPad to draw one that types what it shows.
struct KeyboardLayout: Codable, Equatable {
    enum Shape: String, Codable { case ansi, iso, jis }

    struct Label: Codable, Equatable {
        let plain: String
        let shifted: String
    }

    let shape: Shape
    /// What the character keys type in the Mac's current layout, by HID keyboard usage.
    let labels: [Int: Label]
}

/// Every key held on the iPad's keyboard, as HID keyboard usages, modifiers included. The iPad
/// repeats it while a key is held, so the Mac can tell a held key from a stalled link.
struct HeldKeys: Codable, Equatable {
    static let repeatInterval = 0.1

    let usages: [Int]
    /// The globe key, which is no keyboard usage.
    let globe: Bool
}

enum GesturePhase: Int, Codable {
    case began, changed, ended
}

/// What the fingers on the iPad's trackpad do. Distances are in inches of finger travel, x to
/// the right and y down.
enum TrackpadEvent: Codable {
    /// A finger came down, which stops a scroll that is still coasting.
    case touched
    case move(x: Double, y: Double)
    /// The mouse buttons now down: bit 0 is the left one, bit 1 the right one.
    case buttons(Int)
    /// The left button went down to drag, right after the tap that asked for it.
    case grab
    case scroll(x: Double, y: Double, phase: GesturePhase)
    /// The fingers left a scroll at this speed, in inches per second.
    case scrollEnded(velocityX: Double, velocityY: Double)
    /// How far the fingers spread, as a fraction of their distance.
    case magnify(Double, phase: GesturePhase)
    /// Three or more fingers sideways or up and down, as a fraction of a full swipe so far.
    /// Up and right are positive.
    case swipe(vertical: Bool, progress: Double, phase: GesturePhase)
    /// The fingers left a swipe at this speed, in full swipes per second.
    case swipeEnded(vertical: Bool, progress: Double, velocity: Double)
}

/// A moment of the Mac's sound.
struct SoundPacket {
    let sampleRate: Int
    /// The left and right sample of each frame in turn.
    let samples: [Int16]

    /// The sample rate as four big-endian bytes, then the samples, little-endian.
    func encoded() -> Data {
        var data = Data(capacity: 4 + samples.count * 2)
        withUnsafeBytes(of: UInt32(sampleRate).bigEndian) { data.append(contentsOf: $0) }
        samples.map(\.littleEndian).withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    init(sampleRate: Int, samples: [Int16]) {
        self.sampleRate = sampleRate
        self.samples = samples
    }

    init?(_ data: Data) {
        guard data.count >= 4, (data.count - 4) % 4 == 0 else { return nil }
        sampleRate = data.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        guard (8_000...384_000).contains(sampleRate) else { return nil }
        var samples = [Int16](repeating: 0, count: (data.count - 4) / 2)
        _ = samples.withUnsafeMutableBytes { data.dropFirst(4).copyBytes(to: $0) }
        self.samples = samples.map(Int16.init(littleEndian:))
    }
}

/// The Mac's sound on a call, compressed with Opus. As it was, it would take a tenth of a phone
/// line and hundreds of packets a second. Each message also has the last moments again, so that a
/// lost one leaves no gap.
struct SoundFrames {
    static let sampleRate = 48_000
    /// Samples of each channel in a moment: 20 ms.
    static let length = 960
    /// The number of the first moment, counted from the start of the sound.
    let first: UInt32
    let moments: [Data]

    static var format: AVAudioFormat? {
        var description = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate), mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(length), mBytesPerFrame: 0, mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0)
        return AVAudioFormat(streamDescription: &description)
    }

    /// Only the moment that was not in the message before.
    var newest: SoundFrames {
        SoundFrames(first: first &+ UInt32(max(0, moments.count - 1)), moments: Array(moments.suffix(1)))
    }

    /// The number as four big-endian bytes, then each moment after its length in two.
    func encoded() -> Data {
        var data = Data()
        withUnsafeBytes(of: first.bigEndian) { data.append(contentsOf: $0) }
        for moment in moments {
            withUnsafeBytes(of: UInt16(moment.count).bigEndian) { data.append(contentsOf: $0) }
            data.append(moment)
        }
        return data
    }

    init(first: UInt32, moments: [Data]) {
        self.first = first
        self.moments = moments
    }

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count > 4 else { return nil }
        first = bytes[0..<4].reduce(0) { $0 << 8 | UInt32($1) }
        var moments: [Data] = [], index = 4
        while index < bytes.count {
            guard index + 2 <= bytes.count else { return nil }
            let end = index + 2 + (Int(bytes[index]) << 8 | Int(bytes[index + 1]))
            guard end > index + 2, end <= bytes.count else { return nil }
            moments.append(Data(bytes[index + 2..<end]))
            index = end
        }
        self.moments = moments
    }
}

/// How loud the iPad is as a sound output of the Mac.
struct SoundVolume: Codable, Equatable {
    /// From 0 to 1, as on the iPad's own slider.
    var level: Float
    /// Silenced on the Mac, which leaves the level as it is.
    var muted = false
}

/// How the Mac's sound has played on the iPad.
struct SoundReport: Codable, Equatable {
    /// How long it waits after its arrival.
    let waitingMS: Double
    /// How long the iPad's own output takes after that.
    let outputMS: Double
    /// How often it ran out since the connection began.
    let gaps: Int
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
    /// Where the Mac takes calls from paired iPads on other networks.
    static let callPort: UInt16 = 41028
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
