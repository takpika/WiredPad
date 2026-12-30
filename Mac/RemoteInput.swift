import Carbon
import Foundation

/// Types and points on the Mac for the keyboard and trackpad on the iPad's screen.
/// Main queue only.
final class RemoteInput: @unchecked Sendable {
    /// The Mac's keyboard layout, at first and whenever it changes.
    var onLayout: ((KeyboardLayout) -> Void)?
    var onError: ((Error) -> Void)?

    private let shape = RemoteInput.currentShape()
    private var sentLayout: KeyboardLayout?
    private var layoutObserver: NSObjectProtocol?
    private let keyboard: CoreKeyboardDevice?
    private var trackpad: CoreTrackpadDevice?
    /// The last queued report; each waits for the one before, so they arrive in order.
    private var sending: Task<Void, Never>?

    static let capsLock = 0x39
    /// macOS overlooks caps lock when it is let go of within some 75 ms, as a slip of the finger.
    /// A tap on glass is often that short.
    static let capsLockHold = 0.1

    /// The keys now down on the Mac.
    private var pressed: Set<Int> = []
    private var globe = false
    private var capsLockDownAt = 0.0
    /// Keys let go because the iPad fell silent. They stay up until they are pressed anew:
    /// what comes in after a stall is old news, and pressing them again would type them twice.
    private var lapsed: Set<Int> = []
    private var lapse: DispatchWorkItem?

    private var buttons = 0
    /// Movement too small for a whole count, kept for the next one.
    private var remainder = CGVector.zero
    private var scrolling = false
    private var magnifying = false
    /// The swipe under way, true if it is a vertical one.
    private var swiping: Bool?
    private var coasting: DispatchSourceTimer?
    private var coastBegan = false

    init() {
        keyboard = CoreKeyboardDevice(shape: shape)
        trackpad = CoreTrackpadDevice()
    }

