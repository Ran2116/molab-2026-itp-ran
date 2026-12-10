import Foundation
import CoreLocation
import ImageIO

/// Where a photo was taken:
/// 1. the photo's own GPS (photos from the Photos app usually have it), otherwise
/// 2. the phone's current location (asks for permission the first time).
/// Needs "Privacy - Location When In Use Usage Description" in Info.
@MainActor
final class LocationHelper: NSObject, CLLocationManagerDelegate {
    static let shared = LocationHelper()

    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation?, Never>?
    private var permissionWait: CheckedContinuation<Void, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
    }

    /// Shows the system "Allow location?" prompt the first time.
    func requestPermission() {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }

    /// One-time current location, or nil if not allowed / not found.
    /// The first time, it waits for the user to answer the "Allow location?" prompt.
    func currentLocation() async -> CLLocation? {
        if manager.authorizationStatus == .notDetermined {
            guard Bundle.main.object(forInfoDictionaryKey: "NSLocationWhenInUseUsageDescription") != nil else {
                print("LocationHelper: add \"Privacy - Location When In Use Usage Description\" to the target's Info, or iOS never asks for location.")
                return nil
            }
            await withCheckedContinuation { c in
                permissionWait?.resume()
                permissionWait = c
                manager.requestWhenInUseAuthorization()
            }
        }
        let status = manager.authorizationStatus
        guard status == .authorizedWhenInUse || status == .authorizedAlways else { return nil }
        if let recent = manager.location, -recent.timestamp.timeIntervalSinceNow < 120 {
            return recent   // a fix from the last 2 minutes is good enough
        }
        return await withCheckedContinuation { c in
            continuation?.resume(returning: nil)   // cancel an older request
            continuation = c
            manager.requestLocation()
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let answered = manager.authorizationStatus != .notDetermined
        Task { @MainActor in
            if answered {
                self.permissionWait?.resume()
                self.permissionWait = nil
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let loc = locations.last
        Task { @MainActor in self.finish(loc) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finish(nil) }
    }

    private func finish(_ loc: CLLocation?) {
        continuation?.resume(returning: loc)
        continuation = nil
    }

    /// GPS stored inside the photo file (EXIF), if any.
    nonisolated static func gpsLocation(from data: Data) -> CLLocation? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any],
              var lat = gps[kCGImagePropertyGPSLatitude] as? Double,
              var lon = gps[kCGImagePropertyGPSLongitude] as? Double else { return nil }
        if (gps[kCGImagePropertyGPSLatitudeRef] as? String) == "S" { lat = -lat }
        if (gps[kCGImagePropertyGPSLongitudeRef] as? String) == "W" { lon = -lon }
        return CLLocation(latitude: lat, longitude: lon)
    }

    /// A short readable address, e.g. "123 Smith St, Brooklyn".
    static func placeName(for location: CLLocation) async -> String? {
        guard let p = try? await CLGeocoder().reverseGeocodeLocation(location).first else { return nil }
        let street = [p.subThoroughfare, p.thoroughfare].compactMap { $0 }.joined(separator: " ")
        let parts = [street.isEmpty ? p.name : street, p.subLocality ?? p.locality]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}
