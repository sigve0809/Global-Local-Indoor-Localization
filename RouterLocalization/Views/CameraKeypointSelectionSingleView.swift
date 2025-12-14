// CameraKeypointSelectionSingleView.swift
import SwiftUI
import ARKit

struct CameraKeypointSelectionSingleView: View {
  @ObservedObject var viewModel: CameraKeypointSelectionSingleViewModel
  @EnvironmentObject var appState: AppStateViewModel
  @State private var currentTap: CGPoint?

  // Config sheet state
  @State private var showConfigSheet: Bool = false
  @State private var showAlert: Bool = false
  @State private var alertMessage: String = ""

  // These are the *live* values used when running PnP; edited inside the sheet
  @State private var evalEnabled: Bool = false
  @State private var locationIDText: String = "test-location-001"
  @State private var conditionText: String = "Indoor-HighFeatures"
  @State private var gtLatText: String = "59.943689"
  @State private var gtLonText: String = "10.718361"
  @State private var gtAltText: String = "0.0"

  // Allow both labeled & unlabeled initialization
  init(viewModel: CameraKeypointSelectionSingleViewModel) {
    self.viewModel = viewModel
  }
  init(_ viewModel: CameraKeypointSelectionSingleViewModel) {
    self.viewModel = viewModel
  }

  var body: some View {
    VStack(spacing: 12) {
      HStack {
        Spacer()
        // Configure button — opens the modal sheet
        Button(action: { showConfigSheet = true }) {
          Text("Configure Eval")
            .font(.subheadline)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(UIColor.systemGray5))
            .cornerRadius(8)
        }
        .padding(.trailing, 12)
      }

      if let image = viewModel.staticImage {
        // DISPLAY MODE
        let screenW = UIScreen.main.bounds.width
        let imgH    = image.size.height / image.size.width * screenW

        GeometryReader { geo in
          let viewSize = CGSize(width: screenW, height: imgH)

          ZStack {
            // 1) show the still
            Image(uiImage: image)
              .resizable()
              .scaledToFit()
              .frame(width: screenW, height: imgH)
              .contentShape(Rectangle())
              .gesture(
                DragGesture(minimumDistance: 0)
                  .onChanged { v in currentTap = v.location }
              )

            // 2) live red tap
            if let tap = currentTap {
              Circle()
                .fill(Color.red)
                .frame(width: 4, height: 4)
                .position(tap)
            }

            // 3) confirmed blue taps
            ForEach(viewModel.rawKeypoints.indices, id: \.self) { i in
              if let pt = viewModel.viewPoint(
                   from: viewModel.rawKeypoints[i],
                   in: viewSize)
              {
                Circle()
                  .fill(Color.blue)
                  .frame(width: 4, height: 4)
                  .position(pt)
              }
            }
          }
          .frame(width: screenW, height: imgH)
        }
        .frame(height: image.size.height / image.size.width * screenW)

        // Confirm / Remove
        HStack(spacing:20) {
          Button(action: {
            guard
              let tap = currentTap,
              let raw = viewModel.rawPixelPoint(
                from: tap,
                in: CGSize(width: screenW, height: image.size.height / image.size.width * screenW)
              )
            else { return }
            viewModel.addKeypoint(at: raw)
            currentTap = nil
          }) {
            Text("Confirm Keypoint")
          }
          .disabled(currentTap == nil)

          Button(action: {
            viewModel.rawKeypoints.popLast()
          }) {
            Text("Remove Last")
          }
          .disabled(viewModel.rawKeypoints.isEmpty)
        }
        .padding()

        // Run PnP + optionally POST combined evaluation
        Button(action: {
          // parse GT only when evaluation enabled
          var gt: (Double,Double,Double)? = nil
          if evalEnabled {
            guard let lat = Double(gtLatText),
                  let lon = Double(gtLonText),
                  let alt = Double(gtAltText) else {
              alertMessage = "Invalid ground-truth coordinates. Please enter numeric values in the config."
              showAlert = true
              return
            }
            gt = (lat, lon, alt)
          }

          viewModel.runPnPAndPostCombined(
            locationID: locationIDText,
            condition: conditionText,
            groundTruth: gt,
            evaluate: evalEnabled
          ) { result in
            DispatchQueue.main.async {
              switch result {
              case .success:
                print("PnP completed (and posted if enabled).")
                appState.goToResult()
              case .failure(let err):
                alertMessage = "Operation failed: \(err.localizedDescription)"
                showAlert = true
              }
            }
          }
        }) {
          Text("Run PnP")
            .frame(maxWidth: .infinity)
            .padding()
            .background(Color.accentColor)
            .foregroundColor(.white)
            .cornerRadius(8)
        }
        .padding(.horizontal)

      } else {
        // AR PREVIEW MODE
        ARPreviewView(session: viewModel.arSession)
          .frame(height:300)
        Button(action: {
          viewModel.capturePhoto()
        }) {
          Text("Take Picture")
            .frame(maxWidth: .infinity)
            .padding()
            .background(Color(UIColor.systemGray4))
            .cornerRadius(8)
        }
        .padding(.horizontal)
      }
    }
    .sheet(isPresented: $showConfigSheet) {
      ConfigSheetView(
        isPresented: $showConfigSheet,
        evalEnabled: $evalEnabled,
        locationIDText: $locationIDText,
        conditionText: $conditionText,
        gtLatText: $gtLatText,
        gtLonText: $gtLonText,
        gtAltText: $gtAltText
      )
    }
    .alert(isPresented: $showAlert) {
      Alert(title: Text("Notice"), message: Text(alertMessage), dismissButton: .default(Text("OK")))
    }
  }
}

