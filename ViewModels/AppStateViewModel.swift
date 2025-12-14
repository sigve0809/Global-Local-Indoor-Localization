import Foundation
import SwiftUI
import simd
import CoreLocation
import UIKit
import CoreGraphics
struct MapSnapshotData {
    var image: UIImage
    var size: CGSize       // e.g., 600x600 pixels
    var center: CLLocationCoordinate2D
    var zoom: Int
}

enum AppPhase {
    case globalLocalization, cameraKeypointSelection, localizationResult, navigation, detection, cameraKeypointSelectionSingle
}

class AppStateViewModel: ObservableObject {
    static let shared = AppStateViewModel()
    
    @Published var currentPhase: AppPhase = .navigation
    @Published var estimatedPosition: simd_float3? = nil
    @Published var startingTransform: simd_float4x4? = nil
    @Published var globalMapKeypoints: [[Float]] = []  // Global 3D keypoints from the map
    @Published var mapSnapshotData: MapSnapshotData? = nil  // Snapshot data
    
    private init() {} // Enforces the singleton pattern

    func goToNavigation(with transform: simd_float4x4) {
        self.startingTransform = transform
        self.currentPhase = .navigation
    }
    
    func goToDetection() {
        self.currentPhase = .detection
    }
    
    func goToResult() {
        self.currentPhase = .localizationResult
    }
    
    func goToCameraKeypointSelection() {
        self.currentPhase = .cameraKeypointSelection
    }
    func goToCameraKeypointSelectionSingle() {
        self.currentPhase = .cameraKeypointSelectionSingle
    }
    
    func reset() {
        self.currentPhase = .globalLocalization
        self.estimatedPosition = nil
        self.startingTransform = nil
    }
}
