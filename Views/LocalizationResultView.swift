import SwiftUI
import MapKit
import simd

struct LocalizationResultView: View {
    @ObservedObject var viewModel: GlobalLocalizationViewModel
    @EnvironmentObject var appState: AppStateViewModel

    // Compute a geographic coordinate from the API global position.
    // For demonstration, we assume that estimatedPosition (simd_float3) holds [latitude, _, longitude]
    var computedCoordinate: CLLocationCoordinate2D? {
        if let globalPos = appState.estimatedPosition {
            // Naively assume globalPos.x is latitude and globalPos.z is longitude.
            let latitude = Double(globalPos.x)
            let longitude = Double(globalPos.z)
            return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }
        return nil
    }
    
    // Compute the position of the marker in snapshot pixel coordinates.
    var markerPosition: CGPoint? {
        guard let computedCoord = computedCoordinate,
              let base = viewModel.snapshotCenter else { return nil }
        
        // Convert the base coordinate (snapshot center) to pixel coordinates.
        let basePixel = viewModel.latLonToPixels(lat: base.latitude, lon: base.longitude, zoom: viewModel.snapshotZoom)
        // Convert the computed coordinate to pixel coordinates.
        let markerPixel = viewModel.latLonToPixels(lat: computedCoord.latitude, lon: computedCoord.longitude, zoom: viewModel.snapshotZoom)
        
        // Calculate the offset from the snapshot center.
        let offsetX = markerPixel.x - basePixel.x
        let offsetY = markerPixel.y - basePixel.y
        
        // Assuming the snapshot image is displayed at its original size (600x600),
        // its center is at (300, 300).
        let displayedCenter = CGPoint(x: viewModel.snapshotSize.width / 2,
                                      y: viewModel.snapshotSize.height / 2)
        // Marker position on the displayed image.
        return CGPoint(x: displayedCenter.x + offsetX, y: displayedCenter.y + offsetY)
    }

    var body: some View {
        VStack(spacing: 20) {
            Text("Localization Result")
                .font(.title2)
            
            if let snapshotImage = viewModel.mapImage {
                ZStack {
                    // Display the saved snapshot image.
                    Image(uiImage: snapshotImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: viewModel.snapshotSize.width, height: viewModel.snapshotSize.height)
                    
                    // Overlay a marker at the computed position.
                    if let markerPos = markerPosition {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 8, height: 8)
                            .position(markerPos)
                    }
                }
                if let coordinate = computedCoordinate {
                    Text(String(format: "Computed Position: Lat: %.6f, Lon: %.6f", coordinate.latitude, coordinate.longitude))
                } else {
                    Text("Computed Position: Not available")
                }
            } else {
                Text("Map image not available")
            }
            
            Text("Matched Keypoints: \(viewModel.mapKeypoints.count)")
            
            HStack {
                Button("Retry") {
                    viewModel.resetKeypoints()
                    appState.reset()
                }
                .padding()
                
                Button("Continue to Navigation") {
                    // For navigation, you might convert the computed coordinate into a transform.
                    if let coordinate = computedCoordinate {
                        // Here we use a simple translation-only transform.
                        let transform = simd_float4x4(translation: simd_float3(Float(coordinate.latitude), 0.0, Float(coordinate.longitude)))
                        appState.goToNavigation(with: transform)
                    }
                }
                .disabled(computedCoordinate == nil)
                .padding()
            }
        }
        .padding()
    }
}

struct MapAnnotationItem: Identifiable {
    let id = UUID()
    let coordinate: CLLocationCoordinate2D
}

extension simd_float4x4 {
    // Helper initializer to create a translation-only transform.
    init(translation: simd_float3) {
        self.init(rows: [
            simd_float4(1, 0, 0, 0),
            simd_float4(0, 1, 0, 0),
            simd_float4(0, 0, 1, 0),
            simd_float4(translation.x, translation.y, translation.z, 1)
        ])
    }
}
