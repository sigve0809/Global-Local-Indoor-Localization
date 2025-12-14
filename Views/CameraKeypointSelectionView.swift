import SwiftUI

struct CameraKeypointSelectionView: View {
    @ObservedObject var viewModel: CameraKeypointSelectionViewModel
    @EnvironmentObject var appState: AppStateViewModel

    var body: some View {
        VStack {
            Text("Select Keypoints in Camera")
                .font(.headline)
                .padding()

            ARCameraFeedView(viewModel: viewModel)
                .frame(height: 400)
                .overlay(
                    ForEach(viewModel.keypoints.indices, id: \.self) { index in
                        Circle()
                            .fill(Color.blue)
                            .frame(width: 10, height: 10)
                            .position(viewModel.keypoints[index].0)
                    }
                )

            HStack {
                Button("Remove Last") {
                    viewModel.removeLastKeypoint()
                }
                .disabled(viewModel.keypoints.isEmpty)
                .padding()

                Button("Compute Global Pose") {
                    // Assume your AR view size is known. Adjust as needed.
                    let screenSize = CGSize(width: 400, height: 400)
                    viewModel.runPnPAPI(screenSize: screenSize) { result in
                        DispatchQueue.main.async {
                            switch result {
                            case .success(let response):
                                print("PnP API returned:")
                                print("Rotation Vector: \(response.rotation_vector)")
                                print("Translation Vector: \(response.global_position)")
                                viewModel.pnpResponse = response
                                appState.goToResult()
                            case .failure(let error):
                                print("Error from PnP API: \(error.localizedDescription)")
                            }
                        }
                    }
                }
                .padding()
            }
        }
        .onAppear {
            viewModel.startSession()
        }
    }
}
