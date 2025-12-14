//  NavigationViewModel.swift
//  Optimized drop-in
//working version//////////////////////////////////////////////
import Foundation
import ARKit
import UIKit
import CoreLocation
import simd

// MARK: - API payload models

struct Waypoint: Codable {
    var latitude: Double
    var longitude: Double
}

struct CheckpointPayload: Codable {
    var solution: [Double]      // [lat, lon, alt]
    var ground_truth: [Double]  // [lat, lon, alt]
    var core_location: [Double]?   // [lat, lon, alt]
    var core_timestamp: String?    // ISO8601
}

struct TrialPayload: Codable {
    var location_id: String
    var lighting_condition: String
    var lidar_enabled: Bool
    var scenario_type: String
    var start_solution: [Double]
    var start_ground_truth: [Double]
    var checkpoints: [CheckpointPayload]
}

// === CoreLocation snapshot model for checkpoints/finish ===
struct CoreSample: Codable {
    let step: Int?           // checkpoint index (1-based). nil for finish
    let latitude: Double
    let longitude: Double
    let altitude: Double
    let timestamp: String
}

// MARK: - ViewModel

/// ViewModel for AR navigation, object detection, and geo-overlay
final class NavigationViewModel: NSObject, ObservableObject, ARSessionDelegate, CLLocationManagerDelegate {

    // MARK: - Published state (UI)
    @Published var currentDistance: Float?
    @Published var currentBearing:  Float?
    @Published var pathLength:      Float = 0
    @Published var currentGeo:      CLLocationCoordinate2D?
    @Published var lastSendStatus:  String?

    // MARK: - AR & inference
    let arSession = ARSession()
    private let yoloModel = YOLOv8Model()             // assume implemented elsewhere
    private var depthMap: CVPixelBuffer?
    private weak var containerView: UIView?

    // Single reusable overlay (avoid per-frame subview churn)
    private var overlayView: UILabel?
    private var overlayRectLayer: CAShapeLayer?

    // AR origin tracking
    private var startPosition:      simd_float3?
    private var lastCameraPosition: simd_float3?

    // Logging / evaluation
    private var isEvaluating: Bool = false
    private var trialData: NavigationTrialData?      // assume implemented elsewhere
    private var nextSegmentIndex: Int = 1
    private var totalSegments: Int = 0

    // Watchdog
    private var lastFrameReceivedAt: Date?
    private var watchdogTimer: Timer?
    private let watchdogInterval: TimeInterval = 2.0
    private let watchdogStaleThreshold: TimeInterval = 3.0

    // Pause flag (to make inputs smooth)
    private var isPausedForSheet: Bool = false

    // App state (for fallback startGeo)
    private let appState: AppStateViewModel

    // MARK: - Heading / calibration
    private let locationManager = CLLocationManager()
    private var latestHeading: CLHeading?
    /// Manual heading offset (degrees). Positive rotates device coordinates clockwise before conversion.
    var headingOffsetDegrees: Double = 0.0

    // MARK: - CoreLocation capture
    private var lastCoreLocation: CLLocation?
    private var coreSamples: [CoreSample] = []
    private let iso8601 = ISO8601DateFormatter()

    // MARK: - Performance gates
    private var last3DUpdateAt: CFTimeInterval = 0
    private let min3DUpdateInterval: CFTimeInterval = 0.10   // ~10 Hz 3D solving

    private var lastInferenceAt: CFTimeInterval = 0
    private let minInferenceInterval: CFTimeInterval = 0.066 // ~15 Hz YOLO (adjust as needed)

    // Stickiness to avoid recomputing if box hardly changes
    private var lastBox: CGRect = .zero
    private let iouRecomputeThreshold: CGFloat = 0.5

    // Class/score/size filters
    private let minScore: Float = 0.70
    private let minBoxArea: CGFloat = 800.0
    private let maxAspectRatio: CGFloat = 6.0
    private let targetClassHints: [String] = ["router", "ap", "wifi", "wi-fi"]

