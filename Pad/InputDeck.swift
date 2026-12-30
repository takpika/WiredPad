import SwiftUI
import UIKit

/// How high the keyboard and trackpad are in the space there is. What is left is the Mac's screen.
struct DeckMetrics {
    let compact: Bool
    let rowHeight: CGFloat
    let keyboardHeight: CGFloat
    let trackpadHeight: CGFloat

    var height: CGFloat { keyboardHeight + trackpadHeight }

    init(_ arrangement: Deck.Arrangement, in size: CGSize) {
        // A laptop's fifteen keys side by side are too narrow to hit on an upright iPhone.
        compact = size.width < 600
        let row = compact ? min(44, size.width / 11 * 1.2) : min(50, max(34, size.width / 14.5 * 0.8))
        // Low screens, such as an iPhone on its side, keep at least half for the Mac.
        let rows: CGFloat = compact ? 6 : 5 + KeyboardRow.functionHeight
        let fitsTrackpad = size.height - min(row * rows, size.height * 0.52) >= 300
        rowHeight = min(row, size.height * (arrangement == .both && fitsTrackpad ? 0.4 : 0.52) / rows)
        keyboardHeight = arrangement == .both || arrangement == .keyboard ? (rowHeight * rows).rounded() : 0
        let left = size.height - keyboardHeight
        switch arrangement {
        case .trackpad:
            trackpadHeight = min(340, max(150, size.height * 0.36)).rounded()
        case .both where left >= 300:
            trackpadHeight = min(220, max(120, left * 0.28)).rounded()
        default:
            trackpadHeight = 0
        }
    }

    /// For the half of an iPhone below its fold, or beside it, where nothing else goes.
    init(_ arrangement: Deck.Arrangement, filling size: CGSize) {
        compact = size.width < 600
        let rows: CGFloat = compact ? 6 : 5 + KeyboardRow.functionHeight
        // Square keys, as on a real keyboard, unless they leave too little for the trackpad.
        let row = min(50, compact ? size.width / 11 * 1.2 : size.width / 14.5)
        rowHeight = min(row, size.height * (arrangement == .both ? 0.56 : 1) / rows)
        keyboardHeight = arrangement == .trackpad ? 0 : (rowHeight * rows).rounded()
        trackpadHeight = arrangement == .keyboard ? 0 : size.height - keyboardHeight
    }
}

/// The keyboard and trackpad under the Mac's screen.
struct InputDeck: View {
    let layout: KeyboardLayout
    let capsLock: Bool?
    let metrics: DeckMetrics
    /// The camera, if it is among the keys.
    let camera: CGRect?
    let trackpadEdges: EdgeInsets
    let pointsPerInch: Double
    let onKeys: (HeldKeys) -> Void
    let onTrackpad: (TrackpadEvent) -> Void

    static let background = Color(white: 0.07)

    var body: some View {
        VStack(spacing: 0) {
            if metrics.keyboardHeight > 0 {
                KeyboardPane(layout: layout, capsLock: capsLock, compact: metrics.compact, camera: camera, onKeys: onKeys)
                    .frame(height: metrics.keyboardHeight)
            }
            if metrics.trackpadHeight > 0 {
                TrackpadPane(pointsPerInch: pointsPerInch, onEvent: onTrackpad)
                    .frame(height: metrics.trackpadHeight)
                    .padding(trackpadEdges)
            }
        }
    }
}

// MARK: - Keyboard

private struct KeyboardPane: UIViewRepresentable {
    let layout: KeyboardLayout
    let capsLock: Bool?
    let compact: Bool
    let camera: CGRect?
    let onKeys: (HeldKeys) -> Void

    func makeUIView(context: Context) -> KeyboardView { KeyboardView() }

    func updateUIView(_ view: KeyboardView, context: Context) {
        view.onKeys = onKeys
        view.camera = camera
        view.show(layout, compact: compact)
        view.capsLock = capsLock
    }
}

