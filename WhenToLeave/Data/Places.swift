import Foundation
import MapKit
import CoreLocation

struct Place: Codable, Hashable, Identifiable {
    var id: UUID
    var name: String
    var subtitle: String
    var lat: Double
    var lon: Double

    init(name: String, subtitle: String, lat: Double, lon: Double) {
        self.id = UUID()
        self.name = name
        self.subtitle = subtitle
        self.lat = lat
        self.lon = lon
    }

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}

/// Home and recent destinations, saved on the phone.
final class PlaceStore: ObservableObject {
    @Published var home: Place? = nil { didSet { save() } }
    @Published var recents: [Place] = [] { didSet { save() } }

    private let defaults = UserDefaults.standard

    init() {
        home = defaults.data(forKey: "home").flatMap { try? JSONDecoder().decode(Place.self, from: $0) }
        recents = defaults.data(forKey: "recents").flatMap { try? JSONDecoder().decode([Place].self, from: $0) } ?? []
    }

    func addRecent(_ p: Place) {
        var list = recents.filter { !($0.name == p.name && abs($0.lat - p.lat) < 0.0002 && abs($0.lon - p.lon) < 0.0002) }
        list.insert(p, at: 0)
        recents = Array(list.prefix(15))
    }

    func removeRecents(at offsets: IndexSet) {
        var list = recents
        for i in offsets.sorted(by: >) { list.remove(at: i) }
        recents = list
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(home), forKey: "home")
        defaults.set(try? JSONEncoder().encode(recents), forKey: "recents")
    }
}

/// Apple Maps search-as-you-type, biased to New York City.
final class PlaceSearch: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var query = "" {
        didSet {
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                results = []
            } else {
                completer.queryFragment = query
            }
        }
    }
    @Published var results: [MKLocalSearchCompletion] = []

    private let completer = MKLocalSearchCompleter()
    static let nyc = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 40.7359, longitude: -73.9600),
                                        span: MKCoordinateSpan(latitudeDelta: 0.45, longitudeDelta: 0.45))

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
        completer.region = PlaceSearch.nyc
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let found = Array(completer.results.prefix(10))
        DispatchQueue.main.async { self.results = found }
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        DispatchQueue.main.async { self.results = [] }
    }

    func resolve(_ completion: MKLocalSearchCompletion) async -> Place? {
        let request = MKLocalSearch.Request(completion: completion)
        request.region = PlaceSearch.nyc
        guard let response = try? await MKLocalSearch(request: request).start(),
              let item = response.mapItems.first else { return nil }
        let c = item.placemark.coordinate
        return Place(name: completion.title, subtitle: completion.subtitle, lat: c.latitude, lon: c.longitude)
    }
}

/// Current location, asked for while the app is in use.
final class LocationProvider: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var location: CLLocation?
    @Published var status: CLAuthorizationStatus = .notDetermined

    private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        status = manager.authorizationStatus
    }

    func start() {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else {
            manager.startUpdatingLocation()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let s = manager.authorizationStatus
        DispatchQueue.main.async { self.status = s }
        if s == .authorizedWhenInUse || s == .authorizedAlways { manager.startUpdatingLocation() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        DispatchQueue.main.async { self.location = last }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