    // MARK: - Init
    init(appState: AppStateViewModel = .shared) {
        self.appState = appState
        super.init()
        arSession.delegate = self
        
        // CoreLocation
        locationManager.delegate = self
    }

    deinit {
        stopWatchdog()
        stopHeadingUpdates()
        stopLocationUpdates()
    }

    // MARK: - Start/Stop evaluation
    func startEvaluation(plannedWaypoints: [CLLocationCoordinate2D],
                         smoothingAlpha: Double,
                         yoloThreshold: Double,
                         lidarEnabled: Bool,
                         scenarioType: String) {
        isEvaluating = true
        nextSegmentIndex = 1
        totalSegments = max(0, plannedWaypoints.count - 1)
        let wrapped = plannedWaypoints.map { LatLon($0) } // LatLon assumed elsewhere
        trialData = NavigationTrialData(smoothingAlpha: smoothingAlpha,
                                        yoloThreshold: yoloThreshold,
                                        lidarEnabled: lidarEnabled,
                                        scenarioType: scenarioType,
                                        plannedWaypoints: wrapped,
                                        routerLat: wrapped.last?.latitude ?? startGeo.latitude,
                                        routerLon: wrapped.last?.longitude ?? startGeo.longitude,
                                        logEntries: [])
        coreSamples.removeAll()
    }

    func stopEvaluation() {
        isEvaluating = false
        trialData = nil
        nextSegmentIndex = 1
        totalSegments = 0
        coreSamples.removeAll()
    }

    // MARK: - Start AR session + heading/watchdog
    func setupARSession(in view: UIView) {
        self.containerView = view
        ensureOverlay(in: view)

        let initialGeo = self.startGeo
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.currentDistance = nil
            self.currentBearing = nil
            self.pathLength = 0
            self.currentGeo = initialGeo
            self.startPosition = nil
            self.lastCameraPosition = nil
            self.depthMap = nil
            self.lastSendStatus = nil
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak view] in
            guard let self = self, let _ = view else { return }

