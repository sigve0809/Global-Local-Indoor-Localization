import SwiftUI

struct ContentView: View {
    // create shared app state directly
    @StateObject var appState = AppStateViewModel.shared

    // these will be created in init() so we can pass dependencies
    @StateObject var locationManager: LocationManager
    @StateObject var navigationViewModel: NavigationViewModel
    @StateObject var detectionViewModel: DetectionViewModel
    @StateObject var localizationViewModel: GlobalLocalizationViewModel
    @StateObject var cameraKeypointViewModel: CameraKeypointSelectionViewModel
    @StateObject var cameraKeypointSingleViewModel: CameraKeypointSelectionSingleViewModel

    init() {
        // initialize things you need to pass into other view models
        let locationManager = LocationManager()

        // NOTE: use the underscore-prefixed StateObject wrappers to initialize them here
        _locationManager = StateObject(wrappedValue: locationManager)

        // Pass the shared appState into NavigationViewModel
        _navigationViewModel = StateObject(wrappedValue: NavigationViewModel(appState: .shared))

        // Other view models
        _detectionViewModel = StateObject(wrappedValue: DetectionViewModel())
        _localizationViewModel = StateObject(wrappedValue: GlobalLocalizationViewModel(locationManager: locationManager))
        _cameraKeypointViewModel = StateObject(wrappedValue: CameraKeypointSelectionViewModel(locationManager: locationManager))
        _cameraKeypointSingleViewModel = StateObject(wrappedValue: CameraKeypointSelectionSingleViewModel())
    }

    var body: some View {
        VStack {
            switch appState.currentPhase {
            case .globalLocalization:
                GlobalLocalizationView(viewModel: localizationViewModel)
                    .environmentObject(appState)

            case .cameraKeypointSelection:
                CameraKeypointSelectionView(viewModel: cameraKeypointViewModel)
                    .environmentObject(appState)

            case .cameraKeypointSelectionSingle:
                CameraKeypointSelectionSingleView(viewModel: cameraKeypointSingleViewModel)
                    .environmentObject(appState)

            case .localizationResult:
                LocalizationResultView(viewModel: localizationViewModel)
                    .environmentObject(appState)

            case .navigation:
                
                ARWithOverlayMap(viewModel: navigationViewModel)
                    .environmentObject(appState)
                    .environmentObject(locationManager)  

            case .detection:
                ObjectDetectionView(detectionViewModel: detectionViewModel)
                    .environmentObject(appState)
            }
        }
    }
}
