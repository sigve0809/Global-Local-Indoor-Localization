import Foundation
import SwiftUI
import CoreLocation
import MapKit
import CoreGraphics

// Define a custom coordinate type that stores latitude, longitude, and altitude.
struct Coordinate3D: Identifiable, Equatable {
    let id = UUID()
    var latitude: Double
    var longitude: Double
    var altitude: Double
}

class GlobalLocalizationViewModel: NSObject, ObservableObject {
    @Published var mapKeypoints: [CGPoint] = []                      // User-tapped points on the map (snapshot coordinates)
    @Published var mapCoordinates: [Coordinate3D] = []                 // Global coordinates with altitude (lat, lon, alt)
    @Published var mapImage: UIImage? = nil
    @Published var isMapKeypointSelectionDone = false

    // For conversion/calibration we store these values.
    @Published var snapshotCenter: CLLocationCoordinate2D? = nil
    @Published var snapshotZoom: Int = 19  // adjust as needed
    let snapshotSize = CGSize(width: 600, height: 600)
    
    private var locationManager: LocationManager
    private var locationRetryTimer: Timer?
    private var hasLoadedMap = false

    // Each building corner is represented as a Coordinate3D with altitude.
    var buildingCorners: [Coordinate3D] = [] // Should be populated with actual building corners, including altitude.
    
    init(locationManager: LocationManager) {
        self.locationManager = locationManager
        super.init()
    }
    
    // MARK: - Map Loading and Snapshot
    
    func tryLoadMap() {
        guard !hasLoadedMap else { return }
        if let location = locationManager.currentLocation {
            let lat = location.coordinate.latitude
            let lon = location.coordinate.longitude
            print("📍 GPS location received: \(lat), \(lon)")
            snapshotCenter = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            
            // Load the map snapshot...
            loadGoogleMapSnapshot(latitude: lat, longitude: lon, zoom: snapshotZoom) { image in
                DispatchQueue.main.async {
                    self.mapImage = image
                    if image != nil {
                        print("🗺️ Google Map snapshot loaded.")
                        // Fetch building corners once the snapshot is loaded.
                        self.fetchBuildingCorners { corners in
                            self.buildingCorners = corners
                            print("Fetched \(corners.count) building corners.")
                        }
                    }
                }
            }
            
            hasLoadedMap = true
            locationRetryTimer?.invalidate()
            locationRetryTimer = nil
        } else {
            print("⏳ Waiting for location... Retrying in 2 sec")
            startRetryingLocation()
        }
    }
    
