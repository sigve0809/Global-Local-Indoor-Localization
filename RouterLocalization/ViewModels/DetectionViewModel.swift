//
//  DetectionViewModel.swift
//  RouterLocalization
//
//  Created by Sigve Berg on 31/03/2025.
//

import ARKit
import UIKit

class DetectionViewModel: NSObject, ObservableObject, ARSessionDelegate {
    let arSession = ARSession()
    @Published var isActive = false //
    private let yoloModel = YOLOv8Model()
    private var currentDepthMap: CVPixelBuffer?
    private var boundingBoxContainer: UIView?
    private var midDistancePos = CGPoint(x: 0, y: 0)
    override init() {
        super.init()
        arSession.delegate = self
    }

    func setupARSession(with container: UIView) {
        boundingBoxContainer = container

        let configuration = ARWorldTrackingConfiguration()
        configuration.frameSemantics = .sceneDepth // Enable depth sensing
        arSession.run(configuration)
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        currentDepthMap = frame.sceneDepth?.depthMap
        let pixelBuffer = frame.capturedImage

        yoloModel.runInference(on: pixelBuffer, confidenceThreshold: 0.70) { [weak self] predictions, labels in
            guard let self = self else { return }

            DispatchQueue.main.async {
                self.processPredictions(predictions, labels: labels, frame: frame)
            }
        }
    }
    private func drawBoundingBox(_ rect: CGRect, label: String, distance: Float?) {
        guard let container = boundingBoxContainer else {
            print("Bounding box container not available.")
            return
        }

        // Log the bounding box for debugging
        //print("Drawing Bounding Box: \(rect) with label: \(label), distance: \(distance ?? -1) meters")

        // Validate the bounding box
        if rect.isEmpty || rect.minX < 0 || rect.minY < 0 ||
           rect.maxX > container.bounds.width || rect.maxY > container.bounds.height {
            print("Skipping invalid bounding box: \(rect)")
            return
        }

        // Create a bounding box view
        let boundingBoxView = UIView(frame: rect)
        boundingBoxView.layer.borderColor = UIColor.red.cgColor
        boundingBoxView.layer.borderWidth = 2
        boundingBoxView.backgroundColor = UIColor.clear

        // Create a label view
        let labelHeight: CGFloat = 20 // Fixed height for the label
        let labelY = max(rect.origin.y - labelHeight, 0) // Ensure it doesn't go off the top of the container
        let labelFrame = CGRect(x: rect.origin.x, y: labelY, width: max(rect.width, 100), height: labelHeight)

        let labelView = UILabel(frame: labelFrame)
        let formattedDistance = distance != nil ? String(format: "%.2f m", distance!) : "N/A"
        labelView.text = "\(label) (\(formattedDistance))"
        labelView.font = .systemFont(ofSize: 12)
        labelView.backgroundColor = UIColor.black.withAlphaComponent(0.7)
        labelView.textColor = .white
        labelView.textAlignment = .center
        labelView.adjustsFontSizeToFitWidth = true // Ensure the text scales down if it doesn't fit

        // Add the views to the container
        container.addSubview(boundingBoxView)
        container.addSubview(labelView)
    }

    private func draw3DBoundingBox(at position: simd_float3, label: String) {
        guard let sceneView = boundingBoxContainer as? ARSCNView else { return }

        // Create a box geometry
        let box = SCNBox(width: 0.1, height: 0.1, length: 0.1, chamferRadius: 0)
        box.firstMaterial?.diffuse.contents = UIColor.red.withAlphaComponent(0.5)

        // Create a node for the box
        let node = SCNNode(geometry: box)
        node.position = SCNVector3(position)

        // Add label as a child node
        let textGeometry = SCNText(string: label, extrusionDepth: 0.1)
        textGeometry.font = UIFont.systemFont(ofSize: 10)
        textGeometry.firstMaterial?.diffuse.contents = UIColor.white

        let textNode = SCNNode(geometry: textGeometry)
        textNode.position = SCNVector3(position.x, position.y + 0.1, position.z) // Place above the box
        textNode.scale = SCNVector3(0.01, 0.01, 0.01)

        node.addChildNode(textNode)

        // Add the node to the AR scene
        sceneView.scene.rootNode.addChildNode(node)
    }
    func getTrueImageSize(from frame: ARFrame) -> CGSize {
        let pixelBuffer = frame.capturedImage
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        return CGSize(width: width, height: height)
    }
    private func processPredictions(_ predictions: [[Float]], labels: [String], frame: ARFrame) {
        guard let container = boundingBoxContainer else {
            print("Bounding box container not available.")
            return
        }

        // Clear existing bounding boxes
        DispatchQueue.main.async {
            container.subviews.forEach { $0.removeFromSuperview() }
        }

        guard let depthMap = currentDepthMap else {
            print("No depth map available.")
            return
        }

        // Get the true image size from the frame
        let trueImageSize = getTrueImageSize(from: frame)

        for (index, prediction) in predictions.enumerated() {
            // Use raw normalized predictions for bounding box
            let normalizedX = CGFloat(prediction[0])
            let normalizedY = 1.0 - CGFloat(prediction[1]) // Flip Y-axis
            let normalizedWidth = CGFloat(prediction[2])
            let normalizedHeight = CGFloat(prediction[3])

            // Bounding box for drawing on the container
            let boundingBox = CGRect(
                x: normalizedX * container.bounds.width,
                y: (normalizedY - normalizedHeight) * container.bounds.height,
                width: normalizedWidth * container.bounds.width,
                height: normalizedHeight * container.bounds.height
            )
            //print("True image:\(trueImageSize)")
            // Calculate distance using the true image size
            let distance = calculateObjectDistance(
                depthMap: depthMap,
                normalizedX: prediction[0]+(prediction[2]/2),
                normalizedY: prediction[1]+(prediction[3]/2),
                originalSize: trueImageSize,
                imageWasRotated: true,
                rotation: -.pi / 2 // Replace with the actual rotation applied
            )

            // Draw the bounding box with label and distance
            DispatchQueue.main.async {
                self.drawBoundingBox(boundingBox, label: labels[index], distance: distance)
            }
        }
    }


