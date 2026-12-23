import CoreLocation
import Foundation
import IDevice

enum Storage {
    static var folder: URL {
        let url = URL.applicationSupportDirectory.appendingPathComponent("Waypoint", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: Pairing file

    static var pairingFile: URL { folder.appendingPathComponent("pairing.plist") }
    static var hasPairingFile: Bool { FileManager.default.fileExists(atPath: pairingFile.path) }

    static func importPairingFile(from source: URL) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: source)

        // Check it in a temporary spot so a bad file never replaces a good one.
        let temporary = folder.appendingPathComponent("incoming.plist")
        try data.write(to: temporary, options: .atomic)
        defer { try? FileManager.default.removeItem(at: temporary) }
        var handle: OpaquePointer?
        if let error = rp_pairing_file_read(temporary.path, &handle) {
            idevice_error_free(error)
            throw LinkError.badPairingFile("Export a new one from iloader with your phone unlocked.")
        }
        rp_pairing_file_free(handle)

        // Still readable while the phone is locked, so reconnecting works in your pocket.
        try data.write(to: pairingFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var url = pairingFile
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// Imports a pairing file copied into the app over USB, then removes the visible copy.
    static func importDroppedFile() {
        let files = (try? FileManager.default.contentsOfDirectory(at: .documentsDirectory, includingPropertiesForKeys: nil)) ?? []
        for file in files where ["plist", "mobiledevicepairing"].contains(file.pathExtension.lowercased()) {
            guard (try? importPairingFile(from: file)) != nil else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: Developer files

    static var usesCryptex: Bool {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return (version.majorVersion, version.minorVersion) >= (26, 4)
    }

    /// Downloads Apple's developer disk image once and keeps it.
    static func developerFiles() async throws -> URL {
        let kind = usesCryptex ? "Xcode_iOS_DDI_Cryptex" : "Xcode_iOS_DDI_Personalized"
        var names = ["BuildManifest.plist", "Image.dmg", "Image.dmg.trustcache"]
        if usesCryptex { names += ["Image.dmg.cryptex_info", "Image.dmg.root_hash"] }

        let target = folder.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        for name in names {
            let file = target.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: file.path) { continue }
            let url = URL(string: "https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/main/PersonalizedImages/\(kind)/\(name)")!
            let (download, response) = try await URLSession.shared.download(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw LinkError.message("Couldn't download the developer files. Check your internet.")
            }
            try FileManager.default.moveItem(at: download, to: file)
        }
        return target
    }

    static func deleteDeveloperFiles() {
        for kind in ["Xcode_iOS_DDI_Cryptex", "Xcode_iOS_DDI_Personalized"] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(kind))
        }
    }
}

struct Place: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var latitude: Double
    var longitude: Double
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }

    static func load(_ key: String) -> [Place] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Place].self, from: data)) ?? []
    }
    static func save(_ places: [Place], _ key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(places), forKey: key)
    }
}