/// One key, or two half-height ones above each other, as a laptop's up and down arrows are.
struct KeyboardKey {
    enum Caption {
        /// What the Mac's layout has on this key.
        case legend
        case text(String)
        case symbol(String)
    }

    static let globe = -1

    /// The HID keyboard usage, or `globe`.
    let usage: Int
    var width: CGFloat = 1
    var caption = Caption.legend
    var name = ""
    /// The key also covers the row below, as return does on ISO and JIS keyboards.
    var tall = false
    /// The key that shares this one's place, in the lower half.
    var below: [KeyboardKey] = []
}

struct KeyboardRow {
    static let functionHeight: CGFloat = 0.64

    let keys: [KeyboardKey]
    var height: CGFloat = 1
    /// How far in the first key starts. The space before it still belongs to that key.
    var indent: CGFloat = 0

    /// The rows of a Mac laptop's keyboard, or six rows of eleven keys where those would be too
    /// narrow: with the letters where an iPhone's keyboard has them, and the symbols that find no
    /// place beside them at the top. Widths are in keys; every row is as wide as the others.
    static func rows(_ shape: KeyboardLayout.Shape, compact: Bool) -> [KeyboardRow] {
        func legends(_ usages: Int...) -> [KeyboardKey] { usages.map { KeyboardKey(usage: $0) } }
        func legends(_ usages: ClosedRange<Int>) -> [KeyboardKey] { usages.map { KeyboardKey(usage: $0) } }
        func symbol(_ usage: Int, _ symbol: String, _ name: String, _ width: CGFloat = 1) -> KeyboardKey {
            KeyboardKey(usage: usage, width: width, caption: .symbol(symbol), name: name)
        }
        func text(_ usage: Int, _ text: String, _ width: CGFloat = 1) -> KeyboardKey {
            KeyboardKey(usage: usage, width: width, caption: .text(text), name: text)
        }
        func escape(_ width: CGFloat) -> KeyboardKey { text(0x29, "esc", width) }
        func delete(_ width: CGFloat) -> KeyboardKey { symbol(0x2A, "delete.left", "delete", width) }
        func tab(_ width: CGFloat) -> KeyboardKey { symbol(0x2B, "arrow.right.to.line", "tab", width) }
        func capsLock(_ width: CGFloat) -> KeyboardKey { symbol(0x39, "capslock", "caps lock", width) }
        func control(_ width: CGFloat) -> KeyboardKey { symbol(0xE0, "control", "control", width) }
        func option(_ usage: Int) -> KeyboardKey { symbol(usage, "option", "option") }
        func command(_ usage: Int, _ width: CGFloat) -> KeyboardKey { symbol(usage, "command", "command", width) }
        func shift(_ usage: Int, _ width: CGFloat) -> KeyboardKey { symbol(usage, "shift", "shift", width) }
        func enter(_ width: CGFloat, tall: Bool = false) -> KeyboardKey {
            KeyboardKey(usage: 0x28, width: width, caption: .symbol("return"), name: "return", tall: tall)
        }
        func space(_ width: CGFloat) -> KeyboardKey {
            KeyboardKey(usage: 0x2C, width: width, caption: .text(""), name: "space")
        }
        let globe = symbol(KeyboardKey.globe, "globe", "globe")
        let eisu = text(0x91, "英数", 1), kana = text(0x90, "かな", 1)
        var upDown = symbol(0x52, "arrowtriangle.up.fill", "up")
        upDown.below = [symbol(0x51, "arrowtriangle.down.fill", "down")]
        let arrows = [symbol(0x50, "arrowtriangle.left.fill", "left"), upDown,
                      symbol(0x4F, "arrowtriangle.right.fill", "right")]
        let digits = legends(0x1E...0x27)
        let top = legends(0x14, 0x1A, 0x08, 0x15, 0x17, 0x1C, 0x18, 0x0C, 0x12, 0x13)
        let home = legends(0x04, 0x16, 0x07, 0x09, 0x0A, 0x0B, 0x0D, 0x0E, 0x0F)
        let bottom = legends(0x1D, 0x1B, 0x06, 0x19, 0x05, 0x11, 0x10, 0x36, 0x37)

        if compact {
            let first: [KeyboardKey], last: [KeyboardKey]
            switch shape {
            case .jis:
                first = [escape(1), tab(1)] + legends(0x2D, 0x2E, 0x89, 0x30, 0x33, 0x34, 0x32, 0x87) + [capsLock(1)]
                last = [control(1), option(0xE2), command(0xE3, 1), eisu, space(3), kana]
            case .iso:
                first = [escape(1), tab(1)] + legends(0x35, 0x2D, 0x2E, 0x30, 0x33, 0x34, 0x32, 0x64) + [capsLock(1)]
                last = [globe, control(1), option(0xE2), command(0xE3, 1), space(4)]
            case .ansi:
                first = [escape(1.25), tab(1.25)] + legends(0x35, 0x2D, 0x2E, 0x30, 0x31, 0x33, 0x34) + [capsLock(1.5)]
                last = [globe, control(1), option(0xE2), command(0xE3, 1), space(4)]
            }
            return [KeyboardRow(keys: first),
                    KeyboardRow(keys: digits + [delete(1)]),
                    KeyboardRow(keys: top + legends(0x2F)),
                    KeyboardRow(keys: home + [enter(1.5)], indent: 0.5),
                    KeyboardRow(keys: [shift(0xE1, 1)] + bottom + legends(0x38)),
                    KeyboardRow(keys: last + arrows)]
        }

        let functions = KeyboardRow(keys: [escape(1)] + (1...12).map { text(0x39 + $0, "F\($0)") }, height: functionHeight)
        switch shape {
        case .ansi:
            return [functions,
                    KeyboardRow(keys: legends(0x35) + digits + legends(0x2D, 0x2E) + [delete(1.5)]),
                    KeyboardRow(keys: [tab(1.5)] + top + legends(0x2F, 0x30, 0x31)),
                    KeyboardRow(keys: [capsLock(1.75)] + home + legends(0x33, 0x34) + [enter(1.75)]),
                    KeyboardRow(keys: [shift(0xE1, 2.25)] + bottom + legends(0x38) + [shift(0xE5, 2.25)]),
                    KeyboardRow(keys: [globe, control(1), option(0xE2), command(0xE3, 1.25), space(5),
                                       command(0xE7, 1.25), option(0xE6)] + arrows)]
        case .iso:
            return [functions,
                    KeyboardRow(keys: legends(0x35) + digits + legends(0x2D, 0x2E) + [delete(1.5)]),
                    KeyboardRow(keys: [tab(1.5)] + top + legends(0x2F, 0x30) + [enter(1, tall: true)]),
                    KeyboardRow(keys: [capsLock(1.5)] + home + legends(0x33, 0x34, 0x32)),
                    KeyboardRow(keys: [shift(0xE1, 1.25)] + legends(0x64) + bottom + legends(0x38) + [shift(0xE5, 2.25)]),
                    KeyboardRow(keys: [globe, control(1), option(0xE2), command(0xE3, 1.25), space(5),
                                       command(0xE7, 1.25), option(0xE6)] + arrows)]
        case .jis:
            return [functions,
                    KeyboardRow(keys: digits + legends(0x2D, 0x2E, 0x89) + [delete(1.5)]),
                    KeyboardRow(keys: [tab(1.5)] + top + legends(0x2F, 0x30) + [enter(1, tall: true)]),
                    KeyboardRow(keys: [control(1.5)] + home + legends(0x33, 0x34, 0x32)),
                    KeyboardRow(keys: [shift(0xE1, 1.75)] + bottom + legends(0x38, 0x87) + [shift(0xE5, 1.75)]),
                    KeyboardRow(keys: [capsLock(1), option(0xE2), command(0xE3, 1.25), eisu, space(4), kana,
                                       command(0xE7, 1.25), globe] + arrows)]
        }
    }
}