    func calculateObjectDistance(
        depthMap: CVPixelBuffer,
        normalizedX: Float,
        normalizedY: Float,
        originalSize: CGSize,
        imageWasRotated: Bool,
        rotation: CGFloat
    ) -> Float? {
        let depthMapWidth = CVPixelBufferGetWidth(depthMap)
        let depthMapHeight = CVPixelBufferGetHeight(depthMap)

        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(depthMap) else { return nil }
        let floatBuffer = baseAddress.assumingMemoryBound(to: Float.self)

        // Adjust for rotation
        let (adjustedX, adjustedY): (CGFloat, CGFloat)
        if imageWasRotated {
            switch rotation {
            case .pi / 2: // 90° clockwise
                adjustedX = CGFloat(normalizedY) * originalSize.width
                adjustedY = (1.0 - CGFloat(normalizedX)) * originalSize.height
                midDistancePos = CGPoint(x: adjustedX, y: adjustedY)
                
            case -.pi / 2: // 90° counterclockwise
                adjustedX = (1.0 - CGFloat(normalizedY)) * originalSize.width
                adjustedY = (1.0 - CGFloat(normalizedX)) * originalSize.height
                midDistancePos = CGPoint(x: adjustedX, y: adjustedY)
            default: // No rotation or 180°
                adjustedX = CGFloat(normalizedX) * originalSize.width
                adjustedY = (1.0 - CGFloat(normalizedY)) * originalSize.height
            }
        } else {
            adjustedX = CGFloat(normalizedX) * originalSize.width
            adjustedY = (1.0 - CGFloat(normalizedY)) * originalSize.height
        }

        // Map to depth map resolution
        let depthMapX = Int(adjustedX * CGFloat(depthMapWidth) / originalSize.width)
        let depthMapY = Int(adjustedY * CGFloat(depthMapHeight) / originalSize.height)

        // Clamp coordinates to valid range
        let clampedX = max(0, min(depthMapWidth - 1, depthMapX))
        let clampedY = max(0, min(depthMapHeight - 1, depthMapY))

        // Average depth value within a small region around the center
        let regionSize = 5 // Pixels around the center to average
        var totalDepth: Float = 0
        var count: Int = 0

        for y in max(0, clampedY - regionSize)..<min(depthMapHeight, clampedY + regionSize) {
            for x in max(0, clampedX - regionSize)..<min(depthMapWidth, clampedX + regionSize) {
                let index = y * depthMapWidth + x
                let depth = floatBuffer[index]
                if depth > 0 { // Ignore invalid depth values
                    totalDepth += depth
                    count += 1
                }
            }
        }

        return count > 0 ? totalDepth / Float(count) : nil
    }


    private func mapBoundingBoxTo3D(_ boundingBox: CGRect, frame: ARFrame) -> simd_float3? {
        guard let raycastQuery = arSession.currentFrame?.raycastQuery(from: CGPoint(x: boundingBox.midX, y: boundingBox.midY),
                                                                      allowing: .estimatedPlane,
                                                                      alignment: .any) else {
            print("Failed to create raycast query.")
            return nil
        }

        let raycastResults = arSession.raycast(raycastQuery)
        guard let raycastResult = raycastResults.first else {
            print("No valid raycast results.")
            return nil
        }
        let position = raycastResults.first!.worldTransform.position
        print("Raycast Position: \(position)")
        return position
    }
    private func addAnchor(at position: simd_float3) {
        let anchorTransform = matrix_identity_float4x4
            .translatedBy(x: position.x, y: position.y, z: position.z)
        let anchor = ARAnchor(name: "DetectedObject", transform: anchorTransform)
        arSession.add(anchor: anchor)
    }
    func captureImage(completion: @escaping (UIImage?) -> Void) {
        guard let currentFrame = arSession.currentFrame else {
            print("No current AR frame available.")
            completion(nil)
            return
        }

        let pixelBuffer = currentFrame.capturedImage
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let uiImage = UIImage(ciImage: ciImage)

        // Overlay the marker on the image
        let renderer = UIGraphicsImageRenderer(size: uiImage.size)
        let markedImage = renderer.image { context in
            // Draw the original image
            uiImage.draw(at: .zero)

            // Draw the marker
            let markerRadius: CGFloat = 10.0
            let markerRect = CGRect(
                x: midDistancePos.x - markerRadius,
                y: midDistancePos.y - markerRadius,
                width: markerRadius * 2,
                height: markerRadius * 2
            )
            context.cgContext.setFillColor(UIColor.red.cgColor)
            context.cgContext.fillEllipse(in: markerRect)
        }

        // Return the marked image
        if let pngData = markedImage.pngData() {
            let validImage = UIImage(data: pngData)
            completion(validImage)
        } else {
            print("Failed to convert marked UIImage to PNG.")
            completion(nil)
        }
    }
}
extension matrix_float4x4 {
    func translatedBy(x: Float, y: Float, z: Float) -> matrix_float4x4 {
        var result = self
        result.columns.3.x = x
        result.columns.3.y = y
        result.columns.3.z = z
        return result
    }
}
extension simd_float4x4 {
    var position: simd_float3 {
        return simd_float3(columns.3.x, columns.3.y, columns.3.z)
    }
}

