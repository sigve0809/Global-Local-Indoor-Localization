import Foundation
import ARKit
import SwiftUI
import CoreLocation
import CoreGraphics


class CameraKeypointSelectionViewModel: NSObject, ObservableObject, ARSessionDelegate {
    @Published var keypoints: [(CGPoint, simd_float4x4)] = []
    @Published var isSelectionDone = false
    @Published var pnpResponse: PnPResponse?
    
    let arSession = ARSession()
    private var locationManager: LocationManager
    private var arView: ARSCNView?
    
    // Instead of having a local variable, we create a computed property that returns
    // the global map keypoints from our shared AppStateViewModel.
    var globalMapKeypoints: [[Float]] {
        return AppStateViewModel.shared.globalMapKeypoints
    }
    
    init(locationManager: LocationManager) {
        self.locationManager = locationManager
        super.init()
        arSession.delegate = self
    }
    
    func setARView(_ view: ARSCNView) {
        self.arView = view
        print("ARView set in ViewModel")
    }
    
    func startSession() {
        let configuration = ARWorldTrackingConfiguration()
        configuration.worldAlignment = .gravity
        configuration.planeDetection = []
        arSession.run(configuration, options: [.resetTracking, .removeExistingAnchors])
        print("ARSession started for camera keypoint selection")
    }
    
    func addKeypoint(screenLocation: CGPoint) {
        guard let frame = arSession.currentFrame else {
            print("No ARFrame available when adding keypoint")
            return
        }
        keypoints.append((screenLocation, frame.camera.transform))
        print("Keypoint added at \(screenLocation)")
        print(" with camera transform: \(frame.camera.transform)")
    }
    
    func removeLastKeypoint() {
        if !keypoints.isEmpty {
            keypoints.removeLast()
        }
    }
    
    func clearKeypoints() {
        keypoints.removeAll()
        isSelectionDone = false
    }
    func extractCameraMatrix() -> [[Float]]? {
        guard let frame = arSession.currentFrame else {
            return nil
        }
        let intrinsics = frame.camera.intrinsics
        // intrinsics is a simd_float3x3; convert it to a 2D array.
        let row0 = [intrinsics[0,0], intrinsics[0,1], intrinsics[0,2]]
        let row1 = [intrinsics[1,0], intrinsics[1,1], intrinsics[1,2]]
        let row2 = [intrinsics[2,0], intrinsics[2,1], intrinsics[2,2]]
        return [row0, row1, row2]
    }
    func rotationMatrixFromTransform(_ transform: simd_float4x4) -> [[Float]] {
        let rotation = simd_float3x3(rows: [
            transform.columns.0.xyz,
            transform.columns.1.xyz,
            transform.columns.2.xyz
        ])
        return [
            [rotation[0,0], rotation[0,1], rotation[0,2]],
            [rotation[1,0], rotation[1,1], rotation[1,2]],
            [rotation[2,0], rotation[2,1], rotation[2,2]]
        ]
    }
    func runPnPAPI(screenSize: CGSize, completion: @escaping (Result<PnPResponse, Error>) -> Void) {
        // Ensure you have matching numbers of keypoints and at least 4 correspondences.
        guard keypoints.count == AppStateViewModel.shared.globalMapKeypoints.count, keypoints.count >= 4 else {
            completion(.failure(NSError(domain: "Not enough keypoints or mismatch in count", code: -1, userInfo: nil)))
            return
        }
        
        // Extract the camera intrinsics from the current ARFrame.
        let cameraMatrix: [[Float]]
        if let extractedMatrix = extractCameraMatrix() {
            cameraMatrix = extractedMatrix
            print("Extracted Camera Matrix: \(cameraMatrix)")
        } else {
            // Fallback to default dummy values if ARFrame is not available.
            print("using fallback values for camera matrix")
            cameraMatrix = [
                [800, 0, 320],
                [0, 800, 240],
                [0, 0, 1]
            ]
            print("Using fallback Camera Matrix: \(cameraMatrix)")
        }
        
        // Assume no distortion.
        let distCoeffs: [Float] = [0, 0, 0, 0, 0]
        
        // Extract 2D image points from your AR keypoints.
        let imagePoints: [[Float]] = keypoints.map { keypointTuple in
            let pt = keypointTuple.0
            return [Float(pt.x), Float(pt.y)]
        }
        
        // Build the camera orientations array by mapping over keypoints.
        let cameraOrientations: [[[Float]]] = keypoints.map { keypointTuple in
            return rotationMatrixFromTransform(keypointTuple.1)
        }
        
        // Use the global map keypoints from the shared AppState.
        let objectPoints = AppStateViewModel.shared.globalMapKeypoints
        
        let requestData = PnPRequest(
            camera_matrix: cameraMatrix,
            dist_coeffs:   distCoeffs,
            object_points: objectPoints,
            image_points:  imagePoints,
            image_size:    [Float(1080), Float(1080)],
            yaw:           nil,
            pitch:         nil,
            roll:          nil
        )
        
        callPnPAPI(request: requestData) { result in
            DispatchQueue.main.async {
                switch result {
                case .success(let response):
                    self.pnpResponse = response
                    // If your API now returns a global_position, you can update estimatedPosition here.
                    // For example, assuming response.global_position exists:
                    if response.global_position.count >= 2 {
                        let globalPosition = simd_float3(Float(response.global_position[0]), 0.0, Float(response.global_position[1]))
                        AppStateViewModel.shared.estimatedPosition = globalPosition
                        print("Updated estimated global position: \(globalPosition)")
                    }
                    completion(.success(response))
                case .failure(let error):
                    completion(.failure(error))
                }
            }
        }
    }


    func getWorldPositions() -> [simd_float3] {
        return keypoints.map { $0.1.columns.3.xyz }
    }
}