            let config = ARWorldTrackingConfiguration()
            config.worldAlignment = .gravityAndHeading
            if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
                config.frameSemantics.insert(.sceneDepth)
            }
            self.arSession.run(config, options: [.resetTracking, .removeExistingAnchors])

            DispatchQueue.main.async {
                self.lastSendStatus = "AR session started"
            }

            self.startHeadingUpdates()
            self.startLocationUpdates()

            self.lastFrameReceivedAt = nil
            self.startWatchdog()
            if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
                config.frameSemantics.insert(.sceneDepth)
                print("[NavigationViewModel] LiDAR depth enabled.")
            } else {
                print("[NavigationViewModel] LiDAR not supported on this device.")
            }
        }
        
    }

    // MARK: - Pause/Resume for sheet (to reduce typing lag)
    func pauseForSheet() {
        guard !isPausedForSheet else { return }
        isPausedForSheet = true
        stopWatchdog()
        stopHeadingUpdates()
        stopLocationUpdates()
        arSession.pause()
    }

    func resumeAfterSheet() {
        guard isPausedForSheet else { return }
        isPausedForSheet = false

        // Resume AR session fresh (cheap)
        let config = ARWorldTrackingConfiguration()
        config.worldAlignment = .gravityAndHeading
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
        }
        arSession.run(config, options: [.resetTracking, .removeExistingAnchors])

        startHeadingUpdates()
        startLocationUpdates()
        lastFrameReceivedAt = nil
        startWatchdog()
    }

    // MARK: - Heading updates
    private func startHeadingUpdates() {
        guard CLLocationManager.headingAvailable() else {
            print("[NavigationViewModel] Heading not available on this device")
            return
        }
        locationManager.headingFilter = 1.0
        locationManager.startUpdatingHeading()
    }

    private func stopHeadingUpdates() {
        locationManager.stopUpdatingHeading()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        latestHeading = newHeading
    }

    // MARK: - Location updates
    private func startLocationUpdates() {
        if CLLocationManager.authorizationStatus() == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        }
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.startUpdatingLocation()
    }

    private func stopLocationUpdates() {
        locationManager.stopUpdatingLocation()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if let loc = locations.last {
            lastCoreLocation = loc
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        print("[CoreLocation] didFailWithError: \(error)")
    }

    func locationManager(_ manager: CLLocationManager, didChangeAuthorization status: CLAuthorizationStatus) {
        // handle permission changes if needed
    }

    // MARK: - Watchdog helpers
    private func startWatchdog() {
        DispatchQueue.main.async { [weak self] in
            self?.stopWatchdog()
            self?.watchdogTimer = Timer.scheduledTimer(withTimeInterval: self?.watchdogInterval ?? 2.0, repeats: true) { [weak self] _ in
                self?.checkWatchdog()
            }
        }
    }

    private func stopWatchdog() {
        DispatchQueue.main.async { [weak self] in
            self?.watchdogTimer?.invalidate()
            self?.watchdogTimer = nil
        }
    }

    private func checkWatchdog() {
        guard !isPausedForSheet else { return }
        if let last = lastFrameReceivedAt {
            let age = Date().timeIntervalSince(last)
            if age > watchdogStaleThreshold {
                print("Watchdog: frames stale (age=\(age)). Restarting AR session.")
                DispatchQueue.main.async { self.lastSendStatus = "Frames stale — restarting AR session" }
                restartARSession()
            }
        }
    }

    private func restartARSession() {
        guard !isPausedForSheet else { return }
        DispatchQueue.main.async {
            self.arSession.pause()
            self.lastFrameReceivedAt = nil
            let config = ARWorldTrackingConfiguration()
            config.worldAlignment = .gravityAndHeading
            if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
                config.frameSemantics.insert(.sceneDepth)
            }
            self.arSession.run(config, options: [.resetTracking, .removeExistingAnchors])
            self.lastSendStatus = "AR session restarted by watchdog"
            self.startWatchdog()
            self.startHeadingUpdates()
            self.startLocationUpdates()
        }
    }

    // MARK: - startGeo fallback
    private var startGeo: CLLocationCoordinate2D {
        if let g = appState.estimatedPosition {
            return CLLocationCoordinate2D(latitude: Double(g.x), longitude: Double(g.z))
        } else {
            return CLLocationCoordinate2D(latitude: 59.944003, longitude: 10.718875)
        }
    }

    // MARK: - ARSessionDelegate
    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        if isPausedForSheet { return } // ← nothing heavy while typing in the sheet

        // mark frame arrival for watchdog
        lastFrameReceivedAt = Date()

        // camera world-space position
        let camPos = simd_make_float3(frame.camera.transform.columns.3)

        // set origin on first frame
        if startPosition == nil { startPosition = camPos }

        // distance since lastCameraPosition
        let newDelta: Float = {
            defer { lastCameraPosition = camPos }
            guard let last = lastCameraPosition else { return 0 }
            return simd_length(camPos - last)
        }()

        // compute raw geo from AR offset (apply heading calibration)
        var rawGeo: CLLocationCoordinate2D? = nil
        if let originAR = startPosition {
            let d = camPos - originAR
            let east = Double(d.x)
            let north = -Double(d.z)

            let theta = headingOffsetDegrees * .pi / 180.0
            let cosT = cos(theta)
            let sinT = sin(theta)

            let rotEast  = east * cosT - north * sinT
            let rotNorth = east * sinT + north * cosT

            let metersPerDegLat = 111_132.92
            let metersPerDegLon = cos(startGeo.latitude * .pi/180) * 111_319.49

            let deltaLat = rotNorth / metersPerDegLat
            let deltaLon = rotEast  / metersPerDegLon

            rawGeo = CLLocationCoordinate2D(latitude: startGeo.latitude + deltaLat,
                                            longitude: startGeo.longitude + deltaLon)
        }

        // cache depth buffer (used later on a background queue)
        depthMap = frame.sceneDepth?.depthMap

        // UI updates + logging on main
        DispatchQueue.main.async { [weak self] in
            guard let self = self, !self.isPausedForSheet else { return }

            self.pathLength += newDelta

            if let target = rawGeo {
                let α: Double = 0.05
                if let prev = self.currentGeo {
                    let lat = prev.latitude + α*(target.latitude - prev.latitude)
                    let lon = prev.longitude + α*(target.longitude - prev.longitude)
                    self.currentGeo = CLLocationCoordinate2D(latitude: lat, longitude: lon)
                } else {
                    self.currentGeo = target
                }
            }

            if self.isEvaluating, let originAR = self.startPosition, let geoToLog = rawGeo ?? self.currentGeo {
                let xAR = camPos.x - originAR.x
                let yAR = camPos.y - originAR.y
                let zAR = camPos.z - originAR.z
                let timestamp = self.iso8601.string(from: Date())
                let entry = NavigationLogEntry(timestamp: timestamp, xAR: xAR, yAR: yAR, zAR: zAR,
                                               latitude: geoToLog.latitude, longitude: geoToLog.longitude,
                                               segmentIndex: nil, eventType: "frameSample")
                self.trialData?.logEntries.append(entry)
            }
        }

        // Throttle YOLO inference
        let now = CACurrentMediaTime()
        guard (now - lastInferenceAt) >= minInferenceInterval else { return }
        lastInferenceAt = now

        yoloModel.runInference(on: frame.capturedImage, confidenceThreshold: 0.7) { [weak self] preds, labels in
            guard let self = self, !self.isPausedForSheet else { return }
            // Keep UI interactions on main, but heavy 3D will be backgrounded inside render()
            DispatchQueue.main.async {
                self.render(predictions: preds, labels: labels, frame: frame)
            }
        }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        DispatchQueue.main.async { self.lastSendStatus = "ARSession failed: \(error.localizedDescription)" }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.restartARSession() }
    }
    func sessionWasInterrupted(_ session: ARSession) {
        DispatchQueue.main.async { self.lastSendStatus = "AR session interrupted" }
    }
    func sessionInterruptionEnded(_ session: ARSession) {
        DispatchQueue.main.async { self.lastSendStatus = "AR session interruption ended — restarting" }
        restartARSession()
    }

    private func render(predictions: [[Float]], labels: [String], frame: ARFrame) {
        guard let view = containerView,
              let originAR = startPosition,
              !isPausedForSheet else { return }

        let depthOpt = depthMap  // may be nil
        view.subviews.forEach { $0.removeFromSuperview() }

        let viewSize = view.bounds.size
        let imgSize  = ModelUtils.trueImageSize(from: frame)

        for (i, p) in predictions.enumerated() {
            let viewW = view.bounds.width
            let viewH = view.bounds.height

            // YOLO normalized -> view rect
            let normX = CGFloat(p[0])
            let normY = 1 - CGFloat(p[1])
            let normW = CGFloat(p[2])
            let normH = CGFloat(p[3])

            let x = normX * viewW
            let y = (normY - normH) * viewH
            let w = normW * viewW
            let h = normH * viewH
            let box = CGRect(x: x, y: y, width: w, height: h)

            // UI label distance (keep your existing helper)
            let objDepth: Float? = {
                guard let depth = depthOpt else { return nil }
                return ModelUtils.calculateObjectDistance(
                    depthMap: depth,
                    normalizedX: p[0] + p[2]/2,
                    normalizedY: p[1] + p[3]/2,
                    originalSize: imgSize,
                    imageWasRotated: true,
                    rotation: -.pi/2
                )
            }()
            ModelUtils.draw(
                box: box,
                label: labels.count > i ? labels[i] : "obj",
                distance: objDepth,
                in: view
            )

            // === 3D point selection: LiDAR depth FIRST (median), then plane raycast, then feature points ===
            let mid = CGPoint(x: box.midX, y: box.midY)
            var worldPos: simd_float3?

            // 1) LiDAR median depth → unproject with overrideZ (best up to ~5–6 m)
            if let depth = depthOpt {
                let nx = CGFloat(p[0] + p[2] / 2) // normalized
                let ny = CGFloat(p[1] + p[3] / 2)
                if let zMed = medianDepthAtNormalizedPoint(depthMap: depth, nx: nx, ny: ny) {
                    if let dp = unprojectDepth(at: mid, in: frame, viewSize: viewSize, overrideZ: zMed) {
                        worldPos = dp
                    }
                }
            }

            // 2) Plane raycast (if LiDAR failed)
            if worldPos == nil {
                let q = frame.raycastQuery(from: mid, allowing: .existingPlaneGeometry, alignment: .any)
                if let hit = arSession.raycast(q).first {
                    worldPos = simd_make_float3(hit.worldTransform.columns.3)
                }
            }

            // 3) Feature point fallback
            if worldPos == nil, let fp = frame.hitTest(mid, types: .featurePoint).first {
                worldPos = simd_make_float3(fp.worldTransform.columns.3)
            }

            guard let objAR = worldPos else { continue }
            let (d, b) = ModelUtils.distanceAndBearing(from: originAR, to: objAR)
            DispatchQueue.main.async {
                if !self.isPausedForSheet {
                    self.currentDistance = d
                    self.currentBearing  = b
                }
            }
        }
    }



    // MARK: - Overlay helpers
    private func ensureOverlay(in view: UIView) {
        if overlayRectLayer == nil {
            let l = CAShapeLayer()
            l.strokeColor = UIColor.systemRed.cgColor
            l.fillColor = UIColor.clear.cgColor
            l.lineWidth = 2
            view.layer.addSublayer(l)
            overlayRectLayer = l
        }
        if overlayView == nil {
            let lbl = UILabel(frame: .zero)
            lbl.backgroundColor = UIColor.black.withAlphaComponent(0.35)
            lbl.textColor = .white
            lbl.font = UIFont.systemFont(ofSize: 12, weight: .medium)
            lbl.layer.cornerRadius = 6
            lbl.layer.masksToBounds = true
            lbl.numberOfLines = 1
            lbl.textAlignment = .center
            view.addSubview(lbl)
            overlayView = lbl
        }
    }

    private func drawOverlay(rect: CGRect, text: String) {
        overlayRectLayer?.isHidden = false
        overlayView?.isHidden = false

        // Border
        let path = UIBezierPath(rect: rect)
        overlayRectLayer?.path = path.cgPath

        // Label positioned above the box
        let labelHeight: CGFloat = 20
        let labelWidth = max(80, rect.width)
        overlayView?.frame = CGRect(
            x: rect.minX,
            y: max(0, rect.minY - labelHeight - 4),
            width: labelWidth,
            height: labelHeight
        )
        overlayView?.text = "  \(text)  "
        overlayView?.sizeToFit()
        // Re-center over the top edge
        if let v = overlayView {
            v.frame = CGRect(
                x: max(0, rect.midX - v.bounds.width/2),
                y: max(0, rect.minY - v.bounds.height - 4),
                width: min(v.bounds.width, (containerView?.bounds.width ?? v.bounds.width) - 4),
                height: v.bounds.height
            )
        }
    }

    private func iouRect(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let inter = a.intersection(b)
        if inter.isNull { return 0 }
        let interA = inter.width * inter.height
        let unionA = a.width * a.height + b.width * b.height - interA
        if unionA <= 0 { return 0 }
        return interA / unionA
    }
    
    // LiDAR: median-of-3x3 around a normalized [0,1] point to reduce edge noise
    private func medianDepthAtNormalizedPoint(
        depthMap: CVPixelBuffer,
        nx: CGFloat, ny: CGFloat
    ) -> Float? {
        CVPixelBufferLockBaseAddress(depthMap, [])
        defer { CVPixelBufferUnlockBaseAddress(depthMap, []) }

        let w = CVPixelBufferGetWidth(depthMap)
        let h = CVPixelBufferGetHeight(depthMap)
        guard let base = CVPixelBufferGetBaseAddress(depthMap) else { return nil }
        let ptr = base.assumingMemoryBound(to: Float32.self)

        // clamp normalized -> pixel
        let px = max(0, min(w - 1, Int(round(nx * CGFloat(w)))))
        let py = max(0, min(h - 1, Int(round(ny * CGFloat(h)))))

        var vals: [Float] = []
        vals.reserveCapacity(9)
        for dy in -1...1 {
            for dx in -1...1 {
                let x = max(0, min(w - 1, px + dx))
                let y = max(0, min(h - 1, py + dy))
                let z = ptr[y * w + x]
                if z.isFinite && z > 0 { vals.append(z) }
            }
        }
        guard !vals.isEmpty else { return nil }
        vals.sort()
        return vals[vals.count / 2]
    }

    // Depth unprojection with optional overrideZ (use median-filtered LiDAR when provided)
    private func unprojectDepth(
        at point: CGPoint,
        in frame: ARFrame,
        viewSize: CGSize,
        overrideZ: Float? = nil
    ) -> simd_float3? {
        let dz: Float
        if let z = overrideZ {
            dz = z
        } else {
            guard let sceneDepth = frame.sceneDepth else { return nil }
            let map = sceneDepth.depthMap
            let w = CVPixelBufferGetWidth(map)
            let h = CVPixelBufferGetHeight(map)
            let x = Int(point.x * CGFloat(w) / viewSize.width)
            let y = Int(point.y * CGFloat(h) / viewSize.height)
            guard x >= 0, y >= 0, x < w, y < h else { return nil }

            CVPixelBufferLockBaseAddress(map, [])
            defer { CVPixelBufferUnlockBaseAddress(map, []) }
            guard let base = CVPixelBufferGetBaseAddress(map) else { return nil }
            let ptr = base.assumingMemoryBound(to: Float32.self)
            let sampled = ptr[y * w + x]
            if !sampled.isFinite || sampled <= 0 { return nil }
            dz = sampled
        }

        // Map view-space point into image pixels for intrinsics
        let res = frame.camera.imageResolution
        let pu = Float(point.x) * Float(res.width) / Float(viewSize.width)
        let pv = Float(point.y) * Float(res.height) / Float(viewSize.height)
        let K = frame.camera.intrinsics
        let fx = K[0][0], fy = K[1][1]
        let cx = K[0][2], cy = K[1][2]
        let xC = (pu - cx)/fx * dz
        let yC = (pv - cy)/fy * dz
        let camPt = simd_float4(xC, yC, dz, 1)
        let world = frame.camera.transform * camPt
        return simd_make_float3(world.x, world.y, world.z)
    }


    // MARK: - Public checkpoint APIs
    func userDidTapCheckpoint() {
        guard isEvaluating,
              var data = trialData,
              let origin = startPosition,
              let camPos = lastCameraPosition,
              let geo = currentGeo else { return }

        let newIndex = NavigationLogger.logCheckpoint(into: &data,
                                                     originAR: origin,
                                                     camPos: camPos,
                                                     geo: geo,
                                                     nextSegmentIndex: nextSegmentIndex,
                                                     totalSegments: totalSegments)
        trialData = data

        // snapshot CoreLocation for this checkpoint (use index BEFORE bumping)
        if let cl = lastCoreLocation {
            let ts = iso8601.string(from: Date())
            coreSamples.append(CoreSample(
                step: nextSegmentIndex,
                latitude: cl.coordinate.latitude,
                longitude: cl.coordinate.longitude,
                altitude: cl.altitude,
                timestamp: ts
            ))
        }

        nextSegmentIndex = newIndex
    }

    func userDidTapFinish() {
        guard isEvaluating,
              var data = trialData,
              let origin = startPosition,
              let camPos = lastCameraPosition,
              let geo = currentGeo else { return }

        NavigationLogger.logFinish(into: &data, originAR: origin, camPos: camPos, geo: geo, totalSegments: totalSegments)
        trialData = data
        isEvaluating = false

        if let cl = lastCoreLocation {
            let ts = iso8601.string(from: Date())
            coreSamples.append(CoreSample(
                step: nil,
                latitude: cl.coordinate.latitude,
                longitude: cl.coordinate.longitude,
                altitude: cl.altitude,
                timestamp: ts
            ))
        }
    }

    // MARK: - Networking

    private var kSubmitURL: URL {
        return URL(string: "http://46.212.234.168:80/evaluation/local")!
    }

    /// Build "solution|ground_truth|core" string for all checkpoints, ';' separated.
    private func buildCheckpointsCompactString(from checkpoints: [CheckpointPayload]) -> String {
        func fmt(_ d: Double) -> String {
            // good precision without scientific notation, then trim trailing zeros
            return String(format: "%.12f", d).trimTrailingZeros()
        }

        let parts: [String] = checkpoints.map { cp in
            let sol = cp.solution
            let gt  = cp.ground_truth

            // index safely with defaults
            let s0 = sol.count > 0 ? sol[0] : 0
            let s1 = sol.count > 1 ? sol[1] : 0
            let s2 = sol.count > 2 ? sol[2] : 0

            let g0 = gt.count > 0 ? gt[0] : 0
            let g1 = gt.count > 1 ? gt[1] : 0
            let g2 = gt.count > 2 ? gt[2] : 0

            let solStr = "\(fmt(s0)),\(fmt(s1)),\(fmt(s2))"
            let gtStr  = "\(fmt(g0)),\(fmt(g1)),\(fmt(g2))"

            if let core = cp.core_location {
                let c0 = core.count > 0 ? core[0] : 0
                let c1 = core.count > 1 ? core[1] : 0
                let c2 = core.count > 2 ? core[2] : 0
                let coreStr = "\(fmt(c0)),\(fmt(c1)),\(fmt(c2))"
                return "\(solStr)|\(gtStr)|\(coreStr)"
            } else {
                return "\(solStr)|\(gtStr)"
            }
        }

        return parts.joined(separator: ";")
    }

    /// Internal helper: enrich checkpoints with captured CoreLocation samples by index.
    private func enrichCheckpoints(_ checkpoints: [CheckpointPayload]) -> [CheckpointPayload] {
        let sampleByStep: [Int: CoreSample] = Dictionary(
            uniqueKeysWithValues: coreSamples.compactMap { s in
                guard let step = s.step else { return nil }
                return (step, s)
            }
        )
        return checkpoints.enumerated().map { (idx, cp) in
            var out = cp
            if let sample = sampleByStep[idx + 1] {
                out.core_location = [sample.latitude, sample.longitude, sample.altitude]
                out.core_timestamp = sample.timestamp
            }
            return out
        }
    }

    /// Send using the **structured** JSON body (objects).
    func sendTrial(_ payload: TrialPayload, completion: ((Result<Void, Error>) -> Void)? = nil) {
        let enriched = enrichCheckpoints(payload.checkpoints)
        let finishSample = coreSamples.first(where: { $0.step == nil })

        struct LocalEvalRequest: Codable {
            var location_id: String
            var lighting_condition: String
            var lidar_enabled: Bool
            var scenario_type: String
            var start_solution: [Double]
            var start_ground_truth: [Double]
            var checkpoints: [CheckpointPayload]
            var finish_core_location: [Double]?
            var finish_core_timestamp: String?
        }

        let reqPayload = LocalEvalRequest(
            location_id: payload.location_id,
            lighting_condition: payload.lighting_condition,
            lidar_enabled: payload.lidar_enabled,
            scenario_type: payload.scenario_type,
            start_solution: payload.start_solution,
            start_ground_truth: payload.start_ground_truth,
            checkpoints: enriched,
            finish_core_location: finishSample.map { [$0.latitude, $0.longitude, $0.altitude] },
            finish_core_timestamp: finishSample?.timestamp
        )

        let compact = buildCheckpointsCompactString(from: enriched)
        print("Checkpoint String (sol|gt|core): \(compact)")

        postJSON(reqPayload, completion: completion)
    }

    /// Send using the **compact string** body (for backends that want "sol|gt|core;..." under `checkpoints`).
    func sendTrial(_ payload: TrialPayload,
                   checkpointsString: String,
                   completion: ((Result<Void, Error>) -> Void)? = nil) {

        struct LocalEvalRequest: Codable {
            var location_id: String
            var lighting_condition: String
            var lidar_enabled: Bool
            var scenario_type: String
            var start_solution: [Double]
            var start_ground_truth: [Double]
            var checkpoints: String
            var checkpoints_objects: [CheckpointPayload]?
        }

        let reqPayload = LocalEvalRequest(
            location_id: payload.location_id,
            lighting_condition: payload.lighting_condition,
            lidar_enabled: payload.lidar_enabled,
            scenario_type: payload.scenario_type,
            start_solution: payload.start_solution,
            start_ground_truth: payload.start_ground_truth,
            checkpoints: checkpointsString,
            checkpoints_objects: payload.checkpoints
        )

        print("Checkpoint String (sol|gt|core) SENT: \(checkpointsString)")
        postJSON(reqPayload, completion: completion)
    }

    // MARK: Shared network posting
    private func postJSON<T: Codable>(_ bodyObj: T, completion: ((Result<Void, Error>) -> Void)?) {
        do {
            let encoder = JSONEncoder()
            let body = try encoder.encode(bodyObj)
            if let out = String(data: body, encoding: .utf8) {
                print("Outgoing JSON:\n\(out)")
            }
            var req = URLRequest(url: kSubmitURL)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = body

            DispatchQueue.main.async { [weak self] in self?.lastSendStatus = "Sending..." }

            let task = URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
                DispatchQueue.main.async {
                    guard let self = self else {
                        completion?(.failure(NSError(domain: "vm-deallocated", code: -1)))
                        return
                    }
                    if let error = error {
                        self.lastSendStatus = "Network error: \(error.localizedDescription)"
                        completion?(.failure(error)); return
                    }
                    if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                        var serverMsg = "HTTP \(http.statusCode)"
                        if let d = data {
                            if let json = try? JSONSerialization.jsonObject(with: d, options: []) {
                                serverMsg += " - \(json)"
                            } else if let str = String(data: d, encoding: .utf8) {
                                serverMsg += " - \(str)"
                            }
                        }
                        print("Server error: \(serverMsg)")
                        self.lastSendStatus = "Server error: \(http.statusCode)"
                        completion?(.failure(NSError(domain: "http", code: http.statusCode,
                                                     userInfo: [NSLocalizedDescriptionKey: serverMsg])))
                        return
                    }
                    self.lastSendStatus = "Sent successfully"
                    completion?(.success(()))
                }
            }
            task.resume()
        } catch {
            DispatchQueue.main.async { [weak self] in
                self?.lastSendStatus = "Encoding error: \(error.localizedDescription)"
                completion?(.failure(error))
            }
        }
    }

    // MARK: - Public helpers for heading calibration

    func calibrateHeadingSoCurrentIsZero() {
        guard let h = latestHeading else { return }
        headingOffsetDegrees = -h.trueHeading
        print("[NavigationViewModel] calibrated heading offset = \(headingOffsetDegrees)°")
    }

    func clearHeadingCalibration() {
        headingOffsetDegrees = 0.0
        print("[NavigationViewModel] cleared heading calibration")
    }

    // MARK: - Helpers
    func currentGeoAsWaypoint() -> Waypoint? {
        guard let g = currentGeo else { return nil }
        return Waypoint(latitude: g.latitude, longitude: g.longitude)
    }
}

// MARK: - String helper
private extension String {
    func trimTrailingZeros() -> String {
        var s = self
        while s.contains(".") && (s.hasSuffix("0") || s.hasSuffix(".")) {
            if s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast(); break }
        }
        return s
    }
}
