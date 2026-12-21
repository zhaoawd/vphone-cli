import CoreLocation
import Foundation
import IcliKit
import IcliSystem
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

    /// The guest's Location Services switch as locationd reports it.
    static func locationServices() -> [String: Any] {
        let enabled: Bool = CLLocationManager.locationServicesEnabled()
        return ["enabled": enabled]
    }

    /// Turns the guest's Location Services switch on or off through
    /// `+[CLLocationManager setLocationServicesEnabled:]` (needs
    /// `com.apple.locationd.authorizeapplications`) and returns the state
    /// read back, failing when it does not reach `enabled` within 2 s.
    static func setLocationServices(_ enabled: Bool) throws -> [String: Any] {
        let selector = NSSelectorFromString("setLocationServicesEnabled:")
        guard let method = class_getClassMethod(CLLocationManager.self, selector) else {
            throw GuestAPIError.unavailable("setLocationServicesEnabled: unavailable")
        }
        typealias Setter = @convention(c) (AnyClass, Selector, Bool) -> Void
        let setter = unsafeBitCast(method_getImplementation(method), to: Setter.self)
        setter(CLLocationManager.self, selector, enabled)
        var state: Bool = CLLocationManager.locationServicesEnabled()
        for _ in 0 ..< 20 where state != enabled {
            Thread.sleep(forTimeInterval: 0.1)
            state = CLLocationManager.locationServicesEnabled()
        }
        guard state == enabled else {
            throw GuestAPIError.operationFailed("Location Services did not change to \(enabled) (now \(state))")
        }
        return ["enabled": state]
    }
}