/// Draws the keys and reports which are held. A key is down for as long as a finger is on it,
/// like a real one: the Mac does shortcuts and key repeat.
private final class KeyboardView: UIView {
    var onKeys: ((HeldKeys) -> Void)?
    /// What the keys have to stay clear of.
    var camera: CGRect? {
        didSet { if camera != oldValue { setNeedsLayout() } }
    }

    /// Whether caps lock is on, if the Mac has said.
    var capsLock: Bool? {
        didSet { caps.forEach { $0.light = capsLock } }
    }

    private var shown: (layout: KeyboardLayout, compact: Bool)?
    private var rows: [KeyboardRow] = []
    private var caps: [KeyCap] = []
    private var fingers: [UITouch: KeyCap] = [:]
    private var repeating: Timer?
    private let haptics = UIImpactFeedbackGenerator(style: .light)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ layout: KeyboardLayout, compact: Bool) {
        guard shown?.layout != layout || shown?.compact != compact else { return }
        shown = (layout, compact)
        letGo()
        caps.forEach { $0.removeFromSuperview() }
        rows = KeyboardRow.rows(layout.shape, compact: compact)
        caps = rows.flatMap(\.keys).flatMap { [$0] + $0.below }.map { KeyCap($0, label: layout.labels[$0.usage]) }
        caps.forEach(addSubview)
        accessibilityElements = caps
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let gap: CGFloat = shown?.compact == true ? 4 : 6
        let area = self.area
        let rowHeight = area.height / rows.reduce(0) { $0 + $1.height }
        var remaining = caps[...]
        var y = area.minY
        // What a tall key takes from the row below it.
        var taken: CGFloat = 0
        for row in rows {
            let height = rowHeight * row.height
            let units = row.keys.reduce(taken + row.indent) { $0 + $1.width }
            taken = 0
            // The camera of an iPhone on its side is at the end of the bottom row. The space bar
            // gives way, which brings the arrows next to it.
            let covered = camera.map { $0.maxY > y && $0.minY < y + height } ?? false
            let lost = covered ? max(0, area.maxX - camera!.minX) : 0
            var x = area.minX + area.width * row.indent / units
            for (index, key) in row.keys.enumerated() {
                let width = area.width * key.width / units - (key.usage == 0x2C ? lost : 0)
                var place = CGRect(x: x, y: y, width: width, height: height)
                x += width
                guard let cap = remaining.popFirst() else { return }
                if key.tall {
                    place.size.height += rowHeight
                    taken = key.width
                }
                if let below = key.below.first, let lower = remaining.popFirst() {
                    assert(lower.key.usage == below.usage)
                    let halves = place.divided(atDistance: height / 2, from: .minYEdge)
                    cap.place = halves.slice
                    lower.place = halves.remainder
                    cap.frame = CGRect(x: place.minX + gap / 2, y: place.minY + gap / 2,
                                       width: width - gap, height: (height - gap) / 2 - 1)
                    lower.frame = cap.frame.offsetBy(dx: 0, dy: (height - gap) / 2 + 1)
                } else {
                    cap.frame = place.insetBy(dx: gap / 2, dy: gap / 2)
                    cap.place = index == 0 ? place.union(CGRect(x: area.minX, y: y, width: 0, height: height)) : place
                }
            }
            y += height
        }
    }

    private var area: CGRect { bounds.insetBy(dx: 4, dy: 2) }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { letGo() } else { haptics.prepare() }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            // The gaps between keys belong to them, and so does the edge, so no tap falls through.
            var point = touch.location(in: self)
            point.x = min(max(point.x, area.minX), area.maxX - 1)
            point.y = min(max(point.y, area.minY), area.maxY - 1)
            guard let cap = caps.first(where: { $0.place.contains(point) }) else { continue }
            fingers[touch] = cap
            haptics.impactOccurred()
        }
        haptics.prepare()
        report()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        touches.forEach { fingers[$0] = nil }
        report()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchesEnded(touches, with: event)
    }

    private func letGo() {
        guard !fingers.isEmpty else { return }
        fingers.removeAll()
        report()
    }

    private func report() {
        let held = Set(fingers.values.map(\.key.usage))
        caps.forEach { $0.held = fingers.values.contains($0) }
        let keys = HeldKeys(usages: held.filter { $0 != KeyboardKey.globe }.sorted(),
                            globe: held.contains(KeyboardKey.globe))
        onKeys?(keys)
        repeating?.invalidate()
        repeating = nil
        guard !held.isEmpty else { return }
        // Common modes, so nothing on the iPad's screen can hold the timer up.
        let timer = Timer(timeInterval: HeldKeys.repeatInterval, repeats: true) { [weak self] _ in self?.onKeys?(keys) }
        RunLoop.main.add(timer, forMode: .common)
        repeating = timer
    }
}

