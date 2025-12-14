//
//  ARWithOverlayMap.swift
//  RouterLocalization
//

import SwiftUI
import ARKit
import MapKit
import CoreLocation

// Local helper used only in this view
struct CheckpointRow: Hashable {
    var solutionText: String
    var groundText: String
    var coreText: String
}

struct ARWithOverlayMap: View {
    @ObservedObject var viewModel: NavigationViewModel
    @EnvironmentObject var appState: AppStateViewModel
    @EnvironmentObject var locationManager: LocationManager

    @State private var region = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 59.95247036310575, longitude: 10.749646625726239),
        span: MKCoordinateSpan(latitudeDelta: 0.0005, longitudeDelta: 0.0005)
    )

    @State private var showSendSheet = false
    @State private var locationID = ""
    @State private var lightingCondition = "normal"
    @State private var lidarEnabled = true
    @State private var scenarioType = "Indoor-HighFeatures"
    @State private var startPointText = ""
    @State private var checkpointRows: [CheckpointRow] = []
    @State private var sendInProgress = false
    @State private var sendMessage: String?

    // Stable annotation list: prevents disappearing marker
    private var annotations: [LocationAnnotation] {
        guard let coord = viewModel.currentGeo else { return [] }
        return [LocationAnnotation(id: "solution-marker", coordinate: coord)]
    }

    private let plannedWaypoints: [CLLocationCoordinate2D] = [
        .init(latitude: 59.943884, longitude: 10.718718),
        .init(latitude: 59.943905, longitude: 10.718658),
        .init(latitude: 59.912450, longitude: 10.736700),
        .init(latitude: 59.912500, longitude: 10.737200)
    ]

    var body: some View {
        ZStack {
            MeasureNavigationView(viewModel: viewModel)
                .ignoresSafeArea()
                .frame(maxWidth: .infinity)
                .aspectRatio(3 / 4, contentMode: .fit)

            // Mini-map showing current (solution) position
            Map(coordinateRegion: $region, annotationItems: annotations) { item in
                MapMarker(coordinate: item.coordinate, tint: .red)
            }
            .frame(width: 200, height: 200)
            .opacity(0.4)
            .cornerRadius(12)
            .padding()

            // --- UI Overlay Buttons ---
            VStack {
                HStack {
                    Button(action: { showSendSheet = true }) {
                        Label("Prepare / Send", systemImage: "paperplane.fill")
                            .padding(8)
                            .background(Color.blue.opacity(0.9))
                            .foregroundColor(.white)
                            .cornerRadius(8)
                    }
                    .padding()
                    Spacer()
                }
                Spacer()

                HStack {
                    Button(action: addCheckpoint) {
                        Text("Checkpoint")
                            .font(.headline)
                            .foregroundColor(.white)
                            .padding()
                            .background(Color.blue.opacity(0.8))
                            .cornerRadius(8)
                    }
                    .padding(.leading, 20)

                    Spacer()

                    Button(action: { viewModel.userDidTapFinish() }) {
                        Text("Finish")
                            .font(.headline)
                            .foregroundColor(.white)
                            .padding()
                            .background(Color.red.opacity(0.8))
                            .cornerRadius(8)
                    }
                    .padding(.trailing, 20)
                }
                .padding(.bottom, 20)
            }

           
            VStack {
                HStack {
                    Spacer()
                    VStack(alignment: .trailing) {
                        Text("Distance: \(viewModel.currentDistance.map { String(format: "%.2fm", $0) } ?? "--")")
                        Text("Bearing: \(viewModel.currentBearing.map { String(format: "%.0f°", $0) } ?? "--")")
                        Text(viewModel.lastSendStatus ?? "")
                            .font(.caption)
                            .foregroundColor(.gray)
                    }
                    .padding(8)
                    .background(Color(.systemBackground).opacity(0.6))
                    .cornerRadius(8)
                    .padding()
                }
                Spacer()
            }
            // Display confirmation after send
                        if let message = sendMessage {
                            VStack {
                                Spacer()
                                Text(message)
                                    .font(.headline)
                                    .foregroundColor(message.contains("✅") ? .green : .red)
                                    .padding()
                                    .background(Color(.systemBackground).opacity(0.9))
                                    .cornerRadius(10)
                                    .padding(.bottom, 40)
                            }
                            .transition(.opacity)
                        }
        }

        // Keep map centered on solution position (viewModel.currentGeo)
        .onReceive(viewModel.$currentGeo) { geo in
            guard !showSendSheet, let coord = geo else { return }
            region.center = coord
            if startPointText.isEmpty {
                startPointText = "\(coord.latitude),\(coord.longitude)"
            }
        }

        .onAppear {
            viewModel.startEvaluation(
                plannedWaypoints: plannedWaypoints,
                smoothingAlpha: 0.05,
                yoloThreshold: 0.7,
                lidarEnabled: true,
                scenarioType: "Indoor-HighFeatures"
            )
        }

        .sheet(isPresented: $showSendSheet) {
            SendSheet(
                locationID: locationID,
                lightingCondition: lightingCondition,
                lidarEnabled: lidarEnabled,
                scenarioType: scenarioType,
                startPointText: startPointText,
                checkpointRows: checkpointRows,
                onCancel: { showSendSheet = false },
                onSubmit: { vals in
                    locationID = vals.locationID
                    lightingCondition = vals.lightingCondition
                    lidarEnabled = vals.lidarEnabled
                    scenarioType = vals.scenarioType
                    startPointText = vals.startPointText
                    checkpointRows = vals.checkpointRows
                    sendPayload()
                    showSendSheet = false
                },
                captureCurrent: captureCurrentCheckpoint
            )
        }

        .onChange(of: showSendSheet) { open in
            if open {
                viewModel.pauseForSheet()
            } else {
                viewModel.resumeAfterSheet()
            }
        }

        // Disable animations while editing text (reduces lag)
        .animation(nil, value: showSendSheet)
    }

    
    private func addCheckpoint() {
        viewModel.userDidTapCheckpoint()

        let sol = viewModel.currentGeo.map { "\($0.latitude),\($0.longitude)" } ?? ""
        let core = locationManager.currentLocation.map {
            "\($0.coordinate.latitude),\($0.coordinate.longitude),\($0.altitude)"
        } ?? ""
        checkpointRows.append(CheckpointRow(solutionText: sol, groundText: "", coreText: core))
    }

    private func captureCurrentCheckpoint() -> CheckpointRow {
        let sol = viewModel.currentGeo.map { "\($0.latitude),\($0.longitude)" } ?? ""
        let core = locationManager.currentLocation.map {
            "\($0.coordinate.latitude),\($0.coordinate.longitude),\($0.altitude)"
        } ?? ""
        return CheckpointRow(solutionText: sol, groundText: "", coreText: core)
    }

    private func parseCoordText(_ s: String) -> Waypoint? {
        let parts = s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2,
              let lat = Double(parts[0]),
              let lon = Double(parts[1]) else { return nil }
        return Waypoint(latitude: lat, longitude: lon)
    }

    private func parseCoord3Text(_ s: String) -> (Double, Double, Double)? {
        let parts = s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 3,
              let lat = Double(parts[0]),
              let lon = Double(parts[1]),
              let alt = Double(parts[2]) else { return nil }
        return (lat, lon, alt)
    }

    private func buildCheckpointString(_ rows: [CheckpointRow]) -> String {
        func fmt(_ d: Double) -> String { String(format: "%.12f", d) }
        return rows.compactMap { r -> String? in
            guard let sol = parseCoordText(r.solutionText) else { return nil }
            let gt = parseCoordText(r.groundText) ?? sol
            let solStr = "\(fmt(sol.latitude)),\(fmt(sol.longitude)),0.0"
            let gtStr = "\(fmt(gt.latitude)),\(fmt(gt.longitude)),0.0"
            if let c = parseCoord3Text(r.coreText) {
                let coreStr = "\(fmt(c.0)),\(fmt(c.1)),\(fmt(c.2))"
                return "\(solStr)|\(gtStr)|\(coreStr)"
            }
            return "\(solStr)|\(gtStr)"
        }.joined(separator: ";")
    }

    private func sendPayload() {
        sendInProgress = true
        sendMessage = nil

        let locId = locationID.trimmingCharacters(in: .whitespaces)
        guard !locId.isEmpty else {
            sendMessage = "Location id required."
            sendInProgress = false
            return
        }
        guard let startGT = parseCoordText(startPointText) else {
            sendMessage = "Start point invalid."
            sendInProgress = false
            return
        }

        let startSolutionArr: [Double]
        if let cur = viewModel.currentGeo {
            startSolutionArr = [cur.latitude, cur.longitude, 0.0]
        } else {
            startSolutionArr = [startGT.latitude, startGT.longitude, 0.0]
        }
        let startGroundArr: [Double] = [startGT.latitude, startGT.longitude, 0.0]

        var cpsPayload: [CheckpointPayload] = []
        for row in checkpointRows {
            guard let sol = parseCoordText(row.solutionText) else { continue }
            let gt = parseCoordText(row.groundText) ?? sol
            let coreArr: [Double]? = parseCoord3Text(row.coreText).map { [$0.0, $0.1, $0.2] }
            cpsPayload.append(CheckpointPayload(
                solution: [sol.latitude, sol.longitude, 0.0],
                ground_truth: [gt.latitude, gt.longitude, 0.0],
                core_location: coreArr,
                core_timestamp: nil
            ))
        }

        let payload = TrialPayload(
            location_id: locId,
            lighting_condition: lightingCondition,
            lidar_enabled: lidarEnabled,
            scenario_type: scenarioType,
            start_solution: startSolutionArr,
            start_ground_truth: startGroundArr,
            checkpoints: cpsPayload
        )

        let checkpointsString = buildCheckpointString(checkpointRows)
        print("Checkpoint string (sol|gt|core): \(checkpointsString)")

        viewModel.sendTrial(payload, checkpointsString: checkpointsString) { result in
            DispatchQueue.main.async {
                sendInProgress = false
                switch result {
                case .success:
                    print("Trial sent successfully to API")
                    sendMessage = "Sent successfully"
                case .failure(let err):
                    print("❌ Failed to send trial: \(err.localizedDescription)")
                    sendMessage = "❌ Failed: \(err.localizedDescription)"
                }
            }
        }

    }
}


