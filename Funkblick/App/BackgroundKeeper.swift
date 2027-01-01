import CoreLocation
import Foundation

/// Location updates: they give each sample its place and keep the app running in the
/// background (UIBackgroundModes: location).
final class BackgroundKeeper: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private(set) var isActive = false
    private var last: CLLocation?

    override init() {
        super.init()
        manager.delegate = self
        manager.pausesLocationUpdatesAutomatically = false
        manager.activityType = .otherNavigation
    }

    /// Without `precise` the location only keeps the app running and costs hardly any battery.
    func start(precise: Bool) {
        isActive = true
        if manager.authorizationStatus == .notDetermined || manager.authorizationStatus == .authorizedWhenInUse {
            manager.requestAlwaysAuthorization()
        }
        manager.desiredAccuracy = precise ? kCLLocationAccuracyNearestTenMeters : kCLLocationAccuracyThreeKilometers
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
    }

    func stop() {
        isActive = false
        last = nil
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
    }

    /// Where the iPhone is, nil when that is unknown or too vague for the map.
    /// iOS sends nothing new while the iPhone stays where it is, so an old one is fine.
    var place: CLLocationCoordinate2D? {
        guard let last, (0..<150).contains(last.horizontalAccuracy) else { return nil }
        return last.coordinate
    }

    var isDenied: Bool { [.denied, .restricted].contains(manager.authorizationStatus) }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) { last = locations.last }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if isActive { manager.startUpdatingLocation() }
    }
}