// MARK: - Config sheet

private struct ConfigSheetView: View {
  @Binding var isPresented: Bool
  @Binding var evalEnabled: Bool
  @Binding var locationIDText: String
  @Binding var conditionText: String
  @Binding var gtLatText: String
  @Binding var gtLonText: String
  @Binding var gtAltText: String

  @State private var localGTLat: String = ""
  @State private var localGTLon: String = ""
  @State private var localGTAlt: String = ""
  @State private var localLocID: String = ""
  @State private var localCondition: String = ""
  @State private var localEvalEnabled: Bool = false
  @State private var showValidationError: Bool = false
  @State private var validationMessage: String = ""

  var body: some View {
    NavigationView {
      Form {
        Section(header: Text("Evaluation")) {
          Toggle("Enable evaluation (POST results)", isOn: $localEvalEnabled)
        }

        Section(header: Text("Metadata")) {
          TextField("Location ID", text: $localLocID)
          TextField("Condition", text: $localCondition)
        }

        if localEvalEnabled {
          Section(header: Text("Ground truth (lat, lon, alt)")) {
            TextField("Latitude", text: $localGTLat)
              .keyboardType(.decimalPad)
            TextField("Longitude", text: $localGTLon)
              .keyboardType(.decimalPad)
            TextField("Altitude", text: $localGTAlt)
              .keyboardType(.decimalPad)
          }
        }
      }
      .navigationBarTitle("Evaluation config", displayMode: .inline)
      .navigationBarItems(
        leading:
          Button("Cancel") {
            isPresented = false
          },
        trailing:
          Button("Save") {
            // Validate & copy back to parent bindings
            if localLocID.trimmingCharacters(in: .whitespaces).isEmpty {
              validationMessage = "Location ID cannot be empty."
              showValidationError = true
              return
            }

            if localEvalEnabled {
              guard Double(localGTLat) != nil,
                    Double(localGTLon) != nil,
                    Double(localGTAlt) != nil else {
                validationMessage = "Ground truth must be numeric."
                showValidationError = true
                return
              }
            }

            // Save
            locationIDText = localLocID
            conditionText = localCondition
            evalEnabled = localEvalEnabled
            if localEvalEnabled {
              gtLatText = localGTLat
              gtLonText = localGTLon
              gtAltText = localGTAlt
            }
            isPresented = false
          }
      )
      .onAppear {
        // initialize local editor values from bindings
        self.localLocID = self.locationIDText
        self.localCondition = self.conditionText
        self.localGTLat = self.gtLatText
        self.localGTLon = self.gtLonText
        self.localGTAlt = self.gtAltText
        self.localEvalEnabled = self.evalEnabled
      }
      .alert(isPresented: $showValidationError) {
        Alert(title: Text("Validation error"), message: Text(validationMessage), dismissButton: .default(Text("OK")))
      }
    }
  }
}

// ARPreviewView stays the same
struct ARPreviewView: UIViewRepresentable {
  let session: ARSession
  func makeUIView(context: Context) -> ARSCNView {
    let v = ARSCNView()
    v.session = session
    v.autoenablesDefaultLighting = true
    return v
  }
  func updateUIView(_ uiView: ARSCNView, context: Context) {}
}
