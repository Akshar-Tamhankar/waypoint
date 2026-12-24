import CoreLocation
import Network
import SwiftUI
import UserNotifications

/// Keeps the simulated location in place until you press Stop.
///
/// A single loop owns the link. It re-sends the location every few seconds, which doubles as a
/// health check, and rebuilds the link when a send fails or hangs.
@MainActor
final class Spoofer: NSObject, ObservableObject {
    enum Status: Equatable {
        case off, working(String), active, recovering(String), stopping
    }

    @Published private(set) var status: Status = .off
    @Published private(set) var goal: Place?
    /// True once iOS itself has reported the simulated position back to us.
    @Published private(set) var verified = false
    @Published private(set) var backgroundAllowed = true
    @Published var alert: String?

    private var link: DeviceLink?
    private var loopTask: Task<Void, Never>?
    private var sleeper: Task<Void, Never>?
    private var wakePending = false
    private var outageNotified = false
    private var lastSent = Date.distantPast
    private var mismatches = 0
    private var lastForcedReconnect = Date.distantPast

    private let locationManager = CLLocationManager()
    private let pathMonitor = NWPathMonitor()
    private static let goalKey = "activeGoal"

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        locationManager.pausesLocationUpdatesAutomatically = false
        locationManager.showsBackgroundLocationIndicator = true
        // A network change only triggers an immediate check. A tunnel that still works is kept,
        // because opening a new one can be impossible on cellular.
        pathMonitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in self?.wake() }
        }
        pathMonitor.start(queue: .main)
        // Pick up where we left off if iOS closed the app while it was running.
        if let saved = Place.load(Self.goalKey).first { start(at: saved) }
    }

    // MARK: Controls

    func start(at place: Place) {
        guard Storage.hasPairingFile else {
            alert = LinkError.noPairingFile.localizedDescription
            return
        }
        goal = place
        verified = false
        mismatches = 0
        Place.save([place], Self.goalKey)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        startKeepAlive()
        if loopTask == nil {
            status = .working("Connecting…")
            loopTask = Task { await loop() }
        } else {
            wake()
        }
    }

    func stop() {
        goal = nil
        verified = false
        Place.save([], Self.goalKey)
        if loopTask != nil { status = .stopping }
        wake()
    }

    /// Skips the current wait so the loop checks the link right away.
    func wake() {
        wakePending = true
        sleeper?.cancel()
    }

    // MARK: Loop

    private func loop() async {
        var failures = 0
        var slowReplies = 0
        while true {
            guard goal != nil else {
                await shutDown()
                if goal == nil { break }
                continue
            }
            do {
                let link = try await openLink()
                // The goal may have changed or been cleared while connecting.
                guard let place = goal else { continue }
                do {
                    try await link.set(latitude: place.latitude, longitude: place.longitude)
                } catch LinkError.timeout(_) where slowReplies < 9 && !NetworkState.current().canOpenLink {
                    // Slow isn't dead. Give this link about a minute before giving it up.
                    slowReplies += 1
                    verified = false
                    if goal != nil { status = .recovering("The link is slow on cell data. Holding on to it.") }
                    await pause(1)
                    continue
                }
                slowReplies = 0
                lastSent = Date()
                failures = 0
                let network = NetworkState.current()
                if status != .active, goal != nil, !network.wifi, !network.cellular {
                    notify("Waypoint is active", "You can turn Airplane Mode off now. Keep Clash Mi on.")
                }
                if goal != nil { status = .active }
                if outageNotified {
                    outageNotified = false
                    notify("Location restored", "Your simulated location is back on.")
                }
                await pause(3)
            } catch {
                dropLink()
                slowReplies = 0
                guard goal != nil else { continue }
                failures += 1
                verified = false
                let hint = NetworkState.current().hint ?? error.localizedDescription
                status = .recovering(hint)
                if failures == 2, !outageNotified {
                    outageNotified = true
                    notify("Simulated location lost", "Apps may see your real location. Reconnecting. \(hint)")
                }
                await pause(min(5, 0.5 * pow(2, Double(failures - 1))))
            }
        }
        loopTask = nil
        status = .off
    }

    private func openLink() async throws -> DeviceLink {
        if let link { return link }
        if case .recovering = status {} else { status = .working("Connecting…") }

        var (link, port) = try await openTunnel(ports: await PortFinder.candidates())
        do {
            do {
                try await link.openLocationService()
            } catch {
                // Usually means the developer files aren't mounted, which happens after a reboot.
                let cryptex = Storage.usesCryptex
                if try await link.isImageMounted(cryptex: cryptex) { throw error }
                status = .working("Installing developer files…")
                let folder = try await Storage.developerFiles()
                try await link.mountImage(from: folder, cryptex: cryptex)
                // A tunnel lists services when it opens, so the new ones need a new tunnel.
                link.abandon()
                (link, port) = try await openTunnel(ports: [port])
                try await link.openLocationService()
            }
        } catch {
            link.abandon()
            throw error
        }
        self.link = link
        return link
    }

    private func openTunnel(ports: [UInt16]) async throws -> (DeviceLink, UInt16) {
        var failure: Error = LinkError.message("Couldn't reach the pairing service.")
        for port in ports {
            let link = DeviceLink()
            do {
                try await link.openTunnel(port: port, pairingFile: Storage.pairingFile)
                UserDefaults.standard.set(Int(port), forKey: "lastPort")
                return (link, port)
            } catch {
                link.abandon()
                failure = error
            }
            if goal == nil { break }
        }
        throw failure
    }

    private func shutDown() async {
        status = .stopping
        do { try await link?.clear() } catch {
            alert = "The link dropped before your real location could be restored. If your location looks stuck, restart your phone."
        }
        dropLink()
        outageNotified = false
        if goal == nil { locationManager.stopUpdatingLocation() }
    }

    private func dropLink() {
        link?.abandon()
        link = nil
    }

    private func pause(_ seconds: Double) async {
        if !wakePending {
            let task = Task { _ = try? await Task.sleep(for: .seconds(seconds)) }
            sleeper = task
            await task.value
            sleeper = nil
        }
        wakePending = false
    }

    private func notify(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(.init(identifier: "status", content: content, trigger: nil))
    }
}

// MARK: - Background running and verification

extension Spoofer: CLLocationManagerDelegate {
    private func startKeepAlive() {
        switch locationManager.authorizationStatus {
        case .notDetermined:
            locationManager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            backgroundAllowed = true
            // Location updates are what stop iOS from suspending the app in the background.
            locationManager.allowsBackgroundLocationUpdates = true
            locationManager.startUpdatingLocation()
        default:
            backgroundAllowed = false
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in if self.goal != nil { self.startKeepAlive() } }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        Task { @MainActor in self.verify(latest) }
    }

    /// Compares what iOS reports with what we asked for, to catch a link that looks fine but isn't.
    private func verify(_ seen: CLLocation) {
        guard status == .active, let goal, seen.timestamp > lastSent else { return }
        let wanted = CLLocation(latitude: goal.latitude, longitude: goal.longitude)
        if seen.distance(from: wanted) < 500 {
            verified = true
            mismatches = 0
            return
        }
        verified = false
        mismatches += 1
        if mismatches >= 3, Date().timeIntervalSince(lastForcedReconnect) > 30 {
            mismatches = 0
            lastForcedReconnect = Date()
            guard NetworkState.current().canOpenLink else {
                notify("Check your location", "iOS is reporting a different location than the one you set.")
                return
            }
            dropLink()
            wake()
        }
    }
}
