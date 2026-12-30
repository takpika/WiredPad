import AppKit
import Combine
import SwiftUI

/// The app before macOS 13, where SwiftUI has no menu bar item, and before 11 no apps at all.
enum OlderApp {
    @MainActor static func run() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.mainMenu = menu()
        withExtendedLifetime(delegate) { app.run() }
    }

    /// Never seen, as the app has no menu bar of its own, but it gives the windows their shortcuts.
    @MainActor private static func menu() -> NSMenu {
        let menu = NSMenu()
        for items in [
            [(L10n.tr("mac.menu.settings"), #selector(AppDelegate.showSettings), ","),
             (L10n.tr("mac.menu.quit"), #selector(NSApplication.terminate), "q")],
            [("Cut", #selector(NSText.cut), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
             ("Paste", #selector(NSText.paste), "v"), ("Select All", #selector(NSText.selectAll), "a")],
            [("Close", #selector(NSWindow.performClose), "w"), ("Minimize", #selector(NSWindow.performMiniaturize), "m")]
        ] {
            let submenu = NSMenu()
            for (title, action, key) in items { submenu.addItem(withTitle: title, action: action, keyEquivalent: key) }
            menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = submenu
        }
        return menu
    }
}

/// The settings' window, titled with the pane it shows.
final class SettingsWindow {
    private let window: ViewWindow<SettingsView>
    private var watching: AnyCancellable?

    init(_ delegate: AppDelegate) {
        window = ViewWindow {
            SettingsView(model: delegate.model, driver: delegate.driver, permissions: delegate.permissions)
        }
        window.window.setFrameAutosaveName("WiredPad.settings")
        watching = SettingsPane.shared.$pane.sink { [window] in window.window.title = L10n.tr($0.titleKey) }
    }

    func show() { window.show() }
}

/// The menu bar item, with what `StatusMenu` shows.
final class StatusItem: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let delegate: AppDelegate
    private var watching: Set<AnyCancellable> = []
    private var actions: [() -> Void] = []
    private var shown: String?

    init(_ delegate: AppDelegate) {
        self.delegate = delegate
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        delegate.model.objectWillChange
            .merge(with: delegate.driver.objectWillChange, delegate.permissions.objectWillChange)
            // Each says so before it changes.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateIcon() }
            .store(in: &watching)
        updateIcon()
    }

    private func updateIcon() {
        let symbol = statusSymbol(model: delegate.model, driver: delegate.driver, permissions: delegate.permissions)
        guard symbol != shown else { return }
        shown = symbol
        item.button?.image = Symbol.image(symbol, "WiredPad")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let model = delegate.model
        menu.removeAllItems()
        actions = []
        if missingRequiredPermission(driver: delegate.driver, permissions: delegate.permissions) {
            add(L10n.tr("mac.menu.permissions"), to: menu, warning: true) { [delegate] in
                SettingsPane.shared.pane = .permissions
                delegate.openSettings?()
                NSApp.comeForward()
            }
            menu.addItem(.separator())
        }
        add(L10n.tr(model.running ? "mac.state.connected"
                    : model.connecting ? "mac.state.connecting" : "mac.state.disconnected"), to: menu)
        if model.running, let summary = model.displaySummary {
            add(summary, to: menu)
            add(model.routeDescription, to: menu)
        } else if !model.running {
            add(model.status, to: menu)
        }
        if model.hidError != nil { add(L10n.tr("mac.error.hid"), to: menu, warning: true) }
        if model.volumeError != nil { add(L10n.tr("mac.error.volume"), to: menu, warning: true) }

        menu.addItem(.separator())
        let on = model.running || model.connecting
        add(L10n.tr("mac.menu.use", model.deviceNoun), to: menu) { on ? model.stop() : model.start() }
            .state = on ? .on : .off
        if model.running, model.deviceShowsDeck {
            let choices = NSMenu()
            choices.autoenablesItems = false
            for choice in Deck.Arrangement.allCases {
                add(L10n.tr("mac.menu.deck.\(choice.rawValue)"), to: choices) { model.deckArrangement = choice }
                    .state = model.deckArrangement == choice ? .on : .off
            }
            let deck = NSMenuItem(title: L10n.tr("mac.menu.deck"), action: nil, keyEquivalent: "")
            deck.submenu = choices
            menu.addItem(deck)
        }

        let unpaired = model.unpairedPads
        if !unpaired.isEmpty {
            menu.addItem(.separator())
            add(L10n.tr("mac.menu.nearby"), to: menu)
            for pad in unpaired { add(L10n.tr("mac.menu.pair", pad.name), to: menu) { model.pair(with: pad) } }
        }

        menu.addItem(.separator())
        add(L10n.tr("mac.menu.settings"), to: menu, key: ",") { [delegate] in
            delegate.openSettings?()
            NSApp.comeForward()
        }
        add(L10n.tr("mac.menu.about"), to: menu) {
            NSApp.orderFrontStandardAboutPanel(nil)
            NSApp.comeForward()
        }
        add(L10n.tr("mac.menu.quit"), to: menu, key: "q") { NSApp.terminate(nil) }
    }

    /// An item without an action only tells something.
    @discardableResult
    private func add(_ title: String, to menu: NSMenu, warning: Bool = false, key: String = "",
                     action: (() -> Void)? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action == nil ? nil : #selector(choose), keyEquivalent: key)
        item.target = self
        item.tag = actions.count
        item.isEnabled = action != nil
        if warning { item.image = Symbol.image("exclamationmark.triangle") }
        actions.append(action ?? {})
        menu.addItem(item)
        return item
    }

    @objc private func choose(_ item: NSMenuItem) {
        guard actions.indices.contains(item.tag) else { return }
        actions[item.tag]()
    }
}