private final class KeyCap: UIView {
    let key: KeyboardKey
    /// The key's share of the keyboard, gaps included.
    var place = CGRect.zero
    private let main = UILabel()
    private let upper = UILabel()
    private let symbol = UIImageView()
    /// The light on the caps lock key.
    private let lamp = UIView()

    /// Whether the key's light is on, if it has one.
    var light: Bool? {
        didSet {
            lamp.isHidden = light == nil || key.usage != 0x39
            setNeedsLayout()
            lamp.backgroundColor = light == true ? .systemGreen : UIColor(white: 0.36, alpha: 1)
            if light == true, !lamp.isHidden { accessibilityTraits.insert(.selected) } else { accessibilityTraits.remove(.selected) }
        }
    }

    var held = false {
        didSet { if held != oldValue { backgroundColor = held ? Self.heldColor : color } }
    }

    private static let heldColor = UIColor(white: 0.45, alpha: 1)
    private var color: UIColor {
        if case .legend = key.caption { return UIColor(white: 0.22, alpha: 1) }
        return key.usage == 0x2C ? UIColor(white: 0.22, alpha: 1) : UIColor(white: 0.15, alpha: 1)
    }

    init(_ key: KeyboardKey, label: KeyboardLayout.Label?) {
        self.key = key
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = color
        layer.cornerRadius = 6
        layer.cornerCurve = .continuous
        for text in [main, upper] {
            text.textColor = .white
            text.textAlignment = .center
            text.adjustsFontSizeToFitWidth = true
            text.minimumScaleFactor = 0.5
            addSubview(text)
        }
        upper.textColor = UIColor(white: 1, alpha: 0.65)
        symbol.tintColor = .white
        symbol.contentMode = .center
        addSubview(symbol)
        lamp.isHidden = true
        lamp.layer.cornerRadius = 2.5
        addSubview(lamp)
        switch key.caption {
        case .legend:
            let plain = label?.plain ?? "", shifted = label?.shifted ?? ""
            if plain.uppercased() == shifted || shifted.isEmpty {
                // A letter, shown as keycaps do.
                main.text = plain.uppercased()
            } else {
                main.text = plain
                upper.text = shifted
            }
        case .text(let text):
            main.text = text
        case .symbol(let name):
            symbol.image = UIImage(systemName: name)
        }
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
        accessibilityLabel = key.name.isEmpty ? main.text : key.name
        accessibilityIdentifier = "key-\(key.usage)"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let height = min(bounds.height, 44)
        // A narrow key's symbol makes room for its light.
        symbol.frame = lamp.isHidden || bounds.width > 44 ? bounds : bounds.offsetBy(dx: 2, dy: 2)
        lamp.frame = CGRect(x: 5, y: 5, width: 5, height: 5)
        symbol.preferredSymbolConfiguration = UIImage.SymbolConfiguration(
            pointSize: key.usage >= 0x4F && key.usage <= 0x52 ? min(11, height * 0.5) : min(17, height * 0.42))
        if case .text = key.caption {
            main.font = .systemFont(ofSize: min(14, height * 0.45))
            main.frame = bounds.insetBy(dx: 2, dy: 0)
        } else if upper.text == nil {
            main.font = .systemFont(ofSize: min(21, height * 0.52))
            main.frame = bounds.insetBy(dx: 2, dy: 0)
        } else {
            upper.font = .systemFont(ofSize: min(14, height * 0.36))
            main.font = .systemFont(ofSize: min(17, height * 0.42))
            let halves = bounds.insetBy(dx: 2, dy: bounds.height * 0.08).divided(atDistance: bounds.height * 0.4, from: .minYEdge)
            upper.frame = halves.slice
            main.frame = halves.remainder
        }
    }
}