struct SendSheet: View {
    struct Values: Equatable {
        var locationID: String
        var lightingCondition: String
        var lidarEnabled: Bool
        var scenarioType: String
        var startPointText: String
        var checkpointRows: [CheckpointRow]
    }

    @State private var vals: Values
    let onCancel: () -> Void
    let onSubmit: (Values) -> Void
    let captureCurrent: () -> CheckpointRow

    init(
        locationID: String,
        lightingCondition: String,
        lidarEnabled: Bool,
        scenarioType: String,
        startPointText: String,
        checkpointRows: [CheckpointRow],
        onCancel: @escaping () -> Void,
        onSubmit: @escaping (Values) -> Void,
        captureCurrent: @escaping () -> CheckpointRow
    ) {
        _vals = State(initialValue: .init(
            locationID: locationID,
            lightingCondition: lightingCondition,
            lidarEnabled: lidarEnabled,
            scenarioType: scenarioType,
            startPointText: startPointText,
            checkpointRows: checkpointRows
        ))
        self.onCancel = onCancel
        self.onSubmit = onSubmit
        self.captureCurrent = captureCurrent
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField("Location id", text: $vals.locationID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                    Picker("Lighting", selection: $vals.lightingCondition) {
                        Text("normal").tag("normal")
                        Text("low").tag("low")
                        Text("bright").tag("bright")
                    }
                    Toggle("Lidar enabled", isOn: $vals.lidarEnabled)
                    TextField("Scenario type", text: $vals.scenarioType)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                } header: {
                    Text("Trial meta")
                }

                Section {
                    TextField("lat,lon", text: $vals.startPointText)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                } header: {
                    Text("Start point")
                }

                Section {
                    ForEach(vals.checkpointRows.indices, id: \.self) { idx in
                        VStack(spacing: 6) {
                            TextField("Solution", text: Binding(
                                get: { vals.checkpointRows[idx].solutionText },
                                set: { _ in }
                            ))
                            .disabled(true)

                            TextField("Ground", text: Binding(
                                get: { vals.checkpointRows[idx].groundText },
                                set: { vals.checkpointRows[idx].groundText = $0 }
                            ))
                            .keyboardType(.numbersAndPunctuation)

                            TextField("Core", text: Binding(
                                get: { vals.checkpointRows[idx].coreText },
                                set: { _ in }
                            ))
                            .disabled(true)

                        }
                    }

                    Button {
                        vals.checkpointRows.append(.init(solutionText: "", groundText: "", coreText: ""))
                    } label: {
                        Label("Add manual checkpoint", systemImage: "plus")
                    }
                } header: {
                    HStack {
                        Text("Checkpoints")
                        Spacer()
                        Button("Add current") {
                            vals.checkpointRows.append(captureCurrent())
                        }
                    }
                }

                Section {
                    if let msg = vals.checkpointRows.first?.solutionText, !msg.isEmpty {
                        // just a placeholder; this section shows messages dynamically
                    }
                    HStack {
                        Button("Cancel") { onCancel() }
                        Spacer()
                        Button("Send trial") { onSubmit(vals) }
                            .buttonStyle(.borderedProminent)
                    }
                }            }
            .navigationTitle("Prepare Trial")
            .navigationBarTitleDisplayMode(.inline)
        }
        // disables animation inside Form to reduce lag while typing
        .transaction { $0.disablesAnimations = true }
    }
}


struct LocationAnnotation: Identifiable {
    let id: String
    var coordinate: CLLocationCoordinate2D
}
