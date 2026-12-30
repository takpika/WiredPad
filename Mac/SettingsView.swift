import CryptoKit
import SwiftUI

/// The settings window, built like System Settings and Xcode's: a sidebar of panes, and
/// grouped sections in each. The General pane starts like System Settings' Displays, with the
/// Mac and the device side by side.
struct SettingsView: View {
    @ObservedObject var model: MacSession
    @ObservedObject var driver: DriverExtensionController
    @ObservedObject var permissions: Permissions

    enum Pane: String, CaseIterable, Identifiable {
        case general, devices, permissions, signing, diagnostics
        var id: Self { self }

        var title: LocalizedStringKey { LocalizedStringKey(titleKey) }

        var titleKey: String {
            switch self {
            case .general: return "mac.tab.general"
            case .devices: return "mac.tab.pairing"
            case .permissions: return "mac.tab.permissions"
            case .signing: return "mac.tab.signing"
            case .diagnostics: return "mac.diagnostics.title"
            }
        }
    }

    @ObservedObject private var choice = SettingsPane.shared
    /// Watched by the figures that show them, not here.
    @State private var pictures = DesktopPictures()

    var body: some View {
        SidebarSplit {
            List(Pane.allCases, selection: Binding(get: { choice.pane }, set: { if let new = $0 { choice.pane = new } })) {
                IconLabel($0.title, symbol: symbol($0))
            }
        } detail: {
            Group {
                switch choice.pane {
                case .general: GeneralPane(model: model, driver: driver)
                case .devices: DevicesPane(model: model)
                case .permissions: PermissionsPane(model: model, permissions: permissions, driver: driver)
                case .signing: SigningPane(model: model)
                case .diagnostics: DiagnosticsPane(model: model)
                }
            }
            .paneTitle(choice.pane.title)
        }
        .frame(width: SidebarSplitWidth.window, height: 480)
        .environmentObject(pictures)
        .whileShown(model.displayID) { await pictures.load(deviceDisplay: model.displayID) }
        // sudo is set up from a terminal, so look again on coming back from one.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshSigning()
        }
    }

    private func symbol(_ pane: Pane) -> String {
        switch pane {
        case .general: return "gearshape"
        case .devices: return "ipad.and.iphone"
        case .permissions: return "checkmark.shield"
        case .signing: return model.biometrySymbol
        case .diagnostics: return "waveform.path.ecg"
        }
    }
}

/// The pane that Settings show. They open on the one used last, as the guidelines ask.
final class SettingsPane: ObservableObject {
    static let shared = SettingsPane()

    @Published var pane = UserDefaults.standard.string(forKey: "WiredPad.settingsPane")
        .flatMap(SettingsView.Pane.init) ?? .general {
        didSet { UserDefaults.standard.set(pane.rawValue, forKey: "WiredPad.settingsPane") }
    }
}

/// A pane's grouped form.
private struct Pane<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        GroupedForm(content: content)
    }
}

/// The top of a pane other than General: its symbol, its name and one line about it, as at the
/// top of System Settings' panes.
private struct PaneHeader: View {
    let symbol: String
    let title: LocalizedStringKey
    let detail: LocalizedStringKey

    var body: some View {
        FormSection {
            HStack(spacing: 14) {
                Symbol(name: symbol, size: 26)
                    .foregroundColor(.accentColor)
                    .frame(width: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(detail).font(.callout).secondaryColor()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 6)
        }
    }
}

// MARK: - General

private struct GeneralPane: View {
    @ObservedObject var model: MacSession
    @ObservedObject var driver: DriverExtensionController

