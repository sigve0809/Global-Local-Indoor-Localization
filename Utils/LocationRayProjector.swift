import Foundation
import ARKit
import CoreLocation

struct RayProjectionResult {
    let latitude: Double
    let longitude: Double
}

struct LocationRayProjector {
    static func projectRay(from screenPoint: CGPoint, in frame: ARFrame, gpsLocation: CLLocation) -> RayProjectionResult {
        let cameraTransform = frame.camera.transform
        let direction = simd_normalize(simd_make_float3(cameraTransform.columns.2))
        
        // Estimate position 50 meters forward (example distance)
        let estimatedPosition = simd_make_float3(cameraTransform.columns.3) + direction * 50

        // Convert offset to GPS (very rough conversion)
        let lat = gpsLocation.coordinate.latitude + Double(estimatedPosition.x) * 0.00001
        let lon = gpsLocation.coordinate.longitude + Double(estimatedPosition.z) * 0.00001

        return RayProjectionResult(latitude: lat, longitude: lon)
    }
}