// MARK: - Trackpad

private struct TrackpadPane: UIViewRepresentable {
    let pointsPerInch: Double
    let onEvent: (TrackpadEvent) -> Void

    func makeUIView(context: Context) -> TrackpadView { TrackpadView() }

    func updateUIView(_ view: TrackpadView, context: Context) {
        view.pointsPerInch = pointsPerInch
        view.onEvent = onEvent
    }
}

/// Reads fingers the way a Mac's trackpad does. It works here rather than on the Mac so that a
/// slow link delays gestures but can't change what they are. With nothing to press down, a tap
/// clicks, and a tap followed by a touch that stays drags.
private final class TrackpadView: UIView {
    var pointsPerInch = 132.0
    var onEvent: ((TrackpadEvent) -> Void)?

    private enum Mode {
        case idle
        /// One finger that has not moved: a tap, or the start of a movement or drag.
        case resting
        case pointing, dragging
        /// Two fingers that have not moved: a right click, a scroll, or a pinch.
        case pair
        case scrolling, magnifying
        case triple
        case swiping(vertical: Bool)
        /// A gesture ended with fingers still down.
        case spent
    }

    private let surface = UIView()
    private var mode = Mode.idle {
        didSet {
            let pressed = if case .dragging = mode { true } else { false }
            surface.backgroundColor = pressed ? Self.pressedColor : Self.color
        }
    }
    private var fingers: [UITouch] = []
    private var starts: [UITouch: CGPoint] = [:]
    private var lasts: [UITouch: CGPoint] = [:]
    private var startedAt = 0.0
    private var lastTap: (at: TimeInterval, place: CGPoint)?
    /// This touch came right after a tap, so moving or holding it drags.
    private var mayDrag = false
    private var hold: DispatchWorkItem?
    /// Recent steps of a scroll or swipe, for the speed the fingers leave at.
    private var steps: [(at: TimeInterval, by: CGVector)] = []