    var body: some View {
        Pane {
            FormSection {
                Stage(model: model) {
                    LinkIndicator(status: model.route, running: model.running, path: model.path)
                } deviceDetail: {
                    StatusLine(on: model.running,
                               text: model.running ? "mac.state.connected"
                                   : model.connecting ? "mac.state.connecting" : "mac.state.disconnected")
                }
                .tip(model.status)
            }

            if model.running {
                FormSection {
                    ForEach(Array(specs.enumerated()), id: \.offset) { _, spec in
                        LabeledRow(spec.0) { Text(spec.1).digits() }
                    }
                }
            } else {
                FormSection {
                    Text(L10n.tr("mac.permission.note", model.deviceNoun))
                        .secondaryColor()
                }
            }

            if let hidError = model.hidError { problem("mac.error.hid", hidError) }
            if let volumeError = model.volumeError { problem("mac.error.volume", volumeError) }

            // Only a device that can show HDR is offered it.
            if model.deviceSupportsHDR {
                FormSection {
                    Toggle(isOn: $model.hdrEnabled) {
                        Text("mac.hdr.toggle")
                        Text("mac.hdr.note").switchNote()
                    }
                }
            }
        }
    }

    /// The display's size, rate and codec, and the link, as rows.
    private var specs: [(LocalizedStringKey, String)] {
        let parts = model.displaySummary?.components(separatedBy: " · ") ?? []
        var rows: [(LocalizedStringKey, String)] = []
        if parts.count >= 3 {
            rows.append(("mac.spec.resolution", parts[0]))
            rows.append(("mac.spec.refresh", parts[1]))
            rows.append(("mac.spec.codec", parts[2...].joined(separator: " ")))
        }
        return rows
    }

    private func problem(_ title: LocalizedStringKey, _ detail: String) -> some View {
        FormSection {
            let icon = Symbol(name: "exclamationmark.triangle.fill").foregroundColor(.yellow)
            if #available(macOS 11, *) {
                Label {
                    Text(title)
                    Text(detail).selectable()
                } icon: { icon }
            } else {
                SideBySide(icon: icon, text: Text(title) + Text("\n") + Text(detail))
            }
        }
    }
}

/// The top of every pane: the Mac, the pane's subject in the middle, and the device, each
/// showing its own desktop picture, like the arrangement in System Settings' Displays. See
/// docs/design.md.
private struct Stage<Middle: View, Detail: View, Device: View>: View {
    @ObservedObject var model: MacSession
    @EnvironmentObject private var pictures: DesktopPictures
    var macDetail: Text = Text("mac.arrangement.this")
    @ViewBuilder let middle: () -> Middle
    @ViewBuilder let deviceDetail: () -> Detail
    @ViewBuilder let device: () -> Device

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 8) {
                LaptopFigure(image: pictures.mac.map { Image(nsImage: $0) })
                Text(Host.current().localizedName ?? "Mac").font(.headline).lineLimit(1)
                macDetail.font(.caption.monospacedDigit()).secondaryColor()
            }
            .frame(minWidth: 180)
            middle()
                .padding(.top, 30)
            VStack(spacing: 8) {
                device()
                deviceDetail()
                    .font(.caption.monospacedDigit())
                    .secondaryColor()
            }
            .frame(minWidth: 150)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
    }
}

extension Stage where Device == AnyView {
    /// The connected device, or the last one, showing its desktop picture.
    init(model: MacSession, macDetail: Text = Text("mac.arrangement.this"),
         @ViewBuilder middle: @escaping () -> Middle, @ViewBuilder deviceDetail: @escaping () -> Detail) {
        self.model = model
        self.macDetail = macDetail
        self.middle = middle
        self.deviceDetail = deviceDetail
        self.device = {
            AnyView(DeviceFigure(model: model))
        }
    }
}

/// The current device with its name.
private struct DeviceFigure: View {
    @ObservedObject var model: MacSession
    @EnvironmentObject private var pictures: DesktopPictures

    var body: some View {
        VStack(spacing: 8) {
            TabletFigure(image: pictures.device.map { Image(nsImage: $0) }, portrait: pictures.devicePortrait,
                         phone: model.deviceNoun == "iPhone", active: model.running)
                .frame(height: 113, alignment: .bottom)
            Text(model.deviceNoun).font(.headline)
        }
    }
}

/// A dot and a short state, under a figure.
private struct StatusLine: View {
    let on: Bool
    let text: LocalizedStringKey

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(on ? Color.green : Color.secondary).frame(width: 6, height: 6)
            Text(text)
        }
    }
}