    private func startRetryingLocation() {
        if locationRetryTimer == nil {
            locationRetryTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
                self?.tryLoadMap()
            }
        }
    }
    
    func loadGoogleMapSnapshot(latitude: Double, longitude: Double, zoom: Int, completion: @escaping (UIImage?) -> Void) {
        // Replace with your own API key as needed.
        let apiKey = "Google key here"
        let urlString = "https://maps.googleapis.com/maps/api/staticmap?center=\(latitude),\(longitude)&zoom=\(zoom)&size=600x600&scale=1&maptype=satellite&key=\(apiKey)"
        
        guard let url = URL(string: urlString) else {
            print("Invalid URL for Google Maps snapshot.")
            completion(nil)
            return
        }
        
        print("Downloading Google Map snapshot from URL: \(urlString)")
        URLSession.shared.dataTask(with: url) { data, response, error in
            if let error = error {
                print("❌ Error downloading snapshot: \(error.localizedDescription)")
                DispatchQueue.main.async { completion(nil) }
                return
            }
            guard let data = data, let image = UIImage(data: data) else {
                print("❌ Failed to load image data")
                DispatchQueue.main.async { completion(nil) }
                return
            }
            DispatchQueue.main.async {
                // Save the snapshot data to a shared app state if needed.
                AppStateViewModel.shared.mapSnapshotData = MapSnapshotData(
                    image: image,
                    size: CGSize(width: 600, height: 600),
                    center: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                    zoom: zoom
                )
                completion(image)
            }
        }.resume()
    }
    
    func addMapKeypoint(at point: CGPoint, in imageSize: CGSize) {
        guard let center = snapshotCenter, mapImage != nil else {
            print("Center or map image not available.")
            return
        }
        
        mapKeypoints.append(point)
        
        // Convert the tapped point (in snapshot coordinates) to a geographic coordinate (lat/lon).
        let baseCoordinate = pixelsToLatLon(point: point, center: center, zoom: snapshotZoom, imageSize: imageSize)
        
        // Check if this point is near a building corner.
        snapCoordinate(baseCoordinate) { snappedCoordinate in
            // Add the (potentially snapped) coordinate with altitude to mapCoordinates.
            self.mapCoordinates.append(snappedCoordinate)
            print("Added keypoint: \(snappedCoordinate.latitude), \(snappedCoordinate.longitude) with altitude \(snappedCoordinate.altitude)")
        }
    }
    
    // Checks if the coordinate is near a building corner.
    // If a building corner is found but its altitude is 0, fallback to fetching the ground altitude.
    private func snapCoordinate(_ coordinate: CLLocationCoordinate2D, completion: @escaping (Coordinate3D) -> Void) {
        let thresholdDistance: CLLocationDistance = 4 // e.g., 10 meters
        
        if let snapped = snapToBuildingCornerIfNeeded(for: coordinate, within: thresholdDistance) {
            // If the building corner has a valid (non-zero) altitude, use it.
            if snapped.altitude > 0 {
                completion(snapped)
            } else {
                // If the building corner altitude is 0, fallback to fetching the ground altitude.
                fetchGroundAltitude(for: coordinate) { altitude in
                    let finalAltitude = altitude ?? 0.0
                    let cornerWithAltitude = Coordinate3D(latitude: snapped.latitude, longitude: snapped.longitude, altitude: finalAltitude)
                    completion(cornerWithAltitude)
                }
            }
        } else {
            // Otherwise, fetch the ground altitude.
            fetchGroundAltitude(for: coordinate) { altitude in
                let finalAltitude = altitude ?? 0.0
                let coordWithAlt = Coordinate3D(latitude: coordinate.latitude, longitude: coordinate.longitude, altitude: finalAltitude)
                print("Fetched ground altitude: \(finalAltitude)")
                completion(coordWithAlt)
            }
        }
    }

    
    // If the coordinate is within the threshold distance of any building corner, returns that building corner.
    private func snapToBuildingCornerIfNeeded(for coordinate: CLLocationCoordinate2D, within thresholdDistance: CLLocationDistance) -> Coordinate3D? {
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        for corner in buildingCorners {
            let cornerLocation = CLLocation(latitude: corner.latitude, longitude: corner.longitude)
            if location.distance(from: cornerLocation) <= thresholdDistance {
                print("Snapped to building corner at \(corner.latitude), \(corner.longitude) with altitude \(corner.altitude)")
                return corner
            }
        }
        return nil
    }
    
    // Fetches the ground altitude for a given coordinate using the Open-Elevation API.
    func fetchGroundAltitude(for coordinate: CLLocationCoordinate2D, completion: @escaping (Double?) -> Void) {
        let urlStr = "https://api.open-elevation.com/api/v1/lookup?locations=\(coordinate.latitude),\(coordinate.longitude)"
        guard let url = URL(string: urlStr) else {
            print("Invalid URL for elevation API.")
            completion(nil)
            return
        }
        
        URLSession.shared.dataTask(with: url) { data, response, error in
            if let error = error {
                print("Elevation API error: \(error.localizedDescription)")
                completion(nil)
                return
            }
            guard let data = data else {
                print("No data received from the elevation API.")
                completion(nil)
                return
            }
            do {
                if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let results = json["results"] as? [[String: Any]],
                   let elevation = results.first?["elevation"] as? Double {
                    DispatchQueue.main.async {
                        completion(elevation)
                    }
                } else {
                    print("Unexpected data format from elevation API.")
                    DispatchQueue.main.async { completion(nil) }
                }
            } catch {
                print("Error parsing elevation API response: \(error.localizedDescription)")
                DispatchQueue.main.async { completion(nil) }
            }
        }.resume()
    }
    
    
    func removeLastMapKeypoint() {
        if !mapKeypoints.isEmpty {
            mapKeypoints.removeLast()
            mapCoordinates.removeLast()
        }
    }
    
    func resetKeypoints() {
        mapKeypoints.removeAll()
        mapCoordinates.removeAll()
        hasLoadedMap = false
    }
    
    
    // Converts a point in snapshot (pixel) coordinates to a geographic coordinate.
    func pixelsToLatLon(point: CGPoint, center: CLLocationCoordinate2D, zoom: Int, imageSize: CGSize) -> CLLocationCoordinate2D {
        let centerPixel = latLonToPixels(lat: center.latitude, lon: center.longitude, zoom: zoom)
        let offsetX = point.x - imageSize.width / 2
        let offsetY = point.y - imageSize.height / 2
        let tappedPixelX = centerPixel.x + Double(offsetX)
        let tappedPixelY = centerPixel.y + Double(offsetY)
        let (lat, lon) = pixelsToLatLon(x: tappedPixelX, y: tappedPixelY, zoom: zoom)
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }
    
    // Converts a latitude and longitude to pixel coordinates at a given zoom level.
    func latLonToPixels(lat: Double, lon: Double, zoom: Int, scaleFactor: Double = 1) -> CGPoint {
        let tileSize = 256 * scaleFactor
        let scale = tileSize * pow(2.0, Double(zoom))
        let x = (lon + 180) / 360 * scale
        let latRad = lat * .pi / 180
        let y = (1 - log(tan(.pi/4 + latRad/2)) / .pi) / 2 * scale
        return CGPoint(x: x, y: y)
    }
    
    // Converts pixel coordinates back to latitude and longitude.
    func pixelsToLatLon(x: Double, y: Double, zoom: Int, scaleFactor: Double = 1) -> (lat: Double, lon: Double) {
        let tileSize = 256 * scaleFactor
        let scale = tileSize * pow(2.0, Double(zoom))
        let lon = x / scale * 360 - 180
        let n = .pi - 2 * .pi * y / scale
        let lat = (atan(sinh(n)) * 180 / .pi)
        return (lat, lon)
    }
}