    private static let color = UIColor(white: 0.15, alpha: 1)
    private static let pressedColor = UIColor(white: 0.21, alpha: 1)
    private static let tapTime = 0.25, doubleTapTime = 0.3

    /// Stands in for the click of a real trackpad: as a button goes down, and up after a drag.
    private let pressing = UIImpactFeedbackGenerator(style: .medium)
    private let releasing = UIImpactFeedbackGenerator(style: .light)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        surface.backgroundColor = Self.color
        surface.layer.cornerRadius = 10
        surface.layer.cornerCurve = .continuous
        surface.isUserInteractionEnabled = false
        addSubview(surface)
        isAccessibilityElement = true
        accessibilityIdentifier = "trackpad"
        accessibilityLabel = L10n.tr("ipad.trackpad")
        accessibilityTraits = .allowsDirectInteraction
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        surface.frame = bounds.insetBy(dx: 7, dy: 5)
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { cancel() }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let place = touch.location(in: self)
            if fingers.isEmpty {
                startedAt = touch.timestamp
                mayDrag = lastTap.map {
                    touch.timestamp - $0.at < Self.doubleTapTime && distance($0.place, place) < 60
                } ?? false
                mode = .resting
                onEvent?(.touched)
                pressing.prepare()
                if mayDrag { pressIfHeld() }
            }
            fingers.append(touch)
            lasts[touch] = place
        }
        // Gestures measure from where their last finger came down.
        for finger in fingers { starts[finger] = lasts[finger] }
        switch (mode, fingers.count) {
        case (.resting, 2), (.pointing, 2), (.spent, 2):
            hold?.cancel()
            mode = .pair
        case (.resting, 3...), (.pointing, 3...), (.pair, 3...):
            hold?.cancel()
            mode = .triple
        default:
            break
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let before = center(lasts), spreadBefore = spread(lasts)
        var fastest = CGVector.zero
        for touch in touches where lasts[touch] != nil {
            let place = touch.location(in: self), last = lasts[touch] ?? place
            let step = CGVector(dx: place.x - last.x, dy: place.y - last.y)
            if hypot(step.dx, step.dy) > hypot(fastest.dx, fastest.dy) { fastest = step }
            lasts[touch] = place
        }
        let now = center(lasts), start = center(starts)
        let travel = CGVector(dx: now.x - start.x, dy: now.y - start.y)
        let step = CGVector(dx: now.x - before.x, dy: now.y - before.y)
        let distance = hypot(travel.dx, travel.dy)

        switch mode {
        case .resting where distance > 3:
            hold?.cancel()
            if mayDrag {
                grab()
            } else {
                mode = .pointing
            }
            move(travel)
        case .spent where fingers.count == 1 && distance > 10:
            mode = .pointing
        case .pointing, .dragging:
            move(fastest)
        case .pair where fingers.count == 2:
            let opened = abs(spread(lasts) - spread(starts))
            if opened > 14, opened > distance {
                mode = .magnifying
                onEvent?(.magnify(0, phase: .began))
            } else if distance > 5 {
                mode = .scrolling
                steps = []
                scroll(travel, phase: .began, at: touches.first?.timestamp)
            }
        case .scrolling where fingers.count >= 2:
            scroll(step, phase: .changed, at: touches.first?.timestamp)
        case .magnifying where fingers.count >= 2:
            guard spreadBefore > 1 else { return }
            onEvent?(.magnify(spread(lasts) / spreadBefore - 1, phase: .changed))
        case .triple where distance > 12:
            let vertical = abs(travel.dy) > abs(travel.dx)
            mode = .swiping(vertical: vertical)
            steps = []
            record(step, at: touches.first?.timestamp)
            // The first report has to say which way: macOS ignores a swipe that starts at zero.
            onEvent?(.swipe(vertical: vertical, progress: progress(travel, vertical: vertical), phase: .began))
        case .swiping(let vertical) where fingers.count >= 3:
            record(step, at: touches.first?.timestamp)
            onEvent?(.swipe(vertical: vertical, progress: progress(travel, vertical: vertical), phase: .changed))
        default:
            break
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let now = touches.first?.timestamp ?? ProcessInfo.processInfo.systemUptime
        let last = center(lasts), start = center(starts)
        let swiped = CGVector(dx: last.x - start.x, dy: last.y - start.y)
        for touch in touches {
            fingers.removeAll { $0 == touch }
            lasts[touch] = nil
            starts[touch] = nil
        }
        hold?.cancel()
        let quick = now - startedAt < Self.tapTime
        switch mode {
        case .resting:
            if quick {
                click(1)
                lastTap = (now, last)
            }
        case .pair where fingers.isEmpty:
            if quick { click(2) }
        case .dragging where fingers.isEmpty:
            onEvent?(.buttons(0))
            releasing.impactOccurred()
        case .scrolling where fingers.count < 2:
            let speed = leavingSpeed(at: now)
            onEvent?(.scrollEnded(velocityX: speed.dx / pointsPerInch, velocityY: speed.dy / pointsPerInch))
            mode = .spent
        case .magnifying where fingers.count < 2:
            onEvent?(.magnify(0, phase: .ended))
            mode = .spent
        case .swiping(let vertical) where fingers.count < 3:
            onEvent?(.swipeEnded(vertical: vertical, progress: progress(swiped, vertical: vertical),
                                 velocity: progress(leavingSpeed(at: now), vertical: vertical)))
            mode = .spent
        default:
            break
        }
        for finger in fingers { starts[finger] = lasts[finger] }
        if fingers.isEmpty { mode = .idle }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        cancel()
    }

    /// Ends whatever is going on without a click.
    private func cancel() {
        hold?.cancel()
        switch mode {
        case .dragging: onEvent?(.buttons(0))
        case .scrolling: onEvent?(.scrollEnded(velocityX: 0, velocityY: 0))
        case .magnifying: onEvent?(.magnify(0, phase: .ended))
        case .swiping(let vertical): onEvent?(.swipeEnded(vertical: vertical, progress: 0, velocity: 0))
        default: break
        }
        fingers = []
        starts = [:]
        lasts = [:]
        mode = .idle
    }

    private func pressIfHeld() {
        let work = DispatchWorkItem { [weak self] in
            guard let self, case .resting = self.mode else { return }
            self.grab()
        }
        hold = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.tapTime, execute: work)
    }

    private func grab() {
        onEvent?(.grab)
        mode = .dragging
        pressing.impactOccurred()
        releasing.prepare()
    }

    private func click(_ button: Int) {
        onEvent?(.buttons(button))
        onEvent?(.buttons(0))
        pressing.impactOccurred()
    }

    private func move(_ step: CGVector) {
        onEvent?(.move(x: step.dx / pointsPerInch, y: step.dy / pointsPerInch))
    }

    private func scroll(_ step: CGVector, phase: GesturePhase, at time: TimeInterval?) {
        record(step, at: time)
        onEvent?(.scroll(x: step.dx / pointsPerInch, y: step.dy / pointsPerInch, phase: phase))
    }

    private func record(_ step: CGVector, at time: TimeInterval?) {
        steps.append((time ?? ProcessInfo.processInfo.systemUptime, step))
        if steps.count > 32 { steps.removeFirst() }
    }

    /// Points per second over the last moments, or none if the fingers had stopped.
    private func leavingSpeed(at now: TimeInterval) -> CGVector {
        let recent = steps.filter { now - $0.at < 0.08 }
        guard let first = recent.first, let last = recent.last, now - last.at < 0.05, recent.count > 1 else { return .zero }
        // The first step was made before its own time, so it does not count.
        let moved = recent.dropFirst().reduce(CGVector.zero) { CGVector(dx: $0.dx + $1.by.dx, dy: $0.dy + $1.by.dy) }
        let time = max(last.at - first.at, 0.008)
        return CGVector(dx: moved.dx / time, dy: moved.dy / time)
    }

    /// A full swipe is a good part of a hand's reach, whatever the trackpad's size. Up and right
    /// are positive, as macOS counts them.
    private func progress(_ travel: CGVector, vertical: Bool) -> Double {
        (vertical ? -travel.dy : travel.dx) / (pointsPerInch * 2.5)
    }

    private func center(_ places: [UITouch: CGPoint]) -> CGPoint {
        guard !places.isEmpty else { return .zero }
        let sum = places.values.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        return CGPoint(x: sum.x / CGFloat(places.count), y: sum.y / CGFloat(places.count))
    }

    /// How far apart two fingers are.
    private func spread(_ places: [UITouch: CGPoint]) -> CGFloat {
        guard fingers.count >= 2, let first = places[fingers[0]], let second = places[fingers[1]] else { return 0 }
        return distance(first, second)
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
}