/// The middle of the stage: a symbol on a line between the two devices, a title, and smaller
/// lines beneath. Accent when active, gray otherwise.
private struct Connector<Footer: View>: View {
    let symbol: String
    let active: Bool
    let title: String
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                line
                Symbol(name: symbol, size: 18, weight: .medium)
                    .foregroundColor(active ? .accentColor : .secondary)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(active ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.12)))
                line
            }
            Text(title)
                .font(.callout.weight(.semibold).monospacedDigit())
            footer()
                .font(.caption.monospacedDigit())
                .secondaryColor()
        }
        .frame(width: 170)
    }

    private var line: some View {
        Capsule()
            .fill(active ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.25))
            .frame(width: 44, height: 2)
    }
}

/// Each screen's desktop picture, as Displays shows them, rather than what is on it.
@MainActor
private final class DesktopPictures: ObservableObject {
    @Published var mac: NSImage?
    @Published var device: NSImage?
    @Published var devicePortrait = false

    func load(deviceDisplay: CGDirectDisplayID) async {
        let screens = NSScreen.screens
        let deviceScreen = screens.first { $0.displayID == deviceDisplay }
        let macScreen = screens.first { CGDisplayIsBuiltin($0.displayID) != 0 } ?? NSScreen.main
        devicePortrait = deviceScreen.map { $0.frame.height > $0.frame.width } ?? false
        mac = await Self.picture(macScreen)
        // Keep the last device's picture while none is connected.
        if let picture = await Self.picture(deviceScreen) { device = picture }
    }

    private static func picture(_ screen: NSScreen?) async -> NSImage? {
        guard let screen, let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return nil }
        // Only as large as the figures show it: a desktop picture is large, and the whole of it would be
        // decoded again each time the figure is drawn.
        let picture = await Task.detached { () -> CGImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 640
            ] as CFDictionary)
        }.value
        return picture.map { NSImage(cgImage: $0, size: .zero) }
    }
}

/// Which link the video takes: the cable for USB, the waves for Wi‑Fi, and the link standing
/// by, smaller, beneath.
private struct LinkIndicator: View {
    let status: WireSession.LinkStatus
    let running: Bool
    /// The network path of a rank; none for USB.
    let path: (Int) -> NetworkPath?

    var body: some View {
        let primary = running ? status.primaryRank : nil
        Connector(symbol: primary.map(symbol) ?? "ellipsis", active: primary != nil,
                  title: primary.map(name) ?? "") {
            ForEach(running ? status.ranks.filter { $0 != primary } : [], id: \.self) { rank in
                IconLabel(L10n.tr("mac.link.standby", name(rank)), symbol: symbol(rank))
            }
        }
    }

    private func symbol(_ rank: Int) -> String {
        switch path(rank) {
        case nil: return "cable.connector"
        case .wiredLAN: return "network"
        case .peerToPeer, .wifiAware: return "antenna.radiowaves.left.and.right"
        case .wifiLAN: return "wifi"
        case .remote: return "globe"
        }
    }

    private func name(_ rank: Int) -> String {
        path(rank).map { L10n.tr("mac.path.\(String(describing: $0))") } ?? L10n.tr("mac.route.usb")
    }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}

private struct LaptopFigure: View {
    let image: Image?

    var body: some View {
        VStack(spacing: 0) {
            screen
                .frame(width: 150, height: 97)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(white: 0.1)))
            LaptopBase()
                .fill(LinearGradient(colors: [Color(white: 0.78), Color(white: 0.6)], startPoint: .top, endPoint: .bottom))
                .frame(width: 176, height: 6)
        }
    }

    @ViewBuilder private var screen: some View {
        if let image {
            image.resizable().aspectRatio(contentMode: .fill)
        } else {
            Color(white: 0.25)
        }
    }
}

/// The front edge of a laptop, round at its lower corners.
private struct LaptopBase: Shape {
    func path(in rect: CGRect) -> Path {
        if #available(macOS 13, *) {
            return UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4, style: .continuous).path(in: rect)
        }
        // The upper half of a taller shape is left out.
        var tall = rect
        tall.origin.y -= 8
        tall.size.height += 8
        return Path(roundedRect: tall, cornerRadius: 4, style: .continuous)
    }
}

