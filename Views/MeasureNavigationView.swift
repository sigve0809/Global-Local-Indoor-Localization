import SwiftUI
import ARKit

struct MeasureNavigationView: UIViewRepresentable {
    @ObservedObject var viewModel: NavigationViewModel

    func makeUIView(context: Context) -> ARSCNView {
      let sceneView = ARSCNView(frame: .zero)
      sceneView.session = viewModel.arSession
      sceneView.automaticallyUpdatesLighting = true
      sceneView.debugOptions = [.showFeaturePoints]

      DispatchQueue.main.async {
        viewModel.setupARSession(in: sceneView)
      }

      return sceneView
    }

    func updateUIView(_ uiView: ARSCNView, context: Context) {
        // Keep session attached in case update swapped viewModel.session
        if uiView.session !== viewModel.arSession {
            uiView.session = viewModel.arSession
        }
       
    }

    static func dismantleUIView(_ uiView: ARSCNView, coordinator: ()) {
        uiView.session.pause()
    }
}
