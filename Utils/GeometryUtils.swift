import ARKit
import simd
import CoreGraphics


func worldRay(for screenPoint: CGPoint, screenSize: CGSize, cameraTransform: simd_float4x4) -> (origin: simd_float3, direction: simd_float3) {
    // Center the coordinate system.
    let center = CGPoint(x: screenSize.width / 2, y: screenSize.height / 2)
    // Normalize the screen point so that the center is (0,0) and extremes are roughly [-1,1].
    let normalizedX = Float((screenPoint.x - center.x) / center.x)
    let normalizedY = Float((screenPoint.y - center.y) / center.y)
    // Use a simple pinhole model: assume the ray in camera space is (normalizedX, normalizedY, 1).
    let rayCameraSpace = simd_float3(normalizedX, normalizedY, 1)
    // Extract the camera's rotation from the upper-left 3x3 of the transform.
    let rotation = simd_float3x3(from: cameraTransform)
    // Transform the ray direction to world space.
    let worldDirection = simd_normalize(rotation * rayCameraSpace)
    // The camera's world position is given by the translation (fourth column) of the transform.
    let origin = cameraTransform.columns.3.xyz
    return (origin, worldDirection)
}

func rayIntersectionWithGround(rayOrigin: simd_float3, rayDirection: simd_float3, groundY: Float = 0) -> simd_float3? {
    // Solve: rayOrigin.y + t * rayDirection.y = groundY.
    let dy = rayDirection.y
    if abs(dy) < 0.0001 {
        return nil // Ray is nearly parallel to the plane.
    }
    let t = (groundY - rayOrigin.y) / dy
    if t < 0 {
        return nil // Intersection is behind the camera.
    }
    return rayOrigin + t * rayDirection
}

func estimateGlobalPositionFromKeypoints(from keypoints: [(CGPoint, simd_float4x4)], screenSize: CGSize, groundY: Float = 0) -> simd_float3? {
    var intersections: [simd_float3] = []
    for (screenPoint, cameraTransform) in keypoints {
        let (origin, direction) = worldRay(for: screenPoint, screenSize: screenSize, cameraTransform: cameraTransform)
        if let intersection = rayIntersectionWithGround(rayOrigin: origin, rayDirection: direction, groundY: groundY) {
            intersections.append(intersection)
        }
    }
    guard !intersections.isEmpty else { return nil }
    let sum = intersections.reduce(simd_float3(0,0,0), +)
    return sum / Float(intersections.count)
}

/// Convenience extension to extract the xyz components of a simd_float4.
extension simd_float4 {
    var xyz: simd_float3 {
        return simd_float3(x, y, z)
    }
}
func simd_float3x3(from transform: simd_float4x4) -> simd_float3x3 {
    return simd_float3x3(rows: [
        transform.columns.0.xyz,
        transform.columns.1.xyz,
        transform.columns.2.xyz
    ])
}
extension simd_float4x4 {
    var translation: simd_float3 {
        return simd_float3(columns.3.x, columns.3.y, columns.3.z)
    }
}
