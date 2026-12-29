import Foundation
import Network

/// Where each paired Mac can be called while this device is on another network.
struct MacAddresses: Codable, Equatable {
    /// What the Mac gave when it was last connected.
    var given: MacReach?
    /// An address or a name typed in, for a Mac whose address changes every time.
    var added = ""

    private static let key = "WiredPad.macAddresses"

    static var all: [String: MacAddresses] {
        get {
            UserDefaults.standard.data(forKey: key)
                .flatMap { try? JSONDecoder().decode([String: MacAddresses].self, from: $0) } ?? [:]
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    var endpoints: [NWEndpoint] {
        var hosts: [(host: String, port: UInt16)] = []
        if let added = Self.parse(added, port: given?.port ?? Wire.callPort) { hosts.append(added) }
        if let given { hosts += given.hosts.prefix(MacReach.limit).map { ($0, given.port) } }
        return hosts.compactMap { host, port in
            NWEndpoint.Port(rawValue: port).map { .hostPort(host: NWEndpoint.Host(host), port: $0) }
        }
    }

    /// Reads a name or an address, with a port of its own or without: "mac.example.com",
    /// "10.0.0.2:41028", "fd00::2" or "[fd00::2]:41028".
    static func parse(_ text: String, port: UInt16) -> (host: String, port: UInt16)? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace), !text.contains("/") else { return nil }
        let host: Substring, rest: Substring
        if text.hasPrefix("[") {
            guard let end = text.firstIndex(of: "]") else { return nil }
            host = text[text.index(after: text.startIndex)..<end]
            rest = text[text.index(after: end)...]
        } else if text.filter({ $0 == ":" }).count == 1, let colon = text.firstIndex(of: ":") {
            host = text[..<colon]
            rest = text[colon...]
        } else {
            host = text[...]
            rest = ""
        }
        guard !host.isEmpty else { return nil }
        if rest.isEmpty { return (String(host), port) }
        guard rest.hasPrefix(":"), let own = UInt16(rest.dropFirst()), own > 0 else { return nil }
        return (String(host), own)
    }
}

/// Calls paired Macs at the addresses they gave, while nothing nearby connects. From another
/// network, over a VPN or behind a router, a Mac cannot find this device, since Bonjour stays
/// within one network. But this device knows where the Mac is. The Mac answers a call as if it had connected by itself.
final class MacCaller {
    struct Mac: Equatable {
        let id: String
        let key: Data
        let endpoints: [NWEndpoint]
    }

    /// A Mac answered. Called on the main queue. The other calls have ended.
    var onAnswer: ((NetworkLink, LinkHello) -> Void)?

    private let queue: DispatchQueue
    private var macs: [Mac] = []
    private var links: [NetworkLink] = []
    private var next: DispatchWorkItem?
    /// The same calls again, and over TCP too, for networks that let no UDP through.
    private var fallback: DispatchWorkItem?
    private var rounds = 0
    /// How often in a row a Mac answered that was busy with another device.
    private var turnedAway = 0
    private var monitor: NWPathMonitor?

    /// Links are handled on `queue`; everything else here runs on the main queue.
    init(queue: DispatchQueue) {
        self.queue = queue
    }

    /// Calls these Macs, and goes on until one answers or `stop` is called. The delay leaves the
    /// paths that are better than a call the time to connect.
    func call(_ wanted: [Mac], after delay: TimeInterval) {
        guard wanted != macs else { return }
        stop()
        guard wanted.contains(where: { !$0.endpoints.isEmpty }) else { return }
        macs = wanted
        schedule(after: delay)
        // A VPN is often turned on only once the app is found waiting.
        let monitor = NWPathMonitor()
        var first = true
        monitor.pathUpdateHandler = { [weak self] _ in
            DispatchQueue.main.async {
                defer { first = false }
                guard let self, !first, self.monitor != nil, self.links.isEmpty else { return }
                self.rounds = 0
                self.turnedAway = 0
                self.schedule(after: 1)
            }
        }
        monitor.start(queue: queue)
        self.monitor = monitor
    }

    func stop() {
        macs = []
        rounds = 0
        turnedAway = 0
        next?.cancel()
        next = nil
        monitor?.cancel()
        monitor = nil
        hangUp()
    }

    private func hangUp(except answered: NetworkLink? = nil) {
        fallback?.cancel()
        fallback = nil
        let ended = links.filter { $0 !== answered }
        links = []
        for link in ended { link.close() }
    }

    private func schedule(after delay: TimeInterval) {
        next?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.callAll() }
        next = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Calls every address at once, since which of them leads anywhere depends on the network.
    private func callAll() {
        next = nil
        rounds += 1
        callAll(isDatagram: true)
        let work = DispatchWorkItem { [weak self] in
            self?.fallback = nil
            // A packet lost while a call opens holds that call up for seconds.
            self?.callAll(isDatagram: true)
            self?.callAll(isDatagram: false)
        }
        fallback = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    private func callAll(isDatagram: Bool) {
        for mac in macs {
            for endpoint in mac.endpoints {
                let parameters = SecureTransport.clientParameters(identity: PairingStore.deviceID, key: mac.key,
                                                                  isDatagram: isDatagram)
                parameters.includePeerToPeer = false
                let link = NetworkLink(kind: .wifi, connection: NWConnection(to: endpoint, using: parameters),
                                       queue: queue, isDatagram: isDatagram)
                link.isCall = true
                link.closesWhenWaiting = true
                links.append(link)
                LinkHandshake.server(link, timeout: 8) { [weak self] hello in
                    DispatchQueue.main.async { self?.ended(link, hello: hello, mac: mac) }
                }
            }
        }
    }

    private func ended(_ link: NetworkLink, hello: LinkHello?, mac: Mac) {
        guard links.contains(where: { $0 === link }) else { return link.close() }
        if let hello, hello.macID == mac.id, hello.kind == link.kind {
            hangUp(except: link)
            linkLog.info("the Mac answered over \(link.isDatagram ? "UDP" : "TCP", privacy: .public) at \(String(describing: link.connection.endpoint), privacy: .private)")
            // Should this lead to no session, call again. A Mac that wants to go on with one this
            // app no longer has, as after a restart, starts over as soon as it hears so. If it
            // still wants that one, it belongs to another device, and may for hours.
            schedule(after: hello.resume ? [1, 3, 10, 30][min(turnedAway, 3)] : 3)
            turnedAway = hello.resume ? turnedAway + 1 : 0
            onAnswer?(link, hello)
            return
        }
        link.close()
        links.removeAll { $0 === link }
        // While nobody answers, as when the Mac sleeps, call less and less often.
        if links.isEmpty, next == nil, fallback == nil { schedule(after: rounds < 20 ? 3 : 10) }
    }
}
