import MapKit
import SwiftUI
import UniformTypeIdentifiers

struct MainView: View {
    @EnvironmentObject private var spoofer: Spoofer
    @State private var camera: MapCameraPosition = .automatic
    @State private var picked: Place?
    @State private var query = ""
    @State private var results: [Place] = []
    @State private var saved = Place.load("savedPlaces")
    @State private var showSettings = false
    @State private var showSaved = false
    @FocusState private var searching: Bool

    var body: some View {
        MapReader { proxy in
            Map(position: $camera) {
                if let picked { Marker(picked.name, coordinate: picked.coordinate) }
                if let goal = spoofer.goal, goal != picked {
                    Marker("Current", systemImage: "location.fill", coordinate: goal.coordinate).tint(.green)
                }
            }
            .onTapGesture { point in
                searching = false
                results = []
                guard let spot = proxy.convert(point, from: .local) else { return }
                picked = Place(name: label(spot), latitude: spot.latitude, longitude: spot.longitude)
            }
        }
        .safeAreaInset(edge: .top) { searchBar }
        .safeAreaInset(edge: .bottom) { controls }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(isPresented: $showSaved) { savedList }
        .alert("Waypoint", isPresented: .init(get: { spoofer.alert != nil }, set: { if !$0 { spoofer.alert = nil } })) {
            Button("OK") {}
        } message: { Text(spoofer.alert ?? "") }
        .onAppear {
            Storage.importDroppedFile()
            if !Storage.hasPairingFile { showSettings = true }
            if let goal = spoofer.goal { select(goal) }
        }
    }

