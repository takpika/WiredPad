import SwiftUI
import os

// What the app shows, on versions of iOS that lack parts of SwiftUI. These return from
// `if #available` rather than build views in it, so that a newer iOS gets the very view it would
// without them, with nothing around it.

extension View {
    /// Hides the bar at the bottom. The devices that go no further than iOS 15 have none.
    func hidingSystemOverlays() -> some View {
        if #available(iOS 16.0, *) { return persistentSystemOverlays(.hidden) }
        return self
    }

    func onNew<Value: Equatable>(_ value: Value, _ action: @escaping (Value) -> Void) -> some View {
        if #available(iOS 17.0, *) { return onChange(of: value) { _, new in action(new) } }
        return onChange(of: value, perform: action)
    }

    /// Scrolls only what does not fit, from iOS 16.4.
    func scrollingOnlyIfNeeded() -> some View {
        if #available(iOS 16.4, *) { return scrollBounceBehavior(.basedOnSize) }
        return self
    }

    /// A symbol that pulses, from iOS 17.
    func pulsing() -> some View {
        if #available(iOS 17.0, *) { return symbolEffect(.pulse) }
        return self
    }
}

/// Views below each other, or side by side. They stay the same views when that changes, which it
/// only does on an iPhone that folds.
func halves<Content: View>(sideBySide: Bool, @ViewBuilder content: () -> Content) -> some View {
    if #available(iOS 16.0, *) {
        let stack = sideBySide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return stack(content)
    }
    return VStack(spacing: 0, content: content)
}

func navigation<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    if #available(iOS 16.0, *) { return NavigationStack(root: content) }
    return NavigationView(content: content).navigationViewStyle(.stack)
}

extension Image {
    static var macAndDevice: Image {
        if #available(iOS 16.1, *) { Image(systemName: "macbook.and.ipad") } else { Image(systemName: "laptopcomputer") }
    }
}

/// `OSAllocatedUnfairLock`, which iOS 16 brought. The audio thread takes it.
final class UnfairLock {
    private let lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)

    init() { lock.initialize(to: os_unfair_lock()) }

    deinit { lock.deallocate() }

    func withLock<Result>(_ body: () throws -> Result) rethrows -> Result {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return try body()
    }
}
