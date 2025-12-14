//
//  ObjectDetectionView.swift
//  RouterLocalization
//
//  Created by Sigve Berg on 31/03/2025.
//

import SwiftUI
import ARKit

struct ObjectDetectionView: UIViewRepresentable {
    @ObservedObject var detectionViewModel: DetectionViewModel
    @EnvironmentObject var appState: AppStateViewModel
    func makeUIView(context: Context) -> ARSCNView {
        let detectionView = ARSCNView(frame: .zero)
        detectionView.session = detectionViewModel.arSession

        // Match the aspect ratio of the camera feed
        detectionView.contentMode = .scaleAspectFit

        // Adjust layer's video gravity
        if let previewLayer = detectionView.layer as? AVCaptureVideoPreviewLayer {
            previewLayer.videoGravity = .resizeAspect
        }

        // Pass the container to ARViewModel
        detectionViewModel.setupARSession(with: detectionView)

        return detectionView
    }

    func updateUIView(_ uiView: ARSCNView, context: Context) {
        uiView.frame = UIScreen.main.bounds
    }
}