private struct TabletFigure: View {
    let image: Image?
    let portrait: Bool
    let phone: Bool
    let active: Bool

    private var size: CGSize {
        let long: CGFloat = phone ? 112 : 128, short: CGFloat = phone ? 54 : 96
        return portrait ? CGSize(width: short, height: long) : CGSize(width: long, height: short)
    }

    var body: some View {
        Group {
            if let image, active {
                image.resizable().aspectRatio(contentMode: .fill)
            } else {
                Color(white: 0.18)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: phone ? 9 : 6, style: .continuous))
        .padding(phone ? 4 : 6)
        .background(RoundedRectangle(cornerRadius: phone ? 13 : 12, style: .continuous).fill(Color(white: 0.1)))
        .opacity(active ? 1 : 0.55)
        .animation(.default, value: portrait)
    }
}

// MARK: - Devices

private struct DevicesPane: View {
    @ObservedObject var model: MacSession

    var body: some View {
        Pane {
            PaneHeader(symbol: "ipad.and.iphone", title: "mac.tab.pairing", detail: "mac.header.devices")
            FormSection {
                if model.pairedPads.isEmpty {
                    Text("mac.pair.none").secondaryColor()
                }
                ForEach(model.pairedPads) { pad in
                    LabeledRow {
                        Button("mac.pair.forget") { model.forget(pad) }
                    } label: {
                        IconLabel(pad.name, symbol: "ipad.and.iphone")
                    }
                }
            } header: {
                Text("mac.pair.section")
            }
        }
    }
}

// MARK: - SSH and sudo

private struct SigningPane: View {
    @ObservedObject var model: MacSession

    var body: some View {
        Pane {
            PaneHeader(symbol: model.biometrySymbol, title: "mac.tab.signing",
                       detail: LocalizedStringKey(L10n.tr("mac.header.signing", model.deviceNoun, model.biometryName)))
            FormSection {
                if let setup = model.signingSetup {
                    LabeledRow(L10n.tr("mac.signing.key", setup.deviceName)) {
                        Button("mac.signing.forget") { model.forgetSigning() }
                    }
                } else {
                    LabeledRow(L10n.tr("mac.signing.none", model.deviceNoun, model.biometryName)) {
                        Button("mac.signing.setup") { model.setUpSigning() }
                            .disabled(!model.running)
                    }
                }
            } footer: {
                if !model.signingStatus.isEmpty { Text(model.signingStatus) }
            }

            if let setup = model.signingSetup {
                FormSection {
                    Toggle(isOn: Binding(get: { model.sshEnabled }, set: { model.setSSH($0) })) {
                        Text("mac.signing.ssh.title")
                        Text("mac.signing.ssh.note").switchNote()
                    }
                    LabeledRow("mac.signing.fingerprint") {
                        HStack(spacing: 8) {
                            Text(Self.fingerprint(setup.ssh))
                                .font(.system(.callout, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .selectable()
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(
                                    SSHKey.publicKeyLine(setup.ssh) + " WiredPad \(setup.deviceName)", forType: .string)
                            } label: {
                                Symbol(name: "doc.on.doc")
                            }
                            .buttonStyle(.borderless)
                            .tip(L10n.tr("mac.signing.copy"))
                        }
                    }
                } header: {
                    Text("SSH")
                }
            }

            FormSection {
                LabeledRow {
                    if SudoSetup.isSupported,
                       let command = model.sudoState == .on ? SudoSetup.uninstallCommand : SudoSetup.installCommand {
                        Button(model.sudoState == .on ? "mac.signing.sudo.copyoff" : "mac.signing.sudo.copyon") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(command, forType: .string)
                            model.copiedSudoCommand()
                        }
                    }
                } label: {
                    Text(model.sudoState == .on ? "mac.signing.sudo.on"
                         : model.sudoState == .stale ? "mac.signing.sudo.stale" : "mac.signing.sudo.off")
                    Text(SudoSetup.isSupported ? L10n.tr("mac.signing.sudo.note", model.deviceNoun, model.biometryName)
                         : L10n.tr("mac.signing.sudo.macos14"))
                }
            } header: {
                Text("sudo")
            }
        }
    }

