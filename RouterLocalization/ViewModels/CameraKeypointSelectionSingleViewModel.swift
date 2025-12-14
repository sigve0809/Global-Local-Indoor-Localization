import SwiftUI
import ARKit
import UIKit
import CoreLocation
import simd


struct CombinedEvalPayload: Codable {
    let location_id: String
    let scenario_type: String
    let ground_truth: [Double]      // [lat, lon, alt]
    let core_location: [Double?]    // [lat?, lon?, alt?] -> nil -> JSON null
    let solution_coords: [Double]   // [lat, lon, alt]
}

class CameraKeypointSelectionSingleViewModel: NSObject, ObservableObject, ARSessionDelegate {
    
    @Published var staticImage: UIImage?
    @Published var rawKeypoints: [CGPoint] = []
    @Published var pnpResponse: PnPResponse?

    // Simple CoreLocation wrapper you already have
    private let locationManager = LocationManager()

    // ARKit session (do NOT retain ARFrame objects long-term)
    let arSession = ARSession()

    // Intrinsics captured on photo (copied out so we do not hold ARFrame)
    private(set) var cameraMatrix: [[Float]]?

    // Server endpoint for combined eval
    private let COMBINED_ENDPOINT = "http://46.212.234.168:80/evaluation/global"

    override init() {
        super.init()
        
        arSession.delegate = self
        startSession()
    }

    deinit {
        arSession.pause()
    }