    private var searchBar: some View {
        VStack(spacing: 8) {
            HStack {
                TextField("Search or enter 48.8584, 2.2945", text: $query)
                    .focused($searching)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .onSubmit { Task { await search() } }
                Button { showSaved = true } label: { Image(systemName: "star") }
                    .accessibilityLabel("Saved places")
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("Settings")
            }
            .padding(12)
            .background(.regularMaterial, in: .rect(cornerRadius: 14))

            if !results.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(results.prefix(6)) { place in
                        Button { select(place) } label: {
                            Text(place.name).lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        }
                    }
                }
                .background(.regularMaterial, in: .rect(cornerRadius: 14))
            }
        }
        .padding(.horizontal)
    }

    private var controls: some View {
        VStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Circle().fill(statusColor).frame(width: 10, height: 10)
                Text(statusText).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                Spacer()
            }
            if !spoofer.backgroundAllowed, spoofer.goal != nil {
                Text("Allow location access in iOS Settings, or this stops when you leave the app.")
                    .font(.footnote).foregroundStyle(.orange)
            }
            if let picked, picked != spoofer.goal {
                HStack {
                    Text(picked.name).font(.headline).lineLimit(1)
                    Spacer()
                    Button { save(picked) } label: {
                        Image(systemName: saved.contains(picked) ? "star.fill" : "star")
                    }
                    .accessibilityLabel("Save place")
                }
                Button { spoofer.start(at: picked) } label: {
                    Text(spoofer.goal == nil ? "Set location" : "Move here").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
            }
            if spoofer.goal != nil {
                Button(role: .destructive) { spoofer.stop() } label: {
                    Text("Stop and use real location").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered).controlSize(.large)
            }
        }
        .padding()
        .background(.regularMaterial, in: .rect(cornerRadius: 20))
        .padding(.horizontal)
    }

    private var savedList: some View {
        NavigationStack {
            List {
                ForEach(saved) { place in
                    Button(place.name) { showSaved = false; select(place) }
                }
                .onDelete { saved.remove(atOffsets: $0); Place.save(saved, "savedPlaces") }
            }
            .overlay {
                if saved.isEmpty {
                    ContentUnavailableView("No saved places", systemImage: "star",
                                           description: Text("Pick a spot on the map, then tap the star."))
                }
            }
            .navigationTitle("Saved places")
        }
        .presentationDetents([.medium, .large])
    }

    private var statusColor: Color {
        switch spoofer.status {
        case .off: return .gray
        case .active: return .green
        case .working, .stopping: return .yellow
        case .recovering: return .red
        }
    }

    private var statusText: String {
        switch spoofer.status {
        case .off: return "Off. Using your real location."
        case .working(let text): return text
        case .active: return "Active: \(spoofer.goal?.name ?? "")" + (spoofer.verified ? " (confirmed by iOS)" : "")
        case .recovering(let hint): return "Not active, retrying. \(hint)"
        case .stopping: return "Stopping…"
        }
    }

    private func label(_ c: CLLocationCoordinate2D) -> String {
        String(format: "%.5f, %.5f", c.latitude, c.longitude)
    }

    private func select(_ place: Place) {
        picked = place
        results = []
        searching = false
        camera = .region(.init(center: place.coordinate, latitudinalMeters: 2000, longitudinalMeters: 2000))
    }

    private func save(_ place: Place) {
        if saved.contains(place) { saved.removeAll { $0 == place } } else { saved.append(place) }
        Place.save(saved, "savedPlaces")
    }

    private func search() async {
        // Typed coordinates work with no internet.
        let numbers = query.split(whereSeparator: { ", ".contains($0) }).map { Double($0) }
        if numbers.count == 2, let lat = numbers[0], let lon = numbers[1] {
            let spot = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            guard CLLocationCoordinate2DIsValid(spot) else {
                spoofer.alert = "Those coordinates are out of range."
                return
            }
            select(Place(name: label(spot), latitude: lat, longitude: lon))
            return
        }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        do {
            let response = try await MKLocalSearch(request: request).start()
            results = response.mapItems.map {
                let c = $0.placemark.coordinate
                let name = [$0.name, $0.placemark.locality, $0.placemark.country].compactMap { $0 }
                return Place(name: name.joined(separator: ", "), latitude: c.latitude, longitude: c.longitude)
            }
        } catch {
            spoofer.alert = "Search found nothing or you're offline. You can still tap the map or type coordinates."
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var spoofer: Spoofer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var importing = false
    @State private var paired = Storage.hasPairingFile
    @State private var message: String?

    // Pinned to a reviewed commit so the profile can't change underneath you.
    private static let profileURL = URL(string: "clashmi://install-config?url=https%3A%2F%2Fraw.githubusercontent.com%2FStikDebug%2FStikDebug%2Fa70698fb4d720c8dfcbe98b444e28ebfb8fe2b36%2Floopback.yaml&name=loopback.yaml")!

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Pairing file", value: paired ? "Imported" : "Missing")
                    Button(paired ? "Replace pairing file" : "Import pairing file") { importing = true }
                } footer: {
                    Text(message ?? "Export it once from iloader on your computer. It stays on this phone.")
                }
                Section("Loopback VPN") {
                    Link("1. Get Clash Mi", destination: URL(string: "https://apps.apple.com/app/clash-mi/id6744321968")!)
                    Link("2. Add the loopback profile", destination: Self.profileURL)
                    Text("3. In Clash Mi, select loopback.yaml and turn it on. Leave it on while your location is set.")
                }
                Section {
                    Button("Delete developer files") {
                        Storage.deleteDeveloperFiles()
                        message = "Developer files deleted. They download again when needed."
                    }
                } footer: {
                    Text("Try this if setup keeps failing on developer files.")
                }
            }
            .navigationTitle("Settings")
            .toolbar { Button("Done") { dismiss() } }
            .onChange(of: phase) { _, new in
                guard new == .active else { return }
                Storage.importDroppedFile()
                paired = Storage.hasPairingFile
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
                do {
                    try Storage.importPairingFile(from: result.get())
                    paired = true
                    message = "Pairing file imported."
                } catch { message = error.localizedDescription }
            }
        }
    }
}
