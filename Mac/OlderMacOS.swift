import AppKit
import Combine
import ServiceManagement
import SwiftUI

// What the app shows, on versions of macOS that lack parts of SwiftUI.

extension View {
    @ViewBuilder func secondaryColor() -> some View {
        if #available(macOS 12, *) { foregroundStyle(.secondary) } else { foregroundColor(.secondary) }
    }

    /// Digits of one width, so that figures do not move as they change.
    @ViewBuilder func digits() -> some View {
        if #available(macOS 12, *) { monospacedDigit() } else { font(Font.body.monospacedDigit()) }
    }

    /// Text that can be selected and copied, from macOS 12.
    @ViewBuilder func selectable() -> some View {
        if #available(macOS 12, *) { textSelection(.enabled) } else { self }
    }

    @ViewBuilder func tip(_ text: String) -> some View {
        if #available(macOS 11, *) { help(text) } else { background(ToolTip(text: text)) }
    }

    /// The line under a switch's name. From macOS 13 the form makes it small by itself.
    @ViewBuilder func switchNote() -> some View {
        if #available(macOS 13, *) { self } else { font(.caption).secondaryColor() }
    }

    /// The window's title. Before macOS 13 `SettingsWindow` gives it.
    @ViewBuilder func paneTitle(_ title: LocalizedStringKey) -> some View {
        if #available(macOS 13, *) { navigationTitle(title) } else { self }
    }

    /// `task`, which macOS 12 brought: runs while the view is shown, and anew for another ID.
    @ViewBuilder func whileShown<ID: Equatable>(_ id: ID, _ action: @escaping () async -> Void) -> some View {
        if #available(macOS 12, *) { task(id: id) { await action() } } else { modifier(WhileShown(id: id, action: action)) }
    }

    func whileShown(_ action: @escaping () async -> Void) -> some View { whileShown(0, action) }
}

private struct WhileShown<ID: Equatable>: ViewModifier {
    let id: ID
    let action: () async -> Void
    @State private var running: (id: ID, task: Task<Void, Never>)?

    func body(content: Content) -> some View {
        content
            .onAppear { start() }
            .onDisappear {
                running?.task.cancel()
                running = nil
            }
            .onReceive(Just(id)) { new in
                if let running, running.id != new { start() }
            }
    }

    private func start() {
        running?.task.cancel()
        running = (id, Task { @MainActor in await action() })
    }
}

private struct ToolTip: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { view.toolTip = text }
}

/// The button that Return presses.
struct DefaultButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        if #available(macOS 11, *) {
            Button(title, action: action).keyboardShortcut(.defaultAction)
        } else {
            AppKitButton(title: title, action: action).fixedSize()
        }
    }

    private struct AppKitButton: NSViewRepresentable {
        let title: String
        let action: () -> Void

        final class Coordinator: NSObject {
            var action: () -> Void = {}
            @objc func press() { action() }
        }

        func makeCoordinator() -> Coordinator { Coordinator() }

        func makeNSView(context: Context) -> NSButton {
            let button = NSButton(title: title, target: context.coordinator, action: #selector(Coordinator.press))
            button.keyEquivalent = "\r"
            return button
        }

        func updateNSView(_ button: NSButton, context: Context) {
            button.title = title
            context.coordinator.action = action
        }
    }
}

/// `LabeledContent`, which macOS 13 brought.
struct LabeledRow<Label: View, Content: View>: View {
    @ViewBuilder let content: () -> Content
    @ViewBuilder let label: () -> Label

    var body: some View {
        if #available(macOS 13, *) {
            LabeledContent(content: content, label: label)
        } else {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) { label() }
                Spacer(minLength: 0)
                content()
            }
        }
    }
}

extension LabeledRow where Label == Text {
    init(_ title: LocalizedStringKey, @ViewBuilder content: @escaping () -> Content) {
        self.init(content: content, label: { Text(title) })
    }

    @_disfavoredOverload
    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.init(content: content, label: { Text(title) })
    }
}

/// A form in groups, as System Settings has them. Before macOS 13 there is no such form, so it is a
/// column of boxes.
struct GroupedForm<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(macOS 13, *) {
            Form { content() }.formStyle(.grouped)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) { content() }
                    .toggleStyle(SwitchAtTheEnd())
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

private struct SwitchAtTheEnd: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) { configuration.label }
            Spacer(minLength: 0)
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch).labelsHidden()
        }
    }
}

/// A section of a `GroupedForm`.
struct FormSection<Header: View, Content: View, Footer: View>: View {
    let content: () -> Content
    let header: () -> Header
    let footer: () -> Footer

    init(@ViewBuilder content: @escaping () -> Content, @ViewBuilder header: @escaping () -> Header,
         @ViewBuilder footer: @escaping () -> Footer) {
        self.content = content
        self.header = header
        self.footer = footer
    }

    var body: some View {
        if #available(macOS 13, *) {
            Section(content: content, header: header, footer: footer)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                header().font(.headline)
                VStack(alignment: .leading, spacing: 12) { content() }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
                footer().font(.caption).secondaryColor()
            }
        }
    }
}

extension FormSection where Header == EmptyView, Footer == EmptyView {
    init(@ViewBuilder content: @escaping () -> Content) {
        self.init(content: content, header: { EmptyView() }, footer: { EmptyView() })
    }
}

extension FormSection where Footer == EmptyView {
    init(@ViewBuilder content: @escaping () -> Content, @ViewBuilder header: @escaping () -> Header) {
        self.init(content: content, header: header, footer: { EmptyView() })
    }
}

extension FormSection where Header == EmptyView {
    init(@ViewBuilder content: @escaping () -> Content, @ViewBuilder footer: @escaping () -> Footer) {
        self.init(content: content, header: { EmptyView() }, footer: footer)
    }
}

/// A sidebar beside what it chooses.
struct SidebarSplit<Sidebar: View, Detail: View>: View {
    @ViewBuilder let sidebar: () -> Sidebar
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        if #available(macOS 13, *) {
            NavigationSplitView {
                sidebar()
                    .navigationSplitViewColumnWidth(190)
                    .modifier(WithoutSidebarToggle())
            } detail: {
                detail()
            }
        } else {
            HStack(spacing: 0) {
                sidebar().listStyle(.sidebar).frame(width: 190)
                Divider()
                detail().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

enum SidebarSplitWidth {
    /// The boxes of a macOS before 13 leave less of the window to what is in them.
    static var window: CGFloat {
        if #available(macOS 13, *) { return 720 }
        return 760
    }
}

private struct WithoutSidebarToggle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 14, *) {
            content.toolbar(removing: .sidebarToggle)
        } else if #available(macOS 13, *) {
            // The button is all there is in it.
            content.toolbar(.hidden, for: .windowToolbar)
        } else {
            content
        }
    }
}

/// Opening WiredPad at login.
enum LoginItem {
    enum State { case on, off, awaitingApproval }

    static var state: State {
        if #available(macOS 13, *) {
            switch SMAppService.mainApp.status {
            case .enabled: return .on
            case .requiresApproval: return .awaitingApproval
            default: return .off
            }
        }
        return WiredPadOpensAtLogin() ? .on : .off
    }

    static func set(_ on: Bool) throws {
        if #available(macOS 13, *) {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } else {
            WiredPadSetOpensAtLogin(on)
        }
    }

    static func openSettings() {
        if #available(macOS 13, *) { SMAppService.openSystemSettingsLoginItems() }
    }
}