    // MARK: — AR session control
    func startSession() {
        let cfg = ARWorldTrackingConfiguration()
        cfg.worldAlignment = .gravity
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            cfg.frameSemantics.insert(.sceneDepth)
        }
        arSession.run(cfg, options: [.resetTracking, .removeExistingAnchors])
    }

    // MARK: — Capture photo & intrinsics
    /// Capture a still "frame" from the session and extract intrinsics.
    /// We don't keep the ARFrame around — we copy only the needed data.
    func capturePhoto() {
        guard let frame = arSession.currentFrame else { return }

        // Convert pixel buffer to upright UIImage (off-main work is okay here)
        let ci = CIImage(cvPixelBuffer: frame.capturedImage)
        let ctx = CIContext()
        guard let cg = ctx.createCGImage(ci, from: ci.extent) else { return }

        // Determine orientation so UIImage looks upright
        let uiOri: UIImage.Orientation
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
            switch scene.interfaceOrientation {
            case .portrait: uiOri = .right
            case .portraitUpsideDown: uiOri = .left
            case .landscapeLeft: uiOri = .up
            case .landscapeRight: uiOri = .down
            default: uiOri = .up
            }
        } else {
            uiOri = .up
        }

        let img = UIImage(cgImage: cg, scale: UIScreen.main.scale, orientation: uiOri)

        // Assign UI state on main (weak self to avoid retain cycles)
        OperationQueue.main.addOperation { [weak self] in
            self?.staticImage = img
            self?.rawKeypoints = []
        }

        // Copy intrinsics (small data) — safe to keep
        let Kraw = frame.camera.intrinsics
        let fx = Kraw[0,0], fy = Kraw[1,1]
        let cx = Kraw[2,0], cy = Kraw[2,1]
        cameraMatrix = [
            [fx, 0, cx],
            [0, fy, cy],
            [0, 0, 1]
        ]

        let res = frame.camera.imageResolution
        print("Captured res=\(res.width)x\(res.height), K=\(cameraMatrix!)")
    }

   

    // Convert a point in the view coordinate space into raw image pixel coordinates.
    // Uses the current ARFrame (fetched on-demand). Returns nil if no frame available.
    func rawPixelPoint(from viewPt: CGPoint, in viewSize: CGSize) -> CGPoint? {
        guard let frame = arSession.currentFrame,
              let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else {
            return nil
        }

        // normalized view coords in [0,1]
        let nv = CGPoint(x: viewPt.x / viewSize.width, y: viewPt.y / viewSize.height)

        // ARKit: image -> view transform for current orientation/viewport
        let viewFromImage = frame.displayTransform(for: scene.interfaceOrientation, viewportSize: viewSize)
        let imageFromView = viewFromImage.inverted()

        let ni = nv.applying(imageFromView)
        let res = frame.camera.imageResolution
        return CGPoint(x: ni.x * res.width, y: ni.y * res.height)
    }

    // Convert a raw pixel point (in image pixel coords) into view coordinates for drawing.
    func viewPoint(from rawPt: CGPoint, in viewSize: CGSize) -> CGPoint? {
        guard let frame = arSession.currentFrame,
              let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else {
            return nil
        }

        let res = frame.camera.imageResolution
        let ni = CGPoint(x: rawPt.x / res.width, y: rawPt.y / res.height)
        let vfI = frame.displayTransform(for: scene.interfaceOrientation, viewportSize: viewSize)
        let nv = ni.applying(vfI)
        return CGPoint(x: nv.x * viewSize.width, y: nv.y * viewSize.height)
    }

    func addKeypoint(at rawPt: CGPoint) {
        rawKeypoints.append(rawPt)
    }

    // Builds PnPRequest from current state, calls your existing callPnPAPI(...),
    // then posts a CombinedEval to the server. Ground-truth currently hard-coded.
    func runPnPAndPostCombined(locationID: String, condition: String,
                               groundTruth: (Double,Double,Double)? = nil,
                               evaluate: Bool = true,
                               completion: @escaping (Result<Void, Error>) -> Void){
        // Validate prerequisite data
        guard let K = cameraMatrix,
              rawKeypoints.count >= 4,
              let frame = arSession.currentFrame else {
            DispatchQueue.main.async {
                completion(.failure(NSError(domain: "Missing data for PnP", code: -1)))
            }
            return
        }

        let pts2d = rawKeypoints.map { [Float($0.x), Float($0.y)] }
        let objectPts = AppStateViewModel.shared.globalMapKeypoints
        let res = frame.camera.imageResolution

        let req = PnPRequest(
            camera_matrix: K,
            dist_coeffs: [-0.3, 0.1, 0, 0, 0],
            object_points: objectPts,
            image_points: pts2d,
            image_size: [Float(res.width), Float(res.height)],
            yaw: nil, pitch: nil, roll: nil
        )

        // Debug: print GPS if available
        if let loc = locationManager.currentLocation {
            print("Current GPS: \(loc.coordinate.latitude), \(loc.coordinate.longitude)")
        } else {
            print("No GPS fix at send-time")
        }

        // Call the existing PnP API (networking happens off-main inside that function)
        callPnPAPI(request: req) { [weak self] result in
            // If the view model was deallocated while waiting, nothing to do.
            guard let self = self else { return }

            switch result {
            case .failure(let err):
                // Return error on main
                DispatchQueue.main.async {
                    print("❌ callPnPAPI failed:", err.localizedDescription)
                    completion(.failure(err))
                }

            case .success(let pnpResp):
                // Background thread: process response
                print("callPnPAPI returned:", pnpResp)

                // Keep non-UI state
                self.pnpResponse = pnpResp
                if pnpResp.global_position.count >= 2 {
                    let lat = Float(pnpResp.global_position[0])
                    let lon = Float(pnpResp.global_position[1])
                    AppStateViewModel.shared.estimatedPosition = simd_float3(lat, 0, lon)
                }

                // If evaluation disabled, finish now (no POST)
                if !evaluate {
                    DispatchQueue.main.async {
                        completion(.success(()))
                    }
                    return
                }

                // Determine ground-truth (use provided or fallback)
                let gt = groundTruth ?? (59.943689, 10.718361, 0.0)
                let gtLat = gt.0, gtLon = gt.1, gtAlt = gt.2

                // solution from PnPResponse
                let solLat = pnpResp.global_position.count >= 1 ? Double(pnpResp.global_position[0]) : 0.0
                let solLon = pnpResp.global_position.count >= 2 ? Double(pnpResp.global_position[1]) : 0.0
                let solAlt = pnpResp.global_position.count >= 3 ? Double(pnpResp.global_position[2]) : 0.0

                let coreLat: Double? = self.locationManager.currentLocation?.coordinate.latitude
                let coreLon: Double? = self.locationManager.currentLocation?.coordinate.longitude
                let coreAlt: Double? = self.locationManager.currentLocation?.altitude

                let payload = CombinedEvalPayload(
                    location_id: locationID,
                    scenario_type: condition,
                    ground_truth: [gtLat, gtLon, gtAlt],
                    core_location: [coreLat, coreLon, coreAlt],
                    solution_coords: [solLat, solLon, solAlt]
                )

                // Post combined eval (networking off-main). When done, call completion on main.
                self.postCombinedEvalPayload(payload) { postRes in
                    DispatchQueue.main.async {
                        switch postRes {
                        case .success:
                            print("Combined eval posted for \(locationID)")
                            completion(.success(()))
                        case .failure(let postErr):
                            print("Failed to post combined eval:", postErr.localizedDescription)
                            completion(.failure(postErr))
                        }
                    }
                }
            }
        }
    }

    private func postCombinedEvalPayload(_ p: CombinedEvalPayload, completion: @escaping (Result<Void, Error>) -> Void) {
        guard let url = URL(string: COMBINED_ENDPOINT) else {
            completion(.failure(NSError(domain: "Invalid combined URL", code: -1))); return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Add Authorization header here if needed

        do {
            req.httpBody = try JSONEncoder().encode(p)
        } catch {
            completion(.failure(error)); return
        }

        URLSession.shared.dataTask(with: req) { data, resp, err in
            if let e = err { completion(.failure(e)); return }
            guard let http = resp as? HTTPURLResponse else {
                completion(.failure(NSError(domain: "No HTTP response", code: -1))); return
            }

            if http.statusCode == 201 {
                completion(.success(()))
            } else {
                let body = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let info = NSError(domain: "ServerError", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: body])
                completion(.failure(info))
            }
        }.resume()
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        // Keep empty.
    }
}
