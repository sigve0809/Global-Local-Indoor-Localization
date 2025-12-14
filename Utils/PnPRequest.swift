//
//  PnPRequest.swift
//  RouterLocalization
//
//  Created by Sigve Berg on 07/04/2025.
//

import Foundation
struct PnPRequest: Codable {
    var camera_matrix: [[Float]]
    var dist_coeffs:   [Float] = [-0.3, 0.1, 0, 0, 0]
    var object_points: [[Float]]  // or Float, whatever your 3D type is
    var image_points:  [[Float]]
    var image_size:    [Float]
    var yaw:           Float?
    var pitch:         Float?
    var roll:          Float?
}

struct PnPResponse: Codable {
    let global_position: [Float]
    let rotation_vector: [Float]
}
func callPnPAPI(request: PnPRequest, completion: @escaping (Result<PnPResponse, Error>) -> Void) {
    guard let url = URL(string: "http://46.212.234.168:80/solve_pnp") else {
        completion(.failure(NSError(domain: "Invalid URL", code: -1, userInfo: nil)))
        return
    }
    
    var urlRequest = URLRequest(url: url)
    urlRequest.httpMethod = "POST"
    urlRequest.addValue("application/json", forHTTPHeaderField: "Content-Type")
    
    do {
        let jsonData = try JSONEncoder().encode(request)
        urlRequest.httpBody = jsonData
    } catch {
        completion(.failure(error))
        return
    }
    
    let task = URLSession.shared.dataTask(with: urlRequest) { data, response, error in
        if let error = error {
            completion(.failure(error))
            return
        }
        guard let data = data else {
            completion(.failure(NSError(domain: "No data received", code: -1, userInfo: nil)))
            return
        }
        do {
            let pnpResponse = try JSONDecoder().decode(PnPResponse.self, from: data)
            completion(.success(pnpResponse))
        } catch {
            completion(.failure(error))
        }
    }
    task.resume()
}
