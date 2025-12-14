import SwiftUI
import ARKit

struct ARCameraFeedView: UIViewRepresentable {
    @ObservedObject var viewModel: CameraKeypointSelectionViewModel

    func makeUIView(context: Context) -> ARSCNView {
        let arView = ARSCNView(frame: .zero)
        arView.session = viewModel.arSession
        arView.delegate = context.coordinator
        arView.scene = SCNScene()
        
        arView.autoenablesDefaultLighting = true
        arView.automaticallyUpdatesLighting = true
        arView.isUserInteractionEnabled = true
        
        // Use a tap gesture recognizer.
        let tapGesture = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tapGesture.cancelsTouchesInView = false
        arView.addGestureRecognizer(tapGesture)
        
        viewModel.setARView(arView)
        return arView
    }
    func updateUIView(_ uiView: ARSCNView, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(viewModel: viewModel)
    }

    class Coordinator: NSObject, ARSCNViewDelegate {
        let viewModel: CameraKeypointSelectionViewModel

        init(viewModel: CameraKeypointSelectionViewModel) {
            self.viewModel = viewModel
        }

        @objc func handleTap(_ sender: UITapGestureRecognizer) {
            let location = sender.location(in: sender.view)
            print("Tap detected at: \(location)")
            viewModel.addKeypoint(screenLocation: location)
        }
    }
}
