import AppKit
import SwiftUI

/// An SF Symbol, or a drawing of the same thing on a macOS that does not have it.
struct Symbol: View {
    let name: String
    var size: CGFloat?
    var weight = Font.Weight.regular

    var body: some View {
        if #available(macOS 11, *), NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil {
            if let size {
                Image(systemName: name).font(.system(size: size, weight: weight))
            } else {
                Image(systemName: name)
            }
        } else {
            Image(nsImage: DrawnSymbol.image(name, size: (size ?? 12) * 1.25)).renderingMode(.template)
        }
    }

    /// The same for AppKit's menus and menu bar.
    static func image(_ name: String, _ description: String? = nil) -> NSImage {
        if #available(macOS 11, *), let image = NSImage(systemSymbolName: name, accessibilityDescription: description) {
            return image
        }
        let image = DrawnSymbol.image(name, size: 17)
        image.accessibilityDescription = description
        return image
    }
}

/// `Label` with a symbol, which macOS 11 brought.
struct IconLabel: View {
    let title: Text
    let symbol: String

    init(_ title: LocalizedStringKey, symbol: String) {
        self.title = Text(title)
        self.symbol = symbol
    }

    @_disfavoredOverload
    init(_ title: String, symbol: String) {
        self.title = Text(title)
        self.symbol = symbol
    }

    var body: some View {
        if #available(macOS 11, *) {
            Label { title } icon: { Symbol(name: symbol) }
        } else {
            SideBySide(icon: Symbol(name: symbol).frame(width: 18), text: title)
        }
    }
}

/// `Label` before macOS 11. It is a view of its own because on Apple silicon, which starts at 11, the compiler
/// takes a branch for less as never run and builds what is in it from types that only the newest macOS has.
struct SideBySide<Icon: View, Words: View>: View {
    let icon: Icon
    let text: Words

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            icon
            text
        }
    }
}

