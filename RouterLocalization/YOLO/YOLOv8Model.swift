//
//  YOLOv8Model.swift
//  RouterLocalization
//
//  Created by Sigve Berg on 31/03/2025.
//

import CoreML
import Vision
import CoreImage
import UIKit
    class YOLOv8Model {
        private let model: VNCoreMLModel

        init() {
            do {
                guard let mlModel = try? best().model else {
                    fatalError("Failed to load YOLOv8 model.")
                }
                // Print model input details for debugging
                for input in mlModel.modelDescription.inputDescriptionsByName {
                    print("Input name: \(input.key), Type: \(input.value.type)")
                }
                model = try VNCoreMLModel(for: mlModel)
                print("YOLOv8 model loaded successfully.")
            } catch {
                fatalError("Error initializing VNCoreMLModel: \(error.localizedDescription)")
            }
        }

        func runInference(on pixelBuffer: CVPixelBuffer, confidenceThreshold: Double = 0.25, iouThreshold: Double = 0.45, completion: @escaping ([[Float]], [String]) -> Void) {
            // Rotate the pixelBuffer to portrait orientation
            guard let rotatedPixelBuffer = rotateToPortrait(pixelBuffer: pixelBuffer) else {
                print("Failed to rotate image to portrait orientation.")
                completion([], [])
                return
            }

            // Resize the rotated pixelBuffer to 640x640, maintaining aspect ratio
            guard let resizedPixelBuffer = resizePixelBuffer(rotatedPixelBuffer, to: CGSize(width: 640, height: 640)) else {
                print("Failed to resize input image.")
                completion([], [])
                return
            }

            let request = VNCoreMLRequest(model: model) { request, error in
                if let error = error {
                    print("Error during inference: \(error.localizedDescription)")
                    completion([], [])
                    return
                }

                guard let results = request.results as? [VNRecognizedObjectObservation] else {
                    print("No results or invalid format from inference.")
                    completion([], [])
                    return
                }

                var output: [[Float]] = []
                var labels: [String] = []
                //print("Number of results: \(results.count)")
                for observation in results {
                    let confidence = Float(observation.confidence)
                    if Double(confidence) < confidenceThreshold {
                        continue
                    }
                    let boundingBox = observation.boundingBox // CGRect with normalized coordinates
                    
                    let label = observation.labels.first?.identifier ?? "Unknown"
                    //print(confidence)
                    //print("Confidence=\(confidence), BoundingBox=\(boundingBox), Label=\(label)")

                    let x = Float(boundingBox.origin.x)
                    let y = Float(boundingBox.origin.y)
                    let width = Float(boundingBox.size.width)
                    let height = Float(boundingBox.size.height)
                    
                    output.append([x, y, width, height, confidence])
                    labels.append(label)
                }

                completion(output, labels)
            }

            // Use the resized pixelBuffer in the handler
            let handler = VNImageRequestHandler(cvPixelBuffer: resizedPixelBuffer, options: [:])
            do {
                try handler.perform([request])
            } catch {
                print("Failed to perform inference: \(error.localizedDescription)")
                completion([], [])
            }
        }

        func resizePixelBuffer(_ pixelBuffer: CVPixelBuffer, to size: CGSize) -> CVPixelBuffer? {
            let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            //print("Original Image Size: \(ciImage.extent.size)")

            // Create a scaling transform
            let scaleX = size.width / ciImage.extent.width
            let scaleY = size.height / ciImage.extent.height
            let transform = CGAffineTransform(scaleX: scaleX, y: scaleY)

            // Apply the scaling transform
            let resizedImage = ciImage.transformed(by: transform)

            // Create a new pixel buffer for the resized image
            var resizedPixelBuffer: CVPixelBuffer?
            let attributes: [String: Any] = [
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
            ]
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                Int(size.width),
                Int(size.height),
                kCVPixelFormatType_32BGRA,
                attributes as CFDictionary,
                &resizedPixelBuffer
            )

            guard let outputPixelBuffer = resizedPixelBuffer else {
                print("Failed to create resized pixel buffer.")
                return nil
            }

            // Render the resized image into the new pixel buffer
            let context = CIContext()
            context.render(resizedImage, to: outputPixelBuffer)

           // print("Resized Pixel Buffer Created with Size: \(CVPixelBufferGetWidth(outputPixelBuffer)) x \(CVPixelBufferGetHeight(outputPixelBuffer))")
            return outputPixelBuffer
        }


        
        private func rotateToPortrait(pixelBuffer: CVPixelBuffer) -> CVPixelBuffer? {
            let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            
            // Determine the current device orientation
            let deviceOrientation = UIDevice.current.orientation
            var exifOrientation: CGImagePropertyOrientation = .up
            
            // Map device orientation to EXIF orientation
            switch deviceOrientation {
            case .portraitUpsideDown:
                exifOrientation = .left
            case .landscapeLeft:
                exifOrientation = .up
     
            case .landscapeRight:
                exifOrientation = .down
                
            case .portrait:
                exifOrientation = .right
            default:
                exifOrientation = .up
            }

            // Apply the determined orientation
            let orientedImage = ciImage.oriented(exifOrientation)

            // Calculate the new dimensions after orientation
            let newWidth = Int(orientedImage.extent.width)
            let newHeight = Int(orientedImage.extent.height)

            // Create a new pixel buffer for the oriented image
            var rotatedPixelBuffer: CVPixelBuffer?
            let attributes: [String: Any] = [
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
            ]
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault,
                newWidth,
                newHeight,
                CVPixelBufferGetPixelFormatType(pixelBuffer),
                attributes as CFDictionary,
                &rotatedPixelBuffer
            )

            guard status == kCVReturnSuccess, let outputPixelBuffer = rotatedPixelBuffer else {
                print("Failed to create rotated pixel buffer. Status: \(status)")
                return nil
            }

            // Render the oriented image into the new pixel buffer
            let context = CIContext()
            context.render(
                orientedImage,
                to: outputPixelBuffer,
                bounds: CGRect(x: 0, y: 0, width: orientedImage.extent.width, height: orientedImage.extent.height),
                colorSpace: CGColorSpaceCreateDeviceRGB()
            )

            return outputPixelBuffer
        }
    func convertToImageCoordinates(_ predictions: [[Float]], screenWidth: CGFloat, screenHeight: CGFloat) -> [CGRect] {
        print("Image width: \(screenWidth), height: \(screenHeight)")
        return predictions.map { prediction in
            let xCenter = CGFloat(prediction[0]) * screenWidth
            let yCenter = CGFloat(prediction[1]) * screenHeight
            let width = CGFloat(prediction[2]) * screenWidth
            let height = CGFloat(prediction[3]) * screenHeight

            let x = xCenter - (width / 2)
            let y = yCenter - (height / 2)

            // Adjust for portrait orientation
            return CGRect(
                x: screenHeight - (y + height), // Swap x and y for portrait
                y: screenWidth - (x + width), // Invert and translate y-coordinate
                width: height, // Swap width and height
                height: width
            )
        }
    }
}
