import Foundation
import IDevice

enum LinkError: LocalizedError {
    case noPairingFile, badPairingFile(String), timeout(String), ffi(String, String), message(String)

    var errorDescription: String? {
        switch self {
        case .noPairingFile: return "Import your pairing file first."
        case .badPairingFile(let detail): return "That pairing file can't be used. \(detail)"
        case .timeout(let step): return "\(step) timed out."
        case .ffi(let step, let detail): return "\(step) failed: \(detail)"
        case .message(let text): return text
        }
    }
}

/// Throws if the library returned an error, and frees it.
private func check(_ error: UnsafeMutablePointer<IdeviceFfiError>?, _ step: String) throws {
    guard let error else { return }
    let detail = error.pointee.message.map { String(cString: $0) } ?? "code \(error.pointee.code)"
    idevice_error_free(error)
    throw LinkError.ffi(step, detail)
}

/// One tunnel from the phone to its own developer services.
///
/// Every library call blocks, so all of them run on this link's private queue. If a call hangs
/// on a dead tunnel the caller times out, abandons this link and opens a new one, which has its
/// own queue and so isn't stuck behind it.
final class DeviceLink: @unchecked Sendable {
    static let address = "10.7.0.1"

    private let queue = DispatchQueue(label: "waypoint.link")
    private let lock = NSLock()
    private var abandoned = false

    // Only touched on `queue`.
    private var adapter: OpaquePointer?
    private var handshake: OpaquePointer?
    private var server: OpaquePointer?
    private var location: OpaquePointer?

    // MARK: Async wrappers

    func openTunnel(port: UInt16, pairingFile: URL) async throws {
        try await run("Connecting", timeout: 12) { try self.tunnel(port, pairingFile.path) }
    }

    func openLocationService() async throws {
        try await run("Opening the location service", timeout: 10) {
            try check(remote_server_connect_rsd(self.adapter, self.handshake, &self.server), "Developer service")
            try check(location_simulation_new(self.server, &self.location), "Location service")
        }
    }

    func set(latitude: Double, longitude: Double) async throws {
        try await run("Setting the location", timeout: 6) {
            guard let location = self.location else { throw LinkError.message("The link is not open.") }
            try check(location_simulation_set(location, latitude, longitude), "Setting the location")
        }
    }

    func clear() async throws {
        try await run("Restoring your real location", timeout: 6) {
            guard let location = self.location else { return }
            try check(location_simulation_clear(location), "Restoring your real location")
        }
    }

    func isImageMounted(cryptex: Bool) async throws -> Bool {
        try await run("Checking developer files", timeout: 10) { self.imageMounted(cryptex) }
    }

    func mountImage(from folder: URL, cryptex: Bool) async throws {
        try await run("Installing developer files", timeout: 120) {
            if cryptex { try self.installCryptex(folder) } else { try self.mountPersonalized(folder) }
        }
    }

    /// Frees everything once any call in progress returns. Queued calls are skipped.
    func abandon() {
        lock.withLock { abandoned = true }
        queue.async {
            // The location client borrows the server, so it has to go first.
            if let h = self.location { location_simulation_free(h) }
            if let h = self.server { remote_server_free(h) }
            if let h = self.handshake { rsd_handshake_free(h) }
            if let h = self.adapter { adapter_free(h) }
            self.location = nil; self.server = nil; self.handshake = nil; self.adapter = nil
        }
    }

    private func run<T>(_ step: String, timeout: TimeInterval, _ body: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let once = Once(continuation)
            queue.async {
                guard !self.lock.withLock({ self.abandoned }) else {
                    once.finish(.failure(CancellationError()))
                    return
                }
                once.finish(Result { try body() })
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                once.finish(.failure(LinkError.timeout(step)))
            }
        }
    }

    // MARK: Blocking calls, on `queue`

    private func tunnel(_ port: UInt16, _ path: String) throws {
        var pairing: OpaquePointer?
        do { try check(rp_pairing_file_read(path, &pairing), "Reading it") } catch {
            throw LinkError.badPairingFile(error.localizedDescription)
        }
        defer { rp_pairing_file_free(pairing) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        inet_pton(AF_INET, Self.address, &addr.sin_addr)

        let error = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                tunnel_create_rppairing($0, socklen_t(MemoryLayout<sockaddr_in>.size), "Waypoint",
                                        pairing, nil, nil, &adapter, &handshake)
            }
        }
        try check(error, "Connecting")
    }

    private func imageMounted(_ cryptex: Bool) -> Bool {
        if cryptex {
            var installed: UnsafeMutablePointer<InstalledCryptexC>?
            if let error = cryptexd_installed_ddi(adapter, handshake, &installed) {
                idevice_error_free(error)
                return false
            }
            guard let installed else { return false }
            cryptexd_free_installed_cryptex(installed)
            return true
        }
        var mounter: OpaquePointer?
        if let error = image_mounter_connect_rsd(adapter, handshake, &mounter) {
            idevice_error_free(error)
            return false
        }
        defer { image_mounter_free(mounter) }
        var signature: UnsafeMutablePointer<UInt8>?
        var length = 0
        if let error = image_mounter_lookup_image(mounter, "Personalized", &signature, &length) {
            idevice_error_free(error)
            return false
        }
        if let signature { idevice_data_free(signature, UInt(length)) }
        return length > 0
    }

    private func installCryptex(_ folder: URL) throws {
        var assets: OpaquePointer?
        try check(cryptex1_assets_load(folder.path, &assets), "Reading developer files")
        defer { cryptex1_assets_free(assets) }
        try check(cryptexd_install_ddi(adapter, handshake, assets, nil), "Installing developer files")
    }

    private func mountPersonalized(_ folder: URL) throws {
        func bytes(_ name: String) throws -> [UInt8] {
            [UInt8](try Data(contentsOf: folder.appendingPathComponent(name)))
        }
        let image = try bytes("Image.dmg")
        let trust = try bytes("Image.dmg.trustcache")
        let manifest = try bytes("BuildManifest.plist")

        var lockdown: OpaquePointer?
        try check(lockdownd_connect_rsd(adapter, handshake, &lockdown), "Reading device details")
        defer { lockdownd_client_free(lockdown) }
        var value: plist_t?
        try check(lockdownd_get_value(lockdown, "UniqueChipID", nil, &value), "Reading device details")
        defer { plist_free(value) }
        var chipID: UInt64 = 0
        plist_get_uint_val(value, &chipID)

        var mounter: OpaquePointer?
        try check(image_mounter_connect_rsd(adapter, handshake, &mounter), "Installing developer files")
        defer { image_mounter_free(mounter) }
        try check(image_mounter_mount_personalized_rsd(mounter, adapter, handshake,
                                                       image, image.count, trust, trust.count,
                                                       manifest, manifest.count, nil, chipID),
                  "Installing developer files")
    }
}

/// Resumes a continuation with whichever result arrives first.
final class Once<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }
    func finish(_ result: Result<T, Error>) {
        let waiting = lock.withLock { () -> CheckedContinuation<T, Error>? in
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(with: result)
    }
}
