import Foundation
import CoreLocation
import simd

/// Codable wrapper for CLLocationCoordinate2D
struct LatLon: Codable {
    let latitude:  Double
    let longitude: Double

    init(_ coord: CLLocationCoordinate2D) {
        self.latitude  = coord.latitude
        self.longitude = coord.longitude
    }

    var clLocationCoordinate2D: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

/// One log entry: either a continuous frame sample, a checkpoint tap, or the final “finish.”
struct NavigationLogEntry: Codable {
    let timestamp:    String
    let xAR:          Float
    let yAR:          Float
    let zAR:          Float
    let latitude:     Double
    let longitude:    Double
    let segmentIndex: Int?    // nil for frame samples, set for checkpoints/finish
    let eventType:    String  // "frameSample", "checkpoint", or "finish"
}

/// All trial metadata + the collected log entries
struct NavigationTrialData: Codable {
    let smoothingAlpha: Double
    let yoloThreshold:  Double
    let lidarEnabled:   Bool
    let scenarioType:   String

    let plannedWaypoints: [LatLon]
    let routerLat:        Double
    let routerLon:        Double

    var logEntries: [NavigationLogEntry]
}

/// Responsible for packaging and sending the JSON to your backend.
class NavigationLogger {
    /// Encodes and POSTs the trial data to the server.
    static func send(trialData: NavigationTrialData) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let jsonData = try? encoder.encode(trialData) else {
            print("Failed to encode trialData to JSON")
            return
        }
        guard let url = URL(string: "https://your‐api.server.com/navigation/logs") else {
            print("Invalid URL")
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = jsonData

        URLSession.shared.dataTask(with: request) { _, response, error in
            if let err = error {
                print("Error sending trial data: \(err.localizedDescription)")
                return
            }
            guard let httpResp = response as? HTTPURLResponse else {
                print("No HTTP response")
                return
            }
            if (200...299).contains(httpResp.statusCode) {
                print("Successfully sent trial data (\(httpResp.statusCode))")
            } else {
                print("Server returned status code \(httpResp.statusCode)")
            }
        }.resume()
    }

    // ─── LOGGING: Moved from ViewModel ────────────────────────────────────────────

    /// Log a checkpoint tap
    static func logCheckpoint(
        into trialData: inout NavigationTrialData,
        originAR: simd_float3,
        camPos: simd_float3,
        geo: CLLocationCoordinate2D,
        nextSegmentIndex: Int,
        totalSegments: Int
    ) -> Int {
        // If no trial or no segments left, skip
        guard nextSegmentIndex <= totalSegments else { return nextSegmentIndex }

        let xAR = camPos.x - originAR.x
        let yAR = camPos.y - originAR.y
        let zAR = camPos.z - originAR.z

        let timestamp = ISO8601DateFormatter().string(from: Date())
        let entry = NavigationLogEntry(
            timestamp:    timestamp,
            xAR:          xAR,
            yAR:          yAR,
            zAR:          zAR,
            latitude:     geo.latitude,
            longitude:    geo.longitude,
            segmentIndex: nextSegmentIndex,
            eventType:    "checkpoint"
        )
        trialData.logEntries.append(entry)
        return nextSegmentIndex + 1
    }

    /// Log the final “finish” tap and send data to server
    static func logFinish(
        into trialData: inout NavigationTrialData,
        originAR: simd_float3,
        camPos: simd_float3,
        geo: CLLocationCoordinate2D,
        totalSegments: Int
    ) {
        let xAR = camPos.x - originAR.x
        let yAR = camPos.y - originAR.y
        let zAR = camPos.z - originAR.z

        let timestamp = ISO8601DateFormatter().string(from: Date())
        let entry = NavigationLogEntry(
            timestamp:    timestamp,
            xAR:          xAR,
            yAR:          yAR,
            zAR:          zAR,
            latitude:     geo.latitude,
            longitude:    geo.longitude,
            segmentIndex: totalSegments,
            eventType:    "finish"
        )
        trialData.logEntries.append(entry)
        send(trialData: trialData)
    }
}
