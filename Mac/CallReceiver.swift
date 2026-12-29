import Foundation
import Network

/// Takes calls from paired iPads that are on another network, where this Mac cannot find them.
/// Neither a VPN nor a router passes Bonjour on, but the Mac has an address there, so the iPad
/// calls it at the addresses it was given in an earlier session.
///
/// The listener speaks the same encrypted transport as Wi-Fi: without a pairing key no
/// connection gets past the TLS handshake.
final class CallReceiver {
    /// A paired iPad called. Called on the main queue, once it has proven its key.
    var onCall: ((NetworkLink) -> Void)?

    private let queue: DispatchQueue
    private var listener: NWListener?
    /// Takes calls over UDP on the same port. The iPad prefers it, and falls back to TCP.
    private var datagramListener: NWListener?
    private var keys: [String: Data] = [:]
    private var port: UInt16?
    private var failures = 0
    /// Connections that have not proven a key yet.
    private var unproven: [ObjectIdentifier: NetworkLink] = [:]
    private static let unprovenLimit = 16
    /// How long a call over TCP waits for one over UDP.
    private static let datagramGrace: TimeInterval = 3

    /// Links are handled on `queue`; everything else here runs on the main queue.
    init(queue: DispatchQueue) {
        self.queue = queue
    }

    /// Listens for the iPads with these keys, by iPad ID. Without any it does not listen.
    func start(keys newKeys: [String: Data]) {
        guard newKeys != keys || (listener == nil && !newKeys.isEmpty) else { return }
        stop()
        keys = newKeys
        failures = 0
        listen()
    }

    func stop() {
        listener?.cancel()
        listener = nil
        datagramListener?.cancel()
        datagramListener = nil
        port = nil
        keys = [:]
        for link in unproven.values { link.close() }
        unproven = [:]
    }

    /// Where an iPad can call this Mac now.
    var reach: MacReach? {
        guard let port else { return nil }
        let hosts = Self.addresses()
        return hosts.isEmpty ? nil : MacReach(hosts: hosts, port: port)
    }

    private func listen() {
        guard !keys.isEmpty else { return }
        let parameters = SecureTransport.serverParameters(keys: keys.map { (identity: $0.key, key: $0.value) },
                                                          peerToPeer: false)
        // Something else may hold the usual port. The iPad is told whichever one it is.
        let wanted = failures < 5 ? NWEndpoint.Port(rawValue: Wire.callPort)! : .any
        guard let listener = try? NWListener(using: parameters, on: wanted) else { return retry() }
        listener.newConnectionHandler = { [weak self] connection in
            DispatchQueue.main.async { self?.receive(connection, isDatagram: false) }
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            DispatchQueue.main.async {
                guard let self, let listener, self.listener === listener else { return }
                switch state {
                case .ready:
                    self.port = listener.port?.rawValue
                    linkLog.info("taking calls on port \(self.port ?? 0)")
                    self.listenForDatagrams()
                case .failed(let error):
                    linkLog.error("call listener failed: \(error.localizedDescription, privacy: .public)")
                    listener.cancel()
                    self.listener = nil
                    self.datagramListener?.cancel()
                    self.datagramListener = nil
                    self.port = nil
                    self.retry()
                default:
                    break
                }
            }
        }
        self.listener = listener
        listener.start(queue: queue)
    }

    private func listenForDatagrams() {
        guard datagramListener == nil, let port = port.flatMap(NWEndpoint.Port.init) else { return }
        let parameters = SecureTransport.serverParameters(keys: keys.map { (identity: $0.key, key: $0.value) },
                                                          peerToPeer: false, isDatagram: true)
        guard let listener = try? NWListener(using: parameters, on: port) else { return }
        listener.newConnectionHandler = { [weak self] connection in
            DispatchQueue.main.async { self?.receive(connection, isDatagram: true) }
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard case .failed(let error) = state else { return }
            linkLog.error("UDP call listener failed: \(error.localizedDescription, privacy: .public)")
            DispatchQueue.main.async {
                guard let self, let listener, self.datagramListener === listener else { return }
                listener.cancel()
                self.datagramListener = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.listenForDatagrams() }
            }
        }
        datagramListener = listener
        listener.start(queue: queue)
    }

    private func retry() {
        failures += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.listener == nil else { return }
            self.listen()
        }
    }

    private func receive(_ connection: NWConnection, isDatagram: Bool) {
        guard listener != nil, unproven.count < Self.unprovenLimit else { return connection.cancel() }
        let link = NetworkLink(kind: .wifi, connection: connection, queue: queue, isDatagram: isDatagram)
        link.isCall = true
        // A wrong key leaves the connection waiting rather than failed.
        link.closesWhenWaiting = true
        let id = ObjectIdentifier(link)
        unproven[id] = link
        link.onReady = { [weak self, weak link] in
            // The iPad calls over TCP too when UDP takes long to answer, and stays with whichever
            // is first. On a phone line that has just woken up UDP may need seconds, but carries
            // the picture much better from then on. Once it answers, the iPad ends this call.
            DispatchQueue.main.asyncAfter(deadline: .now() + (isDatagram ? 0 : Self.datagramGrace)) {
                guard let self, let link, self.unproven.removeValue(forKey: id) != nil else { return }
                self.onCall?(link)
            }
        }
        link.onClose = { [weak self] in
            DispatchQueue.main.async { self?.unproven[id] = nil }
        }
        link.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            self?.unproven.removeValue(forKey: id)?.close()
        }
    }

    /// This Mac's addresses that another network may lead to: those on a VPN, then those on its
    /// own network, which a VPN into that network leads to.
    static func addresses() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var tunnels: [String] = [], networks: [String] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(entry.pointee.ifa_flags), name = String(cString: entry.pointee.ifa_name)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0,
                  let address = entry.pointee.ifa_addr else { continue }
            let isTunnel = flags & IFF_POINTOPOINT != 0 || name.hasPrefix("feth")
            // The rest are bridges to virtual machines, AWDL and the like.
            guard isTunnel || name.hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: host)
            switch Int32(address.pointee.sa_family) {
            case AF_INET where !text.hasPrefix("169.254."):
                if isTunnel { tunnels.append(text) } else { networks.append(text) }
            case AF_INET6 where isTunnel && !text.hasPrefix("fe80"):
                // An IPv6 address on the Mac's own network does not last, so only a VPN's counts.
                tunnels.append(text)
            default:
                break
            }
        }
        var seen = Set<String>()
        // IPv4 first: some VPNs carry nothing else.
        let ordered = tunnels.filter { !$0.contains(":") } + networks + tunnels.filter { $0.contains(":") }
        return Array(ordered.filter { seen.insert($0).inserted }.prefix(MacReach.limit))
    }
}
