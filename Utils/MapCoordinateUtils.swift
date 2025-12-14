import Foundation
import CoreLocation
import SwiftUI
import MapKit

struct MapCoordinateUtils {
    /// Converts a point (in the snapshot image’s coordinate space) to a geographic coordinate.
    /// Uses Web Mercator transformation for latitude.
    /// Optionally, you can apply a calibration offset to fine‑tune the result.
    ///
    /// - Parameters:
    ///   - point: The point in the snapshot’s coordinate space (assumed 600×600).
    ///   - image: The snapshot image.
    ///   - region: The MKCoordinateRegion that was used to generate the snapshot.
    ///   - latCalibration: A calibration offset in degrees for latitude (default is 0).
    /// - Returns: The geographic coordinate corresponding to that point.
    static func coordinate(for point: CGPoint, in image: UIImage, region: MKCoordinateRegion, latCalibration: Double = 0) -> CLLocationCoordinate2D {
        // Use the full image size rather than (size - 1) to compute fractions.
        let xFraction = point.x / image.size.width
        let yFraction = point.y / image.size.height
        
        // Compute theoretical bounds from the requested region.
        let topLeft = CLLocationCoordinate2D(
            latitude: region.center.latitude + region.span.latitudeDelta / 2,
            longitude: region.center.longitude - region.span.longitudeDelta / 2
        )
        let bottomRight = CLLocationCoordinate2D(
            latitude: region.center.latitude - region.span.latitudeDelta / 2,
            longitude: region.center.longitude + region.span.longitudeDelta / 2
        )
        
        // Longitude is linear.
        let longitude = topLeft.longitude + Double(xFraction) * (bottomRight.longitude - topLeft.longitude)
        
        // For latitude, use the Mercator transformation.
        // Convert top and bottom latitudes (in degrees) to radians.
        let latTopRad = topLeft.latitude * .pi / 180
        let latBottomRad = bottomRight.latitude * .pi / 180
        
        // Compute Mercator Y values.
        let yTop = log(tan(.pi / 4 + latTopRad / 2))
        let yBottom = log(tan(.pi / 4 + latBottomRad / 2))
        
        // Interpolate in Mercator space.
        let yMerc = yTop + Double(yFraction) * (yBottom - yTop)
        
        // Convert back to latitude in degrees.
        var latitude = (2 * atan(exp(yMerc)) - .pi / 2) * 180 / .pi
        
        // Apply calibration offset if needed. (A positive offset pushes latitude north.)
        latitude += latCalibration
        
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}
