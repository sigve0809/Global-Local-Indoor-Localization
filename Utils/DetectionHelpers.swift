import CoreML
import Vision
import CoreImage
import UIKit
import ARKit
import simd
import CoreLocation
import SwiftUI
struct ModelUtils {
    
    static func rotateToPortrait(pixelBuffer: CVPixelBuffer) -> CVPixelBuffer? {
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let deviceOrientation = UIDevice.current.orientation
        var exifOrientation: CGImagePropertyOrientation = .up
        switch deviceOrientation {
            case .portraitUpsideDown: exifOrientation = .left
            case .landscapeLeft:      exifOrientation = .up
            case .landscapeRight:     exifOrientation = .down
            case .portrait:           exifOrientation = .right
            default:                  exifOrientation = .up
        }
        let oriented = ciImage.oriented(exifOrientation)
        let newW = Int(oriented.extent.width)
        let newH = Int(oriented.extent.height)
        var outBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        guard CVPixelBufferCreate(kCFAllocatorDefault, newW, newH, CVPixelBufferGetPixelFormatType(pixelBuffer), attrs as CFDictionary, &outBuffer) == kCVReturnSuccess,
        let output = outBuffer else { return nil }
        let ctx = CIContext()
        ctx.render(oriented, to: output,
        bounds: oriented.extent,
        colorSpace: CGColorSpaceCreateDeviceRGB())
        return output
    }

    static func resizePixelBuffer(_ pixelBuffer: CVPixelBuffer, to size: CGSize) -> CVPixelBuffer? {
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let scaleX = size.width / ciImage.extent.width
        let scaleY = size.height / ciImage.extent.height
        let resized = ciImage.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        var outBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        guard CVPixelBufferCreate(
            kCFAllocatorDefault,
            Int(size.width), Int(size.height),
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary, &outBuffer) == kCVReturnSuccess,
        let output = outBuffer else { return nil }
        let ctx = CIContext()
        ctx.render(resized, to: output)
        return output
    }

    static func calculateObjectDistance(
        depthMap: CVPixelBuffer,
        normalizedX: Float,
        normalizedY: Float,
        originalSize: CGSize,
        imageWasRotated: Bool,
        rotation: CGFloat
    ) -> Float? {
        let w = CVPixelBufferGetWidth(depthMap)
        let h = CVPixelBufferGetHeight(depthMap)
        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(depthMap) else { return nil }
        let buf = base.assumingMemoryBound(to: Float.self)

        // compute adjusted center coords
        let (adjX, adjY): (CGFloat, CGFloat)
        if imageWasRotated {
            switch rotation {
                case .pi/2:
                    adjX = CGFloat(normalizedY) * originalSize.width
                    adjY = (1 - CGFloat(normalizedX)) * originalSize.height
                case -.pi/2:
                    adjX = (1 - CGFloat(normalizedY)) * originalSize.width
                    adjY = (1 - CGFloat(normalizedX)) * originalSize.height
                default:
                    adjX = CGFloat(normalizedX) * originalSize.width
                    adjY = (1 - CGFloat(normalizedY)) * originalSize.height
            }
        } else {
            adjX = CGFloat(normalizedX) * originalSize.width
            adjY = (1 - CGFloat(normalizedY)) * originalSize.height
        }

        // map to depth resolution
        let mapX = Int(adjX * CGFloat(w) / originalSize.width)
        let mapY = Int(adjY * CGFloat(h) / originalSize.height)
        let clampX = max(0, min(w-1, mapX))
        let clampY = max(0, min(h-1, mapY))
        let region = 5
        var total: Float = 0
        var count = 0
        for yy in max(0, clampY-region)..<min(h, clampY+region) {
            for xx in max(0, clampX-region)..<min(w, clampX+region) {
                let idx = yy * w + xx
                let d = buf[idx]
                if d > 0 { total += d; count += 1 }
            }
        }
        return count>0 ? total/Float(count) : nil
    }

    static func trueImageSize(from frame: ARFrame) -> CGSize {
        let b = frame.camera.imageResolution
        return CGSize(width: b.width, height: b.height)
    }

    /// Convert a normalized [x,y,width,height] to view‐coordinates
    static func normalizedToViewRect(
        _ norm: [Float], in viewSize: CGSize
    ) -> CGRect {
        let xN = CGFloat(norm[0])
        let yN = 1 - CGFloat(norm[1])
        let wN = CGFloat(norm[2])
        let hN = CGFloat(norm[3])
        return CGRect(
            x:       xN * viewSize.width,
            y: (yN - hN) * viewSize.height,
            width:   wN * viewSize.width,
            height:  hN * viewSize.height
        )
    }


    static func draw(
        box: CGRect,
        label: String,
        distance: Float?,
        in container: UIView
    ) {
        guard !box.isEmpty,
        box.minX >= 0, box.minY >= 0,
        box.maxX <= container.bounds.width,
        box.maxY <= container.bounds.height
        else { return }

        let b = UIView(frame: box)
        b.layer.borderColor = UIColor.red.cgColor
        b.layer.borderWidth = 2
        b.backgroundColor = .clear
        container.addSubview(b)

        let lh: CGFloat = 20
        let ly = max(0, box.minY - lh)
        let lbl = UILabel(frame: CGRect(x: box.minX, y: ly,
        width: max(box.width,100),
        height: lh))
        lbl.font                 = .systemFont(ofSize: 12)
        lbl.backgroundColor      = UIColor.black.withAlphaComponent(0.7)
        lbl.textColor            = .white
        lbl.textAlignment        = .center
        lbl.adjustsFontSizeToFitWidth = true
        if let d = distance {
            lbl.text = String(format: "%@ (%.2fm)", label, d)
        } else {
            lbl.text = "\(label) (N/A)"
        }
        container.addSubview(lbl)
    }


    static func distanceAndBearing(from start: simd_float3, to end:   simd_float3) -> (distance: Float, bearing: Float)
    {
        let vector = end - start
        let distance = simd_length(vector)
        let radians = atan2(vector.x, -vector.z)   // ARKit forward = -Z
        var bearing = radians * (180 / .pi)
        if bearing < 0 { bearing += 360 }
        return (distance, bearing)
    }
    static func localPosition(
        for coord:  CLLocationCoordinate2D,
        origin:     CLLocationCoordinate2D,
        altitude:   Double = 0
    ) -> simd_float3 {
        // Approximate meters per degree
        let metersPerDegreeLat = 111_132.92
        let metersPerDegreeLon = cos(origin.latitude.degreesToRadians)
        * 111_319.49

        let latDiff = coord.latitude  - origin.latitude
        let lonDiff = coord.longitude - origin.longitude

        let x = Float(lonDiff * metersPerDegreeLon)  // East
        let z = Float(latDiff * metersPerDegreeLat)  // North
        let y = Float(altitude)                      // Up

        return simd_float3(x, y, z)
    }
}
extension CLLocationDegrees {
  /// Convert degrees → radians
  var degreesToRadians: Double { self * .pi / 180 }
  /// Convert radians → degrees
  var radiansToDegrees: Double { self * 180 / .pi }
}