extension GlobalLocalizationViewModel {
    /// Fetches building corners from the Overpass API for a bounding box around the current map center.
    func fetchBuildingCorners(completion: @escaping ([Coordinate3D]) -> Void) {
        guard let center = snapshotCenter else {
            completion([])
            return
        }
        
        // Define a small bounding box around the center.
        let delta = 0.002
        let latMin = center.latitude - delta
        let latMax = center.latitude + delta
        let lonMin = center.longitude - delta
        let lonMax = center.longitude + delta
        
        // Build an Overpass QL query.
        let query = """
        [out:json];
        (
          way["building"](\(latMin),\(lonMin),\(latMax),\(lonMax));
        );
        out body;
        >;
        out skel qt;
        """
        
        // URL-encode the query.
        guard let encodedQuery = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            completion([])
            return
        }
        let urlString = "https://overpass-api.de/api/interpreter?data=\(encodedQuery)"
        
        guard let url = URL(string: urlString) else {
            print("Invalid Overpass API URL.")
            completion([])
            return
        }
        
        print("Fetching building data from Overpass API: \(urlString)")
        
        URLSession.shared.dataTask(with: url) { data, response, error in
            if let error = error {
                print("Overpass API error: \(error.localizedDescription)")
                DispatchQueue.main.async { completion([]) }
                return
            }
            guard let data = data else {
                print("No data received from Overpass API.")
                DispatchQueue.main.async { completion([]) }
                return
            }
            
            do {
                // Parse the JSON response.
                if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let elements = json["elements"] as? [[String: Any]] {
                    
                    var nodesDict = [Int: Coordinate3D]()
                    var buildingCorners: [Coordinate3D] = []
                    
                    // First, extract all nodes.
                    for element in elements {
                        if let type = element["type"] as? String, type == "node",
                           let id = element["id"] as? Int,
                           let lat = element["lat"] as? Double,
                           let lon = element["lon"] as? Double {
                            // Set a default altitude of 0; you may later update these via a ground altitude lookup.
                            nodesDict[id] = Coordinate3D(latitude: lat, longitude: lon, altitude: 0.0)
                        }
                    }
                    
                    // Next, parse building ways.
                    for element in elements {
                        if let type = element["type"] as? String, type == "way",
                           let nodeIDs = element["nodes"] as? [Int] {
                            
                            var buildingHeight: Double? = nil
                            
                            if let tags = element["tags"] as? [String: Any] {
                                
                                if let heightStr = tags["height"] as? String, let height = Double(heightStr) {
                                    buildingHeight = height
                                }
                                // Alternatively, you might use "building:levels" and multiply by an average floor height.
                            }
                            
                            // For each node in the way, extract the coordinate.
                            for nodeId in nodeIDs {
                                if var corner = nodesDict[nodeId] {
                                    if let height = buildingHeight {
                                        corner.altitude = height
                                    }
                                    // Avoid duplicate corners by comparing lat/lon (with a small tolerance).
                                    if !buildingCorners.contains(where: { abs($0.latitude - corner.latitude) < 0.00001 && abs($0.longitude - corner.longitude) < 0.00001 }) {
                                        buildingCorners.append(corner)
                                    }
                                }
                            }
                        }
                    }
                    
                    DispatchQueue.main.async {
                        completion(buildingCorners)
                    }
                } else {
                    DispatchQueue.main.async { completion([]) }
                }
            } catch {
                print("Error parsing Overpass API response: \(error.localizedDescription)")
                DispatchQueue.main.async { completion([]) }
            }
        }.resume()
    }
}