    /// The key's fingerprint as `ssh-keygen -l` prints it.
    static func fingerprint(_ publicKey: Data) -> String {
        let digest = SHA256.hash(data: SSHKey.blob(publicKey))
        return "SHA256:" + Data(digest).base64EncodedString().trimmingCharacters(in: CharacterSet(charactersIn: "="))
    }
}

// MARK: - Permissions

/// What macOS has allowed WiredPad, to check at any time, and the way to allow what is missing.
private struct PermissionsPane: View {
    @ObservedObject var model: MacSession
    let permissions: Permissions
    let driver: DriverExtensionController

    var body: some View {
        Pane {
            PaneHeader(symbol: "checkmark.shield", title: "mac.tab.permissions", detail: "mac.header.permissions")
            PermissionSections(permissions: permissions, driver: driver, deviceNoun: model.deviceNoun)
            FormSection {
                LabeledRow {
                    Button("mac.permissions.setup.open") {
                        AppDelegate.current?.openSetup()
                        NSApp.comeForward()
                    }
                } label: {
                    Text("mac.permissions.setup")
                }
            }
        }
        .modifier(RefreshingPermissions(permissions: permissions, driver: driver))
    }
}

// MARK: - Diagnostics

/// The figures that change every second. Only this section watches them, so the rest of the
/// window is not drawn again each second.
private struct StatsSection: View {
    @ObservedObject var stats: SessionStats
    let deviceNoun: String

    var body: some View {
        FormSection {
            LabeledRow("mac.stat.encode") {
                Text(stats.macReport.map {
                    String(format: "%d fps · %.1f ms · %d Mbps", $0.frames, $0.averageProcessingMS, $0.bitRate / 1_000_000)
                } ?? "–").digits()
            }
            LabeledRow(L10n.tr("mac.stat.decode", deviceNoun)) {
                Text(stats.ipadReport.map {
                    String(format: "%d fps · %.1f ms · %d %@", $0.frames, $0.averageProcessingMS, $0.droppedFrames,
                           L10n.tr("mac.stat.dropped"))
                } ?? "–").digits()
            }
            LabeledRow("mac.stat.touches") {
                Text("\(stats.maxReceivedTouches) / \(stats.maxSentTouches)").digits()
            }
            if !stats.links.isEmpty {
                LabeledRow("mac.stat.links") { Text(stats.links).digits() }
            }
        } header: {
            Text("mac.stat.section")
        }
    }
}

private struct DiagnosticsPane: View {
    @ObservedObject var model: MacSession

    var body: some View {
        Pane {
            PaneHeader(symbol: "waveform.path.ecg", title: "mac.diagnostics.title", detail: "mac.header.diagnostics")
            StatsSection(stats: model.stats, deviceNoun: model.deviceNoun)

            FormSection {
                Toggle(L10n.tr("mac.diagnostics.overlay", model.deviceNoun), isOn: Binding(
                    get: { model.showDiagnostics },
                    set: { if $0 != model.showDiagnostics { model.toggleDiagnostics() } }
                ))
                LabeledRow("mac.diagnostics.tools") {
                    HStack {
                        if CoreTouchDevice.isUseful {
                            Button("mac.diagnostics.probe") { model.openTouchProbe() }
                            Button("mac.diagnostics.hidtest") { model.sendTestTouches() }
                        }
                        Button("mac.diagnostics.brightnessprobe") { model.probeBrightness() }
                        Button("mac.diagnostics.handover") { model.testHandover() }
                            .disabled(!(model.route.usb && model.route.wifi))
                    }
                    .disabled(model.displayID == 0)
                }
            } footer: {
                Text(((CoreTouchDevice.isUseful ? [L10n.tr("mac.diagnostics.selftest", model.selfTestStatus)] : [])
                      + [model.brightnessDiagnostic]).joined(separator: " · "))
            }
        }
    }
}