    @MainActor func activate() async {
        await keyboard?.activate()
        await trackpad?.activate()
        layoutObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.sendLayout() } }
        sendLayout()
    }

    deinit {
        if let layoutObserver { DistributedNotificationCenter.default().removeObserver(layoutObserver) }
        coasting?.cancel()
        lapse?.cancel()
    }

    /// Lets go of everything, for when the iPad can no longer say that a key went up.
    func releaseAll() {
        lapse?.cancel()
        lapsed.formUnion(pressed)
        press([], globe: false)
        if buttons != 0 { apply(.buttons(0)) }
        stopCoasting()
        if scrolling { apply(.scrollEnded(velocityX: 0, velocityY: 0)) }
        if magnifying { apply(.magnify(0, phase: .ended)) }
        // Back to where it began, rather than left halfway between two desktops.
        if let swiping { apply(.swipeEnded(vertical: swiping, progress: 0, velocity: 0)) }
    }

    // MARK: Keyboard

    func apply(_ keys: HeldKeys) {
        let reported = Set(keys.usages)
        lapsed.formIntersection(reported)
        press(reported.subtracting(lapsed), globe: keys.globe)
        lapse?.cancel()
        let repeating = pressed.filter { !(0xE0...0xE7).contains($0) }
        guard !repeating.isEmpty else { return }
        // macOS repeats a held key by itself, so a link that stalls just after a key went down
        // would type it over and over. Modifiers don't repeat and may stay.
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lapsed.formUnion(repeating)
            self.press(self.pressed.subtracting(repeating), globe: self.globe)
        }
        lapse = work
        DispatchQueue.main.asyncAfter(deadline: .now() + HeldKeys.repeatInterval * 2.5, execute: work)
    }

    private func press(_ keys: Set<Int>, globe: Bool) {
        if keys != pressed {
            let now = ProcessInfo.processInfo.systemUptime
            var wait = 0.0
            if keys.contains(Self.capsLock) != pressed.contains(Self.capsLock) {
                if keys.contains(Self.capsLock) { capsLockDownAt = now } else { wait = max(0, capsLockDownAt + Self.capsLockHold - now) }
            }
            pressed = keys
            enqueue { [keyboard, wait] in
                if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
                try await keyboard?.send(keys)
            }
        }
        if globe != self.globe {
            self.globe = globe
            enqueue { [keyboard] in try await keyboard?.sendGlobe(globe) }
        }
    }

    // MARK: Trackpad

    func apply(_ event: TrackpadEvent) {
        let resolution = CoreTrackpadDevice.resolution
        guard let trackpad else { return }
        switch event {
        case .touched:
            stopCoasting()
        case .move(let x, let y):
            guard x.isFinite, y.isFinite else { return }
            let wantedX = x * resolution + remainder.dx, wantedY = y * resolution + remainder.dy
            let countsX = Int(max(-10_000, min(10_000, wantedX))), countsY = Int(max(-10_000, min(10_000, wantedY)))
            remainder = CGVector(dx: wantedX - Double(countsX), dy: wantedY - Double(countsY))
            guard countsX != 0 || countsY != 0 else { return }
            enqueue { [buttons] in try await trackpad.point(x: countsX, y: countsY, buttons: buttons) }
        case .buttons(let down):
            buttons = down & 3
            enqueue { [buttons] in try await trackpad.point(x: 0, y: 0, buttons: buttons) }
        case .grab:
            buttons = 1
            enqueue {
                // So soon after a tap, macOS would take this for a double click, which zooms a
                // window instead of moving it and selects whole words. It starts counting anew
                // once the pointer has been elsewhere, and equal steps out and back cancel out.
                let away = Self.roomierSide() * Self.hop
                try await trackpad.point(x: away, y: 0, buttons: 0)
                try await Task.sleep(nanoseconds: 8_000_000)
                try await trackpad.point(x: -away, y: 0, buttons: 0)
                try await trackpad.point(x: 0, y: 0, buttons: 1)
            }
        case .scroll(let x, let y, let phase):
            guard x.isFinite, y.isFinite else { return }
            stopCoasting()
            scrolling = phase != .ended
            scroll(x: x, y: y, phase: phase.deviceValue)
        case .scrollEnded(let velocityX, let velocityY):
            scrolling = false
            scroll(x: 0, y: 0, phase: .ended)
            guard velocityX.isFinite, velocityY.isFinite else { return }
            coast(velocityX: max(-100, min(100, velocityX)), velocityY: max(-100, min(100, velocityY)))
        case .magnify(let amount, let phase):
            guard amount.isFinite else { return }
            magnifying = phase != .ended
            enqueue { try await trackpad.magnify(amount, phase: phase.deviceValue) }
        case .swipe(let vertical, let progress, let phase):
            guard progress.isFinite else { return }
            swiping = vertical
            swipe(vertical: vertical, progress: progress, phase: phase)
        case .swipeEnded(let vertical, let progress, let velocity):
            swiping = nil
            guard progress.isFinite, velocity.isFinite else { return }
            swipe(vertical: vertical, progress: progress, velocity: velocity, phase: .ended)
        }
    }

    private func swipe(vertical: Bool, progress: Double, velocity: Double = 0, phase: GesturePhase) {
        enqueue { [trackpad] in
            try await trackpad?.swipe(vertical: vertical, progress: progress, velocity: velocity, phase: phase.deviceValue)
        }
    }

    /// Inches the fingers moved right and down, or would have, had they gone on.
    private func scroll(x: Double, y: Double, phase: CoreTrackpadDevice.Phase = .none,
                        momentum: CoreTrackpadDevice.Momentum = .none) {
        enqueue { [trackpad] in
            let resolution = CoreTrackpadDevice.resolution
            try await trackpad?.scroll(x: x * resolution, y: y * resolution, phase: phase, momentum: momentum)
        }
    }

    /// Counts that move the pointer a few points even at the slowest tracking speed.
    private static let hop = 20

    /// Which way the pointer can go without meeting the edge of its display: 1 right, -1 left.
    private static func roomierSide() -> Int {
        guard let place = CGEvent(source: nil)?.location else { return 1 }
        var display = CGDirectDisplayID(), found: UInt32 = 0
        guard CGGetDisplaysWithPoint(place, 1, &display, &found) == .success, found == 1 else { return 1 }
        return place.x < CGDisplayBounds(display).midX ? 1 : -1
    }

    /// Scrolls on after the fingers left, slowing down. macOS leaves this to the trackpad.
    private func coast(velocityX: Double, velocityY: Double) {
        let slowdown = 0.325, slowest = 0.15
        guard hypot(velocityX, velocityY) > 1 else { return }
        var velocity = CGVector(dx: velocityX, dy: velocityY)
        var last = ProcessInfo.processInfo.systemUptime
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.schedule(deadline: .now() + 1.0 / 120, repeating: 1.0 / 120, leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let left = exp(-(now - last) / slowdown)
            last = now
            let distance = slowdown * (1 - left)
            let x = velocity.dx * distance, y = velocity.dy * distance
            velocity = CGVector(dx: velocity.dx * left, dy: velocity.dy * left)
            guard hypot(velocity.dx, velocity.dy) > slowest else { return self.stopCoasting() }
            self.scroll(x: x, y: y, momentum: self.coastBegan ? .changed : .began)
            self.coastBegan = true
        }
        coasting = timer
        timer.resume()
    }

    private func stopCoasting() {
        coasting?.cancel()
        coasting = nil
        guard coastBegan else { return }
        coastBegan = false
        scroll(x: 0, y: 0, momentum: .ended)
    }

    private func enqueue(_ report: @escaping () async throws -> Void) {
        let previous = sending
        sending = Task { @MainActor [weak self] in
            await previous?.value
            do { try await report() } catch { self?.onError?(error) }
        }
    }

    // MARK: Layout

    @MainActor private func sendLayout() {
        // The keyboard keeps the shape it was made with; only what its keys type changes.
        let current = KeyboardLayout(shape: shape, labels: Self.labels(for: shape))
        guard current != sentLayout else { return }
        sentLayout = current
        onLayout?(current)
    }

    /// The shape of the keyboard last typed on. LMGetKbdType does not follow that one.
    private static func currentShape() -> KeyboardLayout.Shape {
        let last = CGEventSource(stateID: .hidSystemState)?.keyboardType ?? 0
        return switch Int(KBGetLayoutType(Int16(last == 0 ? UInt32(LMGetKbdType()) : last))) {
        case kKeyboardJIS: .jis
        case kKeyboardISO: .iso
        default: .ansi
        }
    }

    /// What the selected layout has on the keys of a keyboard of this shape.
    /// macOS ends an app that asks for its input sources off the main thread.
    @MainActor private static func labels(for shape: KeyboardLayout.Shape) -> [Int: KeyboardLayout.Label] {
        func layoutData(_ source: TISInputSource?) -> Data? {
            guard let source, let data = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
            else { return nil }
            return Unmanaged<CFData>.fromOpaque(data).takeUnretainedValue() as Data
        }
        guard let data = layoutData(TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue())
            ?? layoutData(TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue())
        else { return [:] }
        func character(_ keyCode: Int, shift: Bool) -> String {
            data.withUnsafeBytes { bytes in
                guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return "" }
                var deadKeys: UInt32 = 0, length = 0
                var characters = [UniChar](repeating: 0, count: 4)
                let result = UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay),
                                            shift ? UInt32(shiftKey >> 8) : 0, UInt32(shape.keyboardType),
                                            OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys,
                                            characters.count, &length, &characters)
                guard result == noErr else { return "" }
                return String(utf16CodeUnits: characters, count: length)
            }
        }
        var keyCodes = Self.keyCodes
        if shape == .iso {
            // macOS swaps the keys left of 1 and right of the left Shift on an ISO keyboard.
            keyCodes[0x35] = kVK_ISO_Section
            keyCodes[0x64] = kVK_ANSI_Grave
        }
        return keyCodes.mapValues {
            KeyboardLayout.Label(plain: character($0, shift: false), shifted: character($0, shift: true))
        }
    }

    /// The Mac's key codes for the character keys, by HID keyboard usage.
    private static let keyCodes: [Int: Int] = [
        0x04: kVK_ANSI_A, 0x05: kVK_ANSI_B, 0x06: kVK_ANSI_C, 0x07: kVK_ANSI_D, 0x08: kVK_ANSI_E,
        0x09: kVK_ANSI_F, 0x0A: kVK_ANSI_G, 0x0B: kVK_ANSI_H, 0x0C: kVK_ANSI_I, 0x0D: kVK_ANSI_J,
        0x0E: kVK_ANSI_K, 0x0F: kVK_ANSI_L, 0x10: kVK_ANSI_M, 0x11: kVK_ANSI_N, 0x12: kVK_ANSI_O,
        0x13: kVK_ANSI_P, 0x14: kVK_ANSI_Q, 0x15: kVK_ANSI_R, 0x16: kVK_ANSI_S, 0x17: kVK_ANSI_T,
        0x18: kVK_ANSI_U, 0x19: kVK_ANSI_V, 0x1A: kVK_ANSI_W, 0x1B: kVK_ANSI_X, 0x1C: kVK_ANSI_Y,
        0x1D: kVK_ANSI_Z, 0x1E: kVK_ANSI_1, 0x1F: kVK_ANSI_2, 0x20: kVK_ANSI_3, 0x21: kVK_ANSI_4,
        0x22: kVK_ANSI_5, 0x23: kVK_ANSI_6, 0x24: kVK_ANSI_7, 0x25: kVK_ANSI_8, 0x26: kVK_ANSI_9,
        0x27: kVK_ANSI_0, 0x2D: kVK_ANSI_Minus, 0x2E: kVK_ANSI_Equal, 0x2F: kVK_ANSI_LeftBracket,
        0x30: kVK_ANSI_RightBracket, 0x31: kVK_ANSI_Backslash, 0x32: kVK_ANSI_Backslash, 0x33: kVK_ANSI_Semicolon,
        0x34: kVK_ANSI_Quote, 0x35: kVK_ANSI_Grave, 0x36: kVK_ANSI_Comma, 0x37: kVK_ANSI_Period,
        0x38: kVK_ANSI_Slash, 0x64: kVK_ISO_Section, 0x87: kVK_JIS_Underscore, 0x89: kVK_JIS_Yen
    ]
}

private extension GesturePhase {
    var deviceValue: CoreTrackpadDevice.Phase {
        switch self {
        case .began: .began
        case .changed: .changed
        case .ended: .ended
        }
    }
}
