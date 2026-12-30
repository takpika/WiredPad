import Foundation

enum L10n {
    #if os(macOS)
    private static let older = if #available(macOS 13, *) { "" } else { ".macos12" }
    #endif

    static func tr(_ key: String, _ arguments: CVarArg...) -> String {
        #if os(macOS)
        // Some places in macOS had other names before.
        let format = NSLocalizedString(key + older, value: NSLocalizedString(key, comment: ""), comment: "")
        #else
        let format = NSLocalizedString(key, comment: "")
        #endif
        return String(format: format, locale: nil, arguments: arguments)
    }
}
