import Foundation
import Network

/// What the phone's network looks like right now, used to give a useful hint on failure.
struct NetworkState {
    var vpn = false
    var wifi = false
    var cellular = false

    static func current() -> NetworkState {
        var state = NetworkState()
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return state }
        defer { freeifaddrs(list) }
        var next = list
        while let item = next {
            next = item.pointee.ifa_next
            guard let address = item.pointee.ifa_addr else { continue }
            let name = String(cString: item.pointee.ifa_name)
            // Some carriers are IPv6 only. Link-local addresses exist even with no service.
            if name.hasPrefix("pdp_ip"), address.pointee.sa_family == sa_family_t(AF_INET6) {
                let isLinkLocal = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                    withUnsafeBytes(of: $0.pointee.sin6_addr) { $0[0] == 0xfe && $0[1] & 0xc0 == 0x80 }
                }
                if !isLinkLocal { state.cellular = true }
            }
            guard address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            if name.hasPrefix("utun") || name.hasPrefix("ipsec") { state.vpn = true }
            if name == "en0" { state.wifi = true }
            if name.hasPrefix("pdp_ip") { state.cellular = true }
        }
        return state
    }

    /// iOS only accepts a new link on Wi-Fi or with every radio off, so on cellular the current
    /// link can't be replaced and is worth holding on to.
    var canOpenLink: Bool { wifi || !cellular }

    /// The most likely fix, or nil if the network looks fine.
    var hint: String? {
        if !vpn { return "Turn on the loopback profile in Clash Mi." }
        if !wifi && cellular { return "Can't start on cell data. Turn on Airplane Mode with Clash Mi still on, wait for Active, then turn it off. Or join any Wi-Fi." }
        return nil
    }
}

/// Finds the port of this phone's own pairing service over Bonjour.
final class PortFinder: @unchecked Sendable {
    static let fallback: UInt16 = 49152

    private let queue = DispatchQueue(label: "waypoint.ports")
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var once: Once<UInt16?>?

    /// Ports worth trying, best guess first.
    static func candidates() async -> [UInt16] {
        let found = await PortFinder().find(timeout: 3)
        let saved = UInt16(clamping: UserDefaults.standard.integer(forKey: "lastPort"))
        var ports: [UInt16] = []
        for port in [found, saved, fallback].compactMap({ $0 }) where port != 0 && !ports.contains(port) {
            ports.append(port)
        }
        return ports
    }

    private func find(timeout: TimeInterval) async -> UInt16? {
        let port = try? await withCheckedThrowingContinuation { continuation in
            queue.async {
                self.once = Once(continuation)
                self.browse()
                self.queue.asyncAfter(deadline: .now() + timeout) { self.finish(nil) }
            }
        }
        return port ?? nil
    }

    private func finish(_ port: UInt16?) {
        once?.finish(.success(port))
        browser?.cancel()
        connection?.cancel()
    }

    private func browse() {
        let browser = NWBrowser(for: .bonjour(type: "_remotepairing._tcp", domain: "local."), using: .tcp)
        self.browser = browser
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self, self.connection == nil else { return }
            // Other Apple devices on the Wi-Fi advertise this too. Ours also shows up on loopback.
            let own = results.first { $0.interfaces.contains { $0.type == .loopback } }
            guard let endpoint = own?.endpoint else { return }
            self.resolve(endpoint)
        }
        browser.start(queue: queue)
    }

    private func resolve(_ endpoint: NWEndpoint) {
        let connection = NWConnection(to: endpoint, using: .tcp)
        self.connection = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard case .ready = state,
                  case .hostPort(_, let port)? = connection?.currentPath?.remoteEndpoint else { return }
            self?.finish(port.rawValue)
        }
        connection.start(queue: queue)
    }
}
