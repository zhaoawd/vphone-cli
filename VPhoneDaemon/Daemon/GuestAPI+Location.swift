import CoreLocation
import Foundation
import IcliKit
import ObjectiveC

extension GuestAPI {
    static func confirmedLocation(_ params: [String: Any]) throws -> [String: Any] {
        let latitude = number(params, "latitude")
        let longitude = number(params, "longitude")
        do {
            return try GuestLocationReadback.set(latitude: latitude, longitude: longitude, simulate: {
                try simulateLocation(latitude: latitude, longitude: longitude,
                    altitude: number(params, "altitude", default: 0),
                    horizontalAccuracy: number(params, "horizontal_accuracy", default: 5),
                    verticalAccuracy: number(params, "vertical_accuracy", default: 5),
                    speed: (params["speed"] as? NSNumber)?.doubleValue,
                    course: (params["course"] as? NSNumber)?.doubleValue)
            }, clear: { try clearSimulatedLocation() })
        } catch let failure as GuestLocationReadback.Failure {
            throw GuestAPIError.locationReadbackUnconfirmed(failure.description)
        }
    }

    /// Turns the guest's Location Services switch on or off (needs
    /// `com.apple.locationd.authorizeapplications`) and returns the state read
    /// back, failing when it does not reach `enabled` within 2 s.
    static func setLocationServices(_ enabled: Bool) throws -> [String: Any] {
        guard class_getClassMethod(CLLocationManager.self, NSSelectorFromString("setLocationServicesEnabled:")) != nil else {
            throw GuestAPIError.unavailable("setLocationServicesEnabled: unavailable")
        }
        do {
            return try IcliKit.setLocationServices(enabled)
        } catch {
            throw GuestAPIError.operationFailed("Location Services did not change to \(enabled) (now \(!enabled))")
        }
    }
}