/// WiredPad's own drawings of what it shows a symbol for, in a square of 24 points with its
/// origin at the top left.
enum DrawnSymbol {
    static func image(_ name: String, size: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            let scale = NSAffineTransform()
            scale.scale(by: rect.width / 24)
            scale.concat()
            NSColor.black.set()
            draw(name)
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func draw(_ name: String) {
        switch name {
        case "gearshape": gear()
        case "ipad.and.iphone":
            stroke { $0.appendRoundedRect(box(2, 3, 15, 18), xRadius: 2.5, yRadius: 2.5) }
            clear(box(11.4, 7.4, 13, 17))
            stroke { $0.appendRoundedRect(box(13.5, 9.5, 8, 12), xRadius: 2, yRadius: 2) }
        case "ipad.landscape", "ipad.landscape.badge.play":
            stroke { $0.appendRoundedRect(box(2, 4.5, 20, 15), xRadius: 2.5, yRadius: 2.5) }
            if name == "ipad.landscape" {
                line([(9, 16.6), (15, 16.6)])
            } else {
                fill { points([(9.8, 8.2), (9.8, 15.8), (16, 12)], in: $0); $0.close() }
            }
        case "checkmark.shield":
            stroke {
                $0.move(to: at(12, 2.5))
                $0.curve(to: at(20, 5.5), controlPoint1: at(14.5, 4.4), controlPoint2: at(17, 5.3))
                $0.curve(to: at(12, 21.5), controlPoint1: at(20.4, 13), controlPoint2: at(18, 18.6))
                $0.curve(to: at(4, 5.5), controlPoint1: at(6, 18.6), controlPoint2: at(3.6, 13))
                $0.curve(to: at(12, 2.5), controlPoint1: at(7, 5.3), controlPoint2: at(9.5, 4.4))
                $0.close()
            }
            line([(8.4, 12), (11, 14.8), (15.7, 8.8)])
        case "touchid":
            for radius in [3.0, 6.0, 9.0] { arc(12, 13, radius, from: 150, to: 390) }
            line([(12, 13), (12, 21)])
            line([(8.2, 16), (8.2, 19.5)])
            line([(15.8, 16), (15.8, 19.5)])
        case "faceid":
            for (x, y, dx, dy) in [(3.0, 3.0, 1.0, 1.0), (21, 3, -1, 1), (3, 21, 1, -1), (21, 21, -1, -1)] {
                line([(x + 5 * dx, y), (x, y), (x, y + 5 * dy)])
            }
            line([(8.5, 8.5), (8.5, 10.5)])
            line([(15.5, 8.5), (15.5, 10.5)])
            line([(12, 8.5), (12, 13), (11, 13)])
            arc(12, 13, 4, from: 40, to: 140)
        case "opticid":
            stroke {
                $0.move(to: at(2, 12))
                $0.curve(to: at(22, 12), controlPoint1: at(7, 4.5), controlPoint2: at(17, 4.5))
                $0.curve(to: at(2, 12), controlPoint1: at(17, 19.5), controlPoint2: at(7, 19.5))
                $0.close()
            }
            arc(12, 12, 3, from: 0, to: 360)
        case "waveform.path.ecg":
            line([(2, 13), (6.5, 13), (9, 4), (13.5, 20), (16.2, 10), (17.6, 13), (22, 13)])
        case "exclamationmark.triangle", "exclamationmark.triangle.fill":
            let triangle = NSBezierPath()
            points([(12, 3.4), (22, 20.6), (2, 20.6)], in: triangle)
            triangle.close()
            triangle.lineJoinStyle = .round
            triangle.lineWidth = 1.8
            triangle.stroke()
            if name.hasSuffix(".fill") {
                triangle.fill()
                NSGraphicsContext.current?.compositingOperation = .clear
            }
            line([(12, 9.5), (12, 14.4)])
            dot(12, 17.6)
            NSGraphicsContext.current?.compositingOperation = .sourceOver
        case "cable.connector":
            stroke { $0.appendRoundedRect(box(8.5, 2.5, 7, 5), xRadius: 1, yRadius: 1) }
            stroke { $0.appendRoundedRect(box(7, 7.5, 10, 8), xRadius: 2, yRadius: 2) }
            line([(12, 15.5), (12, 22)])
        case "network":
            stroke { $0.appendRoundedRect(box(8.5, 2.5, 7, 6), xRadius: 1.2, yRadius: 1.2) }
            stroke { $0.appendRoundedRect(box(2, 15.5, 7, 6), xRadius: 1.2, yRadius: 1.2) }
            stroke { $0.appendRoundedRect(box(15, 15.5, 7, 6), xRadius: 1.2, yRadius: 1.2) }
            line([(12, 8.5), (12, 12)])
            line([(5.5, 15.5), (5.5, 12), (18.5, 12), (18.5, 15.5)])
        case "wifi":
            for radius in [6.0, 10.5, 15.0] { arc(12, 19, radius, from: 225, to: 315) }
            dot(12, 18.6, 1.7)
        case "antenna.radiowaves.left.and.right":
            dot(12, 9.5, 1.9)
            line([(12, 11), (12, 21)])
            for radius in [5.0, 9.0] {
                arc(12, 9.5, radius, from: 135, to: 225)
                arc(12, 9.5, radius, from: -45, to: 45)
            }
        case "globe":
            arc(12, 12, 9.5, from: 0, to: 360)
            stroke { $0.appendOval(in: box(7.8, 2.5, 8.4, 19)) }
            line([(2.5, 12), (21.5, 12)])
        case "doc.on.doc":
            stroke { $0.appendRoundedRect(box(3, 2.5, 12, 15), xRadius: 2, yRadius: 2) }
            clear(box(7, 5, 16, 19))
            stroke { $0.appendRoundedRect(box(9, 7, 12, 15), xRadius: 2, yRadius: 2) }
        default: // "ellipsis"
            for x in [5.0, 12, 19] { dot(x, 12, 1.8) }
        }
    }

    private static func gear() {
        stroke { path in
            let teeth = 8
            for tooth in 0..<teeth {
                let middle = Double(tooth) * 360 / Double(teeth)
                for (offset, radius) in [(-15.0, 7.0), (-9, 9.8), (9, 9.8), (15, 7)] {
                    let angle = (middle + offset) * .pi / 180
                    let point = at(12 + radius * cos(angle), 12 + radius * sin(angle))
                    if path.isEmpty { path.move(to: point) } else { path.line(to: point) }
                }
            }
            path.close()
        }
        arc(12, 12, 3.2, from: 0, to: 360)
    }

    // MARK: The pen

    private static func at(_ x: Double, _ y: Double) -> NSPoint { NSPoint(x: x, y: y) }

    private static func box(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> NSRect {
        NSRect(x: x, y: y, width: width, height: height)
    }

    private static func points(_ list: [(Double, Double)], in path: NSBezierPath) {
        for (index, point) in list.enumerated() {
            if index == 0 { path.move(to: at(point.0, point.1)) } else { path.line(to: at(point.0, point.1)) }
        }
    }

    private static func stroke(_ make: (NSBezierPath) -> Void) {
        let path = NSBezierPath()
        make(path)
        path.lineWidth = 1.8
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
    }

    private static func fill(_ make: (NSBezierPath) -> Void) {
        let path = NSBezierPath()
        make(path)
        path.fill()
    }

    private static func line(_ list: [(Double, Double)]) {
        stroke { points(list, in: $0) }
    }

    /// Angles run clockwise from the right, as y grows downward.
    private static func arc(_ x: Double, _ y: Double, _ radius: Double, from start: Double, to end: Double) {
        stroke { $0.appendArc(withCenter: at(x, y), radius: radius, startAngle: start, endAngle: end) }
    }

    private static func dot(_ x: Double, _ y: Double, _ radius: Double = 1.2) {
        fill { $0.appendOval(in: box(x - radius, y - radius, radius * 2, radius * 2)) }
    }

    private static func clear(_ rect: NSRect) {
        NSGraphicsContext.current?.compositingOperation = .clear
        NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
        NSGraphicsContext.current?.compositingOperation = .sourceOver
    }
}
