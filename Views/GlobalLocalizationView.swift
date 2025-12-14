import SwiftUI
import MapKit

struct GlobalLocalizationView: View {
    @ObservedObject var viewModel: GlobalLocalizationViewModel
    @EnvironmentObject var appState: AppStateViewModel
    
    // currentKeypoint is stored in snapshot coordinate space (600×600)
    @State private var currentKeypoint: CGPoint? = nil
    
    var body: some View {
        VStack {
            Text("Select Map Keypoints")
                .font(.headline)
                .font(.headline)
                .padding(.top)
            
            if let image = viewModel.mapImage {
                GeometryReader { geo in
                    let containerWidth = geo.size.width
                    let displayedSize = CGSize(width: containerWidth, height: containerWidth)
                    
                    ZStack {
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: displayedSize.width, height: displayedSize.height)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        let scaleX = 600 / displayedSize.width
                                        let scaleY = 600 / displayedSize.height
                                        let snapshotPoint = CGPoint(x: value.location.x * scaleX,
                                                                    y: value.location.y * scaleY)
                                        currentKeypoint = snapshotPoint
                                        print("Displayed: \(value.location) → Snapshot: \(snapshotPoint)")
                                    }
                            )
                        
                        ForEach(viewModel.mapKeypoints.indices, id: \.self) { index in
                            let pt = viewModel.mapKeypoints[index]
                            let displayPoint = CGPoint(x: pt.x * displayedSize.width / 600,
                                                       y: pt.y * displayedSize.height / 600)
                            Circle()
                                .fill(Color.blue)
                                .frame(width: 2, height: 2)
                                .position(displayPoint)
                        }
                        
                        if let current = currentKeypoint {
                            let displayPoint = CGPoint(x: current.x * displayedSize.width / 600,
                                                       y: current.y * displayedSize.height / 600)
                            Circle()
                                .fill(Color.red)
                                .frame(width: 3, height: 3)
                                .position(displayPoint)
                        }
                    }
                    .frame(width: displayedSize.width, height: displayedSize.height)
                }
                .frame(maxWidth: .infinity)
                .frame(height: UIScreen.main.bounds.width)
                
                HStack {
                    Button("Confirm Keypoint") {
                        if let point = currentKeypoint {
                            viewModel.addMapKeypoint(at: point, in: CGSize(width: 600, height: 600))
                            currentKeypoint = nil
                        }
                    }
                    .disabled(currentKeypoint == nil)
                    .padding()
                    
                    Button("Remove Last") {
                        viewModel.removeLastMapKeypoint()
                    }
                    .disabled(viewModel.mapKeypoints.isEmpty)
                    .padding()
                    
                    Button("Done") {
                        viewModel.isMapKeypointSelectionDone = true
                        // Update shared AppState with global map keypoints.
                        appState.globalMapKeypoints = viewModel.mapCoordinates.map { coordinate in
                            // Convert CLLocationCoordinate2D to [Float] (assuming Z = 0 for the map).
                            [Float(coordinate.latitude), Float(coordinate.longitude), Float(coordinate.altitude)]
                        }
                        
                        appState.goToCameraKeypointSelectionSingle()
                        //appState.goToCameraKeypointSelection()
                    }
                    .padding()
                }
            } else {
                ProgressView("Loading map...")
                    .padding()
            }
            
            Divider().padding(.vertical, 10)
            
            
        }
        .padding()
        .onAppear {
            viewModel.tryLoadMap()
        }
    }
}
