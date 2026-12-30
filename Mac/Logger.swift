import Foundation
import os

/// Writes to the system's log as `os.Logger` does, which macOS 10.15 does not have, and stands in for
/// it in every file of the Mac app. Numbers show
/// as they are. Text has to say that it is public, so nothing private gets in unnoticed.
struct Logger {
    private let log: OSLog

    init(subsystem: String, category: String) {
        log = OSLog(subsystem: subsystem, category: category)
    }

    func debug(_ message: @autoclosure () -> LogMessage) { write(.debug, message) }
    func info(_ message: @autoclosure () -> LogMessage) { write(.info, message) }
    func error(_ message: @autoclosure () -> LogMessage) { write(.error, message) }

    private func write(_ type: OSLogType, _ message: () -> LogMessage) {
        guard log.isEnabled(type: type) else { return }
        os_log("%{public}@", log: log, type: type, message().text as NSString)
    }
}

struct LogMessage: ExpressibleByStringInterpolation {
    enum Privacy { case `public` }
    enum Format { case fixed(precision: Int) }

    let text: String

    init(stringLiteral value: String) { text = value }
    init(stringInterpolation: StringInterpolation) { text = stringInterpolation.text }

    struct StringInterpolation: StringInterpolationProtocol {
        fileprivate var text = ""

        init(literalCapacity: Int, interpolationCount: Int) { text.reserveCapacity(literalCapacity * 2) }

        mutating func appendLiteral(_ literal: String) { text += literal }

        mutating func appendInterpolation<Value>(_ value: Value, privacy: Privacy) { text += String(describing: value) }

        mutating func appendInterpolation<Number: Numeric>(_ value: Number) { text += String(describing: value) }

        mutating func appendInterpolation(_ value: Bool) { text += value ? "true" : "false" }

        mutating func appendInterpolation<Number: BinaryFloatingPoint>(_ value: Number, format: Format,
                                                                       privacy: Privacy = .public) {
            switch format {
            case .fixed(let precision): text += String(format: "%.\(precision)f", Double(value))
            }
        }
    }
}
